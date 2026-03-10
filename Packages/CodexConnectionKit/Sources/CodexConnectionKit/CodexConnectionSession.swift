import Foundation

public enum CodexConnectionSessionState: String, Sendable {
    case idle
    case connecting
    case connected
    case failed
}

public struct CodexConnectionSessionSnapshot: Sendable {
    public let endpoint: CodexWebSocketEndpoint
    public let state: CodexConnectionSessionState
    public let threads: [CodexThreadSummary]
    public let conversations: [String: [CodexConversationTurn]]
    public let conversationStatus: [String: String]
    public let lastErrorDescription: String?

    public init(
        endpoint: CodexWebSocketEndpoint,
        state: CodexConnectionSessionState,
        threads: [CodexThreadSummary],
        conversations: [String: [CodexConversationTurn]],
        conversationStatus: [String: String],
        lastErrorDescription: String?
    ) {
        self.endpoint = endpoint
        self.state = state
        self.threads = threads
        self.conversations = conversations
        self.conversationStatus = conversationStatus
        self.lastErrorDescription = lastErrorDescription
    }
}

public enum CodexConnectionSessionError: Error, LocalizedError {
    case noAssistantResponse

    public var errorDescription: String? {
        switch self {
        case .noAssistantResponse:
            return "Turn completed without any streamed or persisted assistant response"
        }
    }
}

public actor CodexConnectionSession {
    private let endpoint: CodexWebSocketEndpoint
    private let clientName: String
    private let clientVersion: String
    private let timeout: TimeInterval
    private let client: CodexWebSocketRPCClient

    private var didHandshake = false
    private var state: CodexConnectionSessionState = .idle
    private var threads: [CodexThreadSummary] = []
    private var conversations: [String: [CodexConversationTurn]] = [:]
    private var conversationStatus: [String: String] = [:]
    private var lastErrorDescription: String?

    public init(
        endpoint: CodexWebSocketEndpoint,
        clientName: String = "CodexConnectionSession",
        clientVersion: String = "0.1.0",
        timeout: TimeInterval = 6
    ) throws {
        self.endpoint = endpoint
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.timeout = timeout
        self.client = try CodexWebSocketRPCClient(endpoint: endpoint, timeout: timeout)
    }

    deinit {
        let client = self.client
        Task {
            await client.close()
        }
    }

    public func snapshot() -> CodexConnectionSessionSnapshot {
        CodexConnectionSessionSnapshot(
            endpoint: endpoint,
            state: state,
            threads: threads,
            conversations: conversations,
            conversationStatus: conversationStatus,
            lastErrorDescription: lastErrorDescription
        )
    }

    public func connect() async throws {
        if didHandshake {
            return
        }

        state = .connecting
        do {
            try await performHandshake(
                clientName: clientName,
                clientVersion: clientVersion,
                using: client
            )
            didHandshake = true
            state = .connected
            lastErrorDescription = nil
        } catch {
            state = .failed
            lastErrorDescription = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func refreshThreads(
        limit: Int = 50,
        archived: Bool = false,
        sortKey: String = "updated_at",
        resumeFirstThread: Bool = false
    ) async throws -> [CodexThreadSummary] {
        try await connect()

        do {
            let loadedThreads = try await client.listThreads(
                limit: limit,
                archived: archived,
                sortKey: sortKey
            )
            threads = loadedThreads

            if resumeFirstThread, let firstThreadID = loadedThreads.first?.id {
                try await client.resumeThread(threadID: firstThreadID)
            }

            state = .connected
            lastErrorDescription = nil
            return loadedThreads
        } catch {
            state = .failed
            lastErrorDescription = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func loadConversation(threadID: String) async throws -> [CodexConversationTurn] {
        try await connect()
        conversationStatus[threadID] = "Loading"

        do {
            let turns = try await client.readConversation(threadID: threadID)
            conversations[threadID] = turns
            conversationStatus[threadID] = "Loaded (\(turns.count) turns)"
            state = .connected
            lastErrorDescription = nil
            return turns
        } catch {
            conversationStatus[threadID] = "Failed (\(error.localizedDescription))"
            state = .failed
            lastErrorDescription = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func sendMessage(
        threadID: String,
        message: String,
        onUpdate: (@Sendable ([CodexConversationTurn]) async -> Void)? = nil
    ) async throws -> [CodexConversationTurn] {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return conversations[threadID] ?? []
        }

        try await connect()
        conversationStatus[threadID] = "Sending"

        do {
            let initialTurns = try await client.readConversation(threadID: threadID)
            let accumulator = ConversationTurnAccumulator(initialTurns: initialTurns)

            try await client.sendUserMessage(
                threadID: threadID,
                message: trimmed,
                timeout: timeout,
                requireTurnCompletion: true
            ) { [weak self] event in
                guard
                    let self,
                    case .agentMessageDelta(let payload) = event
                else {
                    return
                }

                let currentTurns = await accumulator.applyDelta(
                    itemID: payload.itemID,
                    delta: payload.delta
                )
                await self.storeConversation(
                    currentTurns,
                    for: threadID,
                    status: "Streaming"
                )
                if let onUpdate {
                    await onUpdate(currentTurns)
                }
            } onThreadEvent: { _ in }

            let streamedTurns = await accumulator.snapshotTurns()
            let finalTurns = try await reconcileConversationAfterCompletedSend(
                threadID: threadID,
                initialTurns: initialTurns,
                streamedTurns: streamedTurns
            )
            storeConversation(finalTurns, for: threadID, status: "Updated")
            if let onUpdate {
                await onUpdate(finalTurns)
            }
            lastErrorDescription = nil
            state = .connected
            return finalTurns
        } catch {
            conversationStatus[threadID] = "Failed (\(error.localizedDescription))"
            state = .failed
            lastErrorDescription = error.localizedDescription
            throw error
        }
    }

    public func close() async {
        await client.close()
        didHandshake = false
        state = .idle
    }

    private func storeConversation(
        _ turns: [CodexConversationTurn],
        for threadID: String,
        status: String
    ) {
        conversations[threadID] = turns
        conversationStatus[threadID] = status
    }

    private func reconcileConversationAfterCompletedSend(
        threadID: String,
        initialTurns: [CodexConversationTurn],
        streamedTurns: [CodexConversationTurn]
    ) async throws -> [CodexConversationTurn] {
        for attempt in 0..<6 {
            let turns = try await client.readConversation(threadID: threadID)
            if Self.hasNewAssistantTurn(in: turns, comparedTo: initialTurns) {
                return turns
            }
            if attempt < 5 {
                try await Task.sleep(for: .milliseconds(500))
            }
        }

        if Self.hasNewAssistantTurn(in: streamedTurns, comparedTo: initialTurns) {
            return streamedTurns
        }

        throw CodexConnectionSessionError.noAssistantResponse
    }

    private static func hasNewAssistantTurn(
        in turns: [CodexConversationTurn],
        comparedTo baselineTurns: [CodexConversationTurn]
    ) -> Bool {
        let baselineIDs = Set(baselineTurns.map(\.id))
        return turns.contains { turn in
            !baselineIDs.contains(turn.id) && isAssistantTurn(turn)
        }
    }

    private static func isAssistantTurn(_ turn: CodexConversationTurn) -> Bool {
        turn.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().contains("assistant")
    }
}

private actor ConversationTurnAccumulator {
    private var draftAssistantByItemID: [String: CodexConversationTurn]
    private var currentTurns: [CodexConversationTurn]

    init(initialTurns: [CodexConversationTurn]) {
        self.currentTurns = initialTurns
        self.draftAssistantByItemID = [:]
    }

    func applyDelta(itemID: String, delta: String) -> [CodexConversationTurn] {
        let existing = draftAssistantByItemID[itemID]
        let updated = CodexConversationTurn(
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

    func replace(with turns: [CodexConversationTurn]) {
        currentTurns = turns
        draftAssistantByItemID.removeAll()
    }

    func snapshotTurns() -> [CodexConversationTurn] {
        currentTurns
    }
}
