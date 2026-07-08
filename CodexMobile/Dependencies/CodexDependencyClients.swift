import CodexConnectionKit
import Dependencies
import DependenciesMacros
import Foundation

@DependencyClient
nonisolated struct CodexServiceDiscoveryClient: Sendable {
    var discover: @Sendable (_ timeout: TimeInterval) async -> [CodexServerEndpoint] = { _ in [] }
    var discoverFirst: @Sendable (_ timeout: TimeInterval) async -> CodexServerEndpoint?
    var stop: @Sendable () -> Void
}

extension CodexServiceDiscoveryClient {
    nonisolated static var live: Self {
        let discovery = CodexServiceDiscovery()
        return Self(
            discover: { timeout in
                await discovery.discover(timeout: timeout)
            },
            discoverFirst: { timeout in
                await discovery.discoverFirst(timeout: timeout)
            },
            stop: {
                discovery.stop()
            }
        )
    }
}

/// Persists the last successful Bonjour-resolved hostname and port.
///
/// The cache is only a startup fast path: a direct connection attempt may fail if the Mac was renamed,
/// the bridge port changed, or the service is unavailable. Discovery remains the fallback and refreshes
/// this value after the next successful connection.
@DependencyClient
nonisolated struct CodexEndpointCacheClient: Sendable {
    var load: @Sendable () -> CodexServerEndpoint?
    var save: @Sendable (_ endpoint: CodexServerEndpoint) -> Void
    var clear: @Sendable () -> Void
}

extension CodexEndpointCacheClient {
    nonisolated static var live: Self {
        let key = "CodexMobile.lastServerEndpoint.v1"

        return Self(
            load: {
                guard let data = UserDefaults.standard.data(forKey: key) else {
                    return nil
                }
                return try? JSONDecoder().decode(CodexServerEndpoint.self, from: data)
            },
            save: { endpoint in
                guard let data = try? JSONEncoder().encode(endpoint) else {
                    return
                }
                UserDefaults.standard.set(data, forKey: key)
            },
            clear: {
                UserDefaults.standard.removeObject(forKey: key)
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
    var connect: @Sendable (_ endpoint: CodexServerEndpoint, _ handshakeTimeout: TimeInterval?) async throws -> Void
    var disconnect: @Sendable () async -> Void
    var listModels: @Sendable (_ includeHidden: Bool) async throws -> [CodexModel]
    var readConfig: @Sendable (_ cwd: String?) async throws -> CodexConfigSnapshot
    var setDefaults: @Sendable (_ model: String?, _ reasoningEffort: CodexReasoningEffort?) async throws -> Void
    var listThreads: @Sendable (_ cwd: String?) async throws -> [CodexThread]
    var listProjects: @Sendable () async throws -> [CodexProject]
    var readThread: @Sendable (_ threadID: String) async throws -> CodexThread
    var archiveThread: @Sendable (_ threadID: String) async throws -> Void
    var deleteThread: @Sendable (_ threadID: String) async throws -> Void
    var resumeThread: @Sendable (_ threadID: String, _ cwd: String?, _ model: String?) async throws -> CodexSessionConfiguration
    var startThread: @Sendable (_ cwd: String?, _ model: String?, _ reasoningEffort: CodexReasoningEffort?) async throws -> CodexSessionConfiguration
    var startTurn: @Sendable (
        _ threadID: String,
        _ text: String,
        _ cwd: String?,
        _ model: String?,
        _ reasoningEffort: CodexReasoningEffort?
    ) async throws -> CodexTurn
    var steerTurn: @Sendable (
        _ threadID: String,
        _ expectedTurnID: String,
        _ text: String
    ) async throws -> String
}

extension CodexServerClient {
    nonisolated static var live: Self {
        let client = CodexClient()
        return Self(
            notifications: {
                client.notificationStream()
            },
            connectionEvents: {
                client.connectionEventStream()
            },
            connect: { endpoint, handshakeTimeout in
                try await client.connect(to: endpoint, handshakeTimeout: handshakeTimeout ?? 12)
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
            archiveThread: { threadID in
                try await client.archiveThread(threadID: threadID)
            },
            deleteThread: { threadID in
                try await client.deleteThread(threadID: threadID)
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
            },
            steerTurn: { threadID, expectedTurnID, text in
                try await client.steerTurn(
                    threadID: threadID,
                    expectedTurnID: expectedTurnID,
                    text: text
                )
            }
        )
    }
}

extension DependencyValues {
    @DependencyEntry(liveValue: CodexServiceDiscoveryClient.live)
    var codexServiceDiscovery: CodexServiceDiscoveryClient = CodexServiceDiscoveryClient()

    @DependencyEntry(liveValue: CodexEndpointCacheClient.live)
    var codexEndpointCache: CodexEndpointCacheClient = CodexEndpointCacheClient()

    @DependencyEntry(liveValue: CodexServerClient.live)
    var codexServerClient: CodexServerClient = CodexServerClient()
}
