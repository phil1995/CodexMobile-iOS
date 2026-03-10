import CodexConnectionKit
import Foundation
import OSLog

struct ThreadListCheckAttempt: Sendable, Hashable {
    let host: String
    let port: Int
    let status: String
}

struct ThreadListCheckResult: Sendable {
    let connectedHost: String
    let port: Int
    let threads: [SessionThread]
    let resumedThreadID: String?
    let attempts: [ThreadListCheckAttempt]
}

enum ThreadListCheckError: Error, LocalizedError {
    case noHosts
    case websocketTemporarilyDisabled
    case allHostsFailed([ThreadListCheckAttempt])

    var errorDescription: String? {
        switch self {
        case .noHosts:
            return "No hosts provided"
        case .websocketTemporarilyDisabled:
            return "WebSocket interactions are temporarily disabled"
        case .allHostsFailed(let attempts):
            let detail = attempts.map { "\($0.host):\($0.port): \($0.status)" }.joined(separator: "; ")
            return "All hosts failed: \(detail)"
        }
    }
}

enum CodexThreadListChecker {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "CodexMobile",
        category: "CodexThreadListChecker"
    )

    static func run(
        hosts: [String],
        port: Int,
        clientName: String = "CodexMobile",
        resumeFirstThread: Bool = true,
        timeout: TimeInterval = 6
    ) async throws -> ThreadListCheckResult {
        let normalizedHosts = deduplicate(hosts)
        guard !normalizedHosts.isEmpty else {
            logger.error("Thread/list check aborted: no hosts provided")
            throw ThreadListCheckError.noHosts
        }

        var attempts: [ThreadListCheckAttempt] = []

        for host in normalizedHosts {
            do {
                let result = try await runOnSingleHost(
                    host: host,
                    port: port,
                    clientName: clientName,
                    resumeFirstThread: resumeFirstThread,
                    timeout: timeout
                )
                attempts.append(ThreadListCheckAttempt(host: host, port: port, status: "ok"))
                return ThreadListCheckResult(
                    connectedHost: result.connectedHost,
                    port: result.port,
                    threads: result.threads,
                    resumedThreadID: result.resumedThreadID,
                    attempts: attempts
                )
            } catch {
                attempts.append(ThreadListCheckAttempt(host: host, port: port, status: "failed: \(error.localizedDescription)"))
            }
        }

        throw ThreadListCheckError.allHostsFailed(attempts)
    }

    static func loadConversation(
        hosts: [String],
        port: Int,
        threadID: String,
        clientName: String = "CodexMobile",
        timeout: TimeInterval = 6
    ) async throws -> [ConversationTurn] {
        let normalizedHosts = deduplicate(hosts)
        guard !normalizedHosts.isEmpty else {
            throw ThreadListCheckError.noHosts
        }

        var lastError: Error?
        for host in normalizedHosts {
            do {
                return try await loadConversationOnSingleHost(
                    host: host,
                    port: port,
                    threadID: threadID,
                    clientName: clientName,
                    timeout: timeout
                )
            } catch {
                lastError = error
            }
        }

        throw lastError ?? NSError(
            domain: "CodexThreadListChecker",
            code: 18,
            userInfo: [NSLocalizedDescriptionKey: "All hosts failed while loading conversation"]
        )
    }

    static func sendMessage(
        hosts: [String],
        port: Int,
        threadID: String,
        message: String,
        clientName: String = "CodexMobile",
        timeout: TimeInterval = 45,
        onUpdate: (@Sendable ([ConversationTurn]) async -> Void)? = nil
    ) async throws {
        let normalizedHosts = deduplicate(hosts)
        guard !normalizedHosts.isEmpty else {
            throw ThreadListCheckError.noHosts
        }

        var lastError: Error?
        for host in normalizedHosts {
            do {
                try await sendMessageOnSingleHost(
                    host: host,
                    port: port,
                    threadID: threadID,
                    message: message,
                    clientName: clientName,
                    timeout: timeout,
                    onUpdate: onUpdate
                )
                return
            } catch {
                lastError = error
            }
        }

        throw lastError ?? NSError(
            domain: "CodexThreadListChecker",
            code: 20,
            userInfo: [NSLocalizedDescriptionKey: "All hosts failed while sending message"]
        )
    }

    private static func runOnSingleHost(
        host: String,
        port: Int,
        clientName: String,
        resumeFirstThread: Bool,
        timeout: TimeInterval
    ) async throws -> ThreadListCheckResult {
        do {
            let endpoint = CodexWebSocketEndpoint(host: host, port: port)
            let client = try CodexWebSocketRPCClient(endpoint: endpoint, timeout: timeout)
            defer {
                Task {
                    await client.close()
                }
            }

            try await performHandshake(
                clientName: clientName,
                clientVersion: "0.1.0",
                using: client
            )

            let threads = try await requestThreadList(using: client)
            var resumedThreadID: String?

            if resumeFirstThread, let firstID = threads.first?.id {
                try await requestThreadResume(threadID: firstID, using: client)
                resumedThreadID = firstID
            }

            return ThreadListCheckResult(
                connectedHost: host,
                port: port,
                threads: threads,
                resumedThreadID: resumedThreadID,
                attempts: []
            )
        } catch {
            throw wrappedError(host: host, stage: "thread/list", underlying: error)
        }
    }

    private static func requestThreadList(
        using client: CodexWebSocketRPCClient
    ) async throws -> [SessionThread] {
        let threads = try await client.listThreads(limit: 50, archived: false, sortKey: "updated_at")
        return threads.map {
            SessionThread(
                id: $0.id,
                title: $0.title,
                preview: $0.preview,
                cwd: $0.cwd,
                updatedAt: $0.updatedAt
            )
        }
    }

    private static func requestThreadResume(
        threadID: String,
        using client: CodexWebSocketRPCClient
    ) async throws {
        try await client.resumeThread(threadID: threadID)
    }

    private static func loadConversationOnSingleHost(
        host: String,
        port: Int,
        threadID: String,
        clientName: String,
        timeout: TimeInterval
    ) async throws -> [ConversationTurn] {
        let endpoint = CodexWebSocketEndpoint(host: host, port: port)
        let client = try CodexWebSocketRPCClient(endpoint: endpoint, timeout: timeout)
        defer {
            Task {
                await client.close()
            }
        }

        try await performHandshake(
            clientName: clientName,
            clientVersion: "0.1.0",
            using: client
        )

        let turns = try await client.readConversation(threadID: threadID)
        return turns.map {
            ConversationTurn(
                id: $0.id,
                role: $0.role,
                text: $0.text,
                timestamp: $0.timestamp
            )
        }
    }

    private static func sendMessageOnSingleHost(
        host: String,
        port: Int,
        threadID: String,
        message: String,
        clientName: String,
        timeout: TimeInterval,
        onUpdate: (@Sendable ([ConversationTurn]) async -> Void)?
    ) async throws {
        let endpoint = CodexWebSocketEndpoint(host: host, port: port)
        let client = try CodexWebSocketRPCClient(endpoint: endpoint, timeout: timeout)
        defer {
            Task {
                await client.close()
            }
        }

        try await performHandshake(
            clientName: clientName,
            clientVersion: "0.1.0",
            using: client
        )
        let initialTurns = try await loadConversationOnSingleHost(
            host: host,
            port: port,
            threadID: threadID,
            clientName: clientName,
            timeout: timeout
        )
        let accumulator = ConversationTurnAccumulator(initialTurns: initialTurns)
        let lifecycle = SendLifecycleTracker()

        try await client.sendUserMessage(
            threadID: threadID,
            message: message,
            timeout: timeout
        ) { event in
            guard case .agentMessageDelta(let payload) = event else {
                return
            }

            let currentTurns = await accumulator.applyDelta(
                itemID: payload.itemID,
                delta: payload.delta
            )

            if let onUpdate {
                await onUpdate(currentTurns)
            }
        } onThreadEvent: { event in
            await lifecycle.record(event)
        }

        let finalTurns = try await waitForServerConversationAfterSend(
            client: client,
            threadID: threadID,
            initialTurns: initialTurns,
            timeout: timeout,
            lifecycle: lifecycle,
            onUpdate: onUpdate
        )
        await accumulator.replace(with: finalTurns)
        if let onUpdate {
            await onUpdate(finalTurns)
        }
    }

    private static func waitForServerConversationAfterSend(
        client: CodexWebSocketRPCClient,
        threadID: String,
        initialTurns: [ConversationTurn],
        timeout: TimeInterval,
        lifecycle: SendLifecycleTracker,
        onUpdate: (@Sendable ([ConversationTurn]) async -> Void)?
    ) async throws -> [ConversationTurn] {
        let deadline = Date().addingTimeInterval(max(8, timeout))
        var latestTurns: [ConversationTurn] = initialTurns

        while Date() < deadline {
            let turns = try await client.readConversation(threadID: threadID).map {
                ConversationTurn(
                    id: $0.id,
                    role: $0.role,
                    text: $0.text,
                    timestamp: $0.timestamp
                )
            }
            latestTurns = turns

            if let onUpdate {
                await onUpdate(turns)
            }

            if turns != initialTurns, await lifecycle.didObserveCompletion {
                return turns
            }

            try await Task.sleep(for: .seconds(1))
        }

        return latestTurns
    }

    private static func deduplicate(_ hosts: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for host in hosts {
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else {
                continue
            }
            seen.insert(trimmed)
            result.append(trimmed)
        }
        return result
    }

    private static func wrappedError(host: String, stage: String, underlying: Error) -> Error {
        NSError(
            domain: "CodexThreadListChecker",
            code: 6,
            userInfo: [
                NSLocalizedDescriptionKey: "\(host) \(stage): \(underlying.localizedDescription)",
                NSUnderlyingErrorKey: underlying
            ]
        )
    }
}

private actor ConversationTurnAccumulator {
    private var draftAssistantByItemID: [String: ConversationTurn]
    private var currentTurns: [ConversationTurn]

    init(initialTurns: [ConversationTurn]) {
        self.currentTurns = initialTurns
        self.draftAssistantByItemID = [:]
    }

    func applyDelta(itemID: String, delta: String) -> [ConversationTurn] {
        let existing = draftAssistantByItemID[itemID]
        let updated = ConversationTurn(
            id: itemID,
            role: "assistant",
            text: (existing?.text ?? "") + delta,
            timestamp: existing?.timestamp
        )
        draftAssistantByItemID[itemID] = updated

        currentTurns.removeAll { $0.id == itemID }
        currentTurns.append(updated)
        return currentTurns
    }

    func replace(with turns: [ConversationTurn]) {
        currentTurns = turns
        draftAssistantByItemID.removeAll()
    }
}

private actor SendLifecycleTracker {
    private var sawThreadActive = false
    private var sawThreadIdleAfterActive = false
    private var sawTurnCompleted = false

    var didObserveCompletion: Bool {
        sawTurnCompleted || sawThreadIdleAfterActive
    }

    func record(_ event: CodexThreadStreamEvent) {
        switch event {
        case .threadStatusChanged(let payload):
            let normalizedStatus = payload.statusType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedStatus == "active" {
                sawThreadActive = true
            } else if normalizedStatus == "idle", sawThreadActive {
                sawThreadIdleAfterActive = true
            }
        case .turnCompleted:
            sawTurnCompleted = true
        default:
            break
        }
    }
}
