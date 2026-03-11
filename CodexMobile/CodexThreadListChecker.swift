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
        onUpdate: (@Sendable ([ConversationTurn]) async -> Void)? = nil,
        onThreadEvent: (@Sendable (CodexThreadStreamEvent) async -> Void)? = nil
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
                    onUpdate: onUpdate,
                    onThreadEvent: onThreadEvent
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
            let session = try CodexConnectionSession(
                endpoint: CodexWebSocketEndpoint(host: host, port: port),
                clientName: clientName,
                clientVersion: "0.1.0",
                timeout: timeout
            )
            defer {
                Task {
                    await session.close()
                }
            }

            let threads = try await session.refreshThreads(
                limit: 50,
                archived: false,
                sortKey: "updated_at",
                resumeFirstThread: resumeFirstThread
            )
            let resumedThreadID = resumeFirstThread ? threads.first?.id : nil

            return ThreadListCheckResult(
                connectedHost: host,
                port: port,
                threads: threads.map {
                    SessionThread(
                        id: $0.id,
                        title: $0.title,
                        preview: $0.preview,
                        cwd: $0.cwd,
                        updatedAt: $0.updatedAt
                    )
                },
                resumedThreadID: resumedThreadID,
                attempts: []
            )
        } catch {
            throw wrappedError(host: host, stage: "thread/list", underlying: error)
        }
    }

    private static func loadConversationOnSingleHost(
        host: String,
        port: Int,
        threadID: String,
        clientName: String,
        timeout: TimeInterval
    ) async throws -> [ConversationTurn] {
        let session = try CodexConnectionSession(
            endpoint: CodexWebSocketEndpoint(host: host, port: port),
            clientName: clientName,
            clientVersion: "0.1.0",
            timeout: timeout
        )
        defer {
            Task {
                await session.close()
            }
        }

        let turns = try await session.loadConversation(threadID: threadID)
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
        onUpdate: (@Sendable ([ConversationTurn]) async -> Void)?,
        onThreadEvent: (@Sendable (CodexThreadStreamEvent) async -> Void)?
    ) async throws {
        let session = try CodexConnectionSession(
            endpoint: CodexWebSocketEndpoint(host: host, port: port),
            clientName: clientName,
            clientVersion: "0.1.0",
            timeout: timeout
        )
        defer {
            Task {
                await session.close()
            }
        }

        _ = try await session.sendMessage(
            threadID: threadID,
            message: message,
            onUpdate: { turns in
                guard let onUpdate else {
                    return
                }
                await onUpdate(
                    turns.map {
                        ConversationTurn(
                            id: $0.id,
                            role: $0.role,
                            text: $0.text,
                            timestamp: $0.timestamp
                        )
                    }
                )
            },
            onThreadEvent: { event in
                await onThreadEvent?(event)
            }
        )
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
