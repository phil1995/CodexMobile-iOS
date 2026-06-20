import CodexConnectionKit
import Dependencies
import DependenciesMacros
import Foundation

@DependencyClient
nonisolated struct CodexServiceDiscoveryClient: Sendable {
    var discover: @Sendable (_ timeout: TimeInterval) async -> [CodexServerEndpoint] = { _ in [] }
    var stop: @Sendable () -> Void
}

extension CodexServiceDiscoveryClient {
    nonisolated static var live: Self {
        let discovery = CodexServiceDiscovery()
        return Self(
            discover: { timeout in
                await discovery.discover(timeout: timeout)
            },
            stop: {
                discovery.stop()
            }
        )
    }
}

@DependencyClient
nonisolated struct CodexServerClient: Sendable {
    var notifications: @Sendable () -> AsyncStream<CodexServerNotification> = {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
    var connectionEvents: @Sendable () -> AsyncStream<CodexConnectionEvent> = {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
    var connect: @Sendable (_ endpoint: CodexServerEndpoint) async throws -> Void
    var disconnect: @Sendable () async -> Void
    var listModels: @Sendable (_ includeHidden: Bool) async throws -> [CodexModel]
    var readConfig: @Sendable (_ cwd: String?) async throws -> CodexConfigSnapshot
    var setDefaults: @Sendable (_ model: String?, _ reasoningEffort: CodexReasoningEffort?) async throws -> Void
    var listThreads: @Sendable (_ cwd: String?) async throws -> [CodexThread]
    var listProjects: @Sendable () async throws -> [CodexProject]
    var readThread: @Sendable (_ threadID: String) async throws -> CodexThread
    var resumeThread: @Sendable (_ threadID: String, _ cwd: String?, _ model: String?) async throws -> CodexSessionConfiguration
    var startThread: @Sendable (_ cwd: String?, _ model: String?, _ reasoningEffort: CodexReasoningEffort?) async throws -> CodexSessionConfiguration
    var startTurn: @Sendable (
        _ threadID: String,
        _ text: String,
        _ cwd: String?,
        _ model: String?,
        _ reasoningEffort: CodexReasoningEffort?
    ) async throws -> CodexTurn
}

extension CodexServerClient {
    nonisolated static var live: Self {
        let client = CodexClient()
        return Self(
            notifications: {
                client.notifications
            },
            connectionEvents: {
                client.connectionEvents
            },
            connect: { endpoint in
                try await client.connect(to: endpoint)
            },
            disconnect: {
                await client.disconnect()
            },
            listModels: { includeHidden in
                try await client.listModels(includeHidden: includeHidden)
            },
            readConfig: { cwd in
                try await client.readConfig(cwd: cwd)
            },
            setDefaults: { model, reasoningEffort in
                try await client.setDefaults(model: model, reasoningEffort: reasoningEffort)
            },
            listThreads: { cwd in
                try await client.listThreads(cwd: cwd)
            },
            listProjects: {
                try await client.listProjects()
            },
            readThread: { threadID in
                try await client.readThread(threadID: threadID)
            },
            resumeThread: { threadID, cwd, model in
                try await client.resumeThread(threadID: threadID, cwd: cwd, model: model)
            },
            startThread: { cwd, model, reasoningEffort in
                try await client.startThread(cwd: cwd, model: model, reasoningEffort: reasoningEffort)
            },
            startTurn: { threadID, text, cwd, model, reasoningEffort in
                try await client.startTurn(
                    threadID: threadID,
                    text: text,
                    cwd: cwd,
                    model: model,
                    reasoningEffort: reasoningEffort
                )
            }
        )
    }
}

extension DependencyValues {
    @DependencyEntry(liveValue: CodexServiceDiscoveryClient.live)
    var codexServiceDiscovery: CodexServiceDiscoveryClient = CodexServiceDiscoveryClient()

    @DependencyEntry(liveValue: CodexServerClient.live)
    var codexServerClient: CodexServerClient = CodexServerClient()
}
