import Foundation
import Network

public actor CodexClient {
    private struct RPCRequest: Encodable {
        let jsonrpc = "2.0"
        let id: Int?
        let method: String
        let params: JSONValue?
    }

    private struct RPCResponse: Decodable {
        let id: JSONValue?
        let result: JSONValue?
        let error: RPCError?
        let method: String?
        let params: JSONValue?
    }

    private struct InitializeParams: Encodable {
        let clientInfo: ClientInfo
        let capabilities: ClientCapabilities
    }

    private struct ClientInfo: Encodable {
        let name: String
        let title: String
        let version: String
    }

    private struct ClientCapabilities: Encodable {
        let experimentalApi: Bool
    }

    public struct RPCError: Codable, Error, Equatable, Sendable {
        public let code: Int?
        public let message: String
    }

    public enum ClientError: LocalizedError, Sendable {
        case invalidEndpoint
        case disconnected
        case missingResponse
        case timeout(method: String)
        case server(RPCError)

        public var errorDescription: String? {
            switch self {
            case .invalidEndpoint:
                return "The Codex server endpoint is invalid."
            case .disconnected:
                return "Codex server is not connected."
            case .missingResponse:
                return "Codex server returned an empty response."
            case .timeout(let method):
                return "Codex server request timed out: \(method)."
            case .server(let error):
                return error.message
            }
        }
    }

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder.codex

    private var connection: NetworkConnection<WebSocket>?
    private var receiveTask: Task<Void, Never>?
    private var pendingResponses: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var timeoutTasks: [Int: Task<Void, Never>] = [:]
    private var nextRequestID = 1
    private var connectedEndpoint: CodexServerEndpoint?

    private var notificationSubscribers: [UUID: AsyncStream<CodexServerNotification>.Continuation] = [:]
    private var connectionEventSubscribers: [UUID: AsyncStream<CodexConnectionEvent>.Continuation] = [:]
    /// Stream IDs whose termination arrived before their registration hop onto the actor completed.
    private var prematurelyTerminatedSubscriberIDs: Set<UUID> = []

    public init() {}

    deinit {
        receiveTask?.cancel()
        notificationSubscribers.values.forEach { $0.finish() }
        connectionEventSubscribers.values.forEach { $0.finish() }
    }

    /// Creates an independent stream of server notifications.
    ///
    /// `AsyncStream` supports only a single consumer and terminates permanently when that consumer's
    /// task is cancelled. Listeners are cancelled and recreated across reconnects, so every call must
    /// hand out a fresh stream; events are fanned out to all live subscribers.
    public nonisolated func notificationStream() -> AsyncStream<CodexServerNotification> {
        let id = UUID()
        return AsyncStream { continuation in
            continuation.onTermination = { [weak self] _ in
                guard let self else {
                    return
                }
                Task { await self.removeNotificationSubscriber(id) }
            }
            Task { [weak self] in
                await self?.addNotificationSubscriber(id, continuation: continuation)
            }
        }
    }

    /// Creates an independent stream of connection lifecycle events. See ``notificationStream()``.
    public nonisolated func connectionEventStream() -> AsyncStream<CodexConnectionEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            continuation.onTermination = { [weak self] _ in
                guard let self else {
                    return
                }
                Task { await self.removeConnectionEventSubscriber(id) }
            }
            Task { [weak self] in
                await self?.addConnectionEventSubscriber(id, continuation: continuation)
            }
        }
    }

    private func addNotificationSubscriber(
        _ id: UUID,
        continuation: AsyncStream<CodexServerNotification>.Continuation
    ) {
        if prematurelyTerminatedSubscriberIDs.remove(id) != nil {
            continuation.finish()
            return
        }
        notificationSubscribers[id] = continuation
    }

    private func removeNotificationSubscriber(_ id: UUID) {
        if notificationSubscribers.removeValue(forKey: id) == nil {
            prematurelyTerminatedSubscriberIDs.insert(id)
        }
    }

    private func addConnectionEventSubscriber(
        _ id: UUID,
        continuation: AsyncStream<CodexConnectionEvent>.Continuation
    ) {
        if prematurelyTerminatedSubscriberIDs.remove(id) != nil {
            continuation.finish()
            return
        }
        connectionEventSubscribers[id] = continuation
    }

    private func removeConnectionEventSubscriber(_ id: UUID) {
        if connectionEventSubscribers.removeValue(forKey: id) == nil {
            prematurelyTerminatedSubscriberIDs.insert(id)
        }
    }

    private func yieldNotification(_ notification: CodexServerNotification) {
        for continuation in notificationSubscribers.values {
            continuation.yield(notification)
        }
    }

    private func yieldConnectionEvent(_ event: CodexConnectionEvent) {
        for continuation in connectionEventSubscribers.values {
            continuation.yield(event)
        }
    }

    public func connect(to endpoint: CodexServerEndpoint, handshakeTimeout: TimeInterval = 12) async throws {
        guard let url = endpoint.webSocketURL else {
            CodexLog.error("[connection] Invalid WebSocket endpoint endpoint=\(endpoint.logDescription)")
            throw ClientError.invalidEndpoint
        }

        await disconnect()

        CodexLog.info("[connection] Opening WebSocket endpoint=\(endpoint.logDescription) url=\(url.absoluteString)")
        let connection = NetworkConnection(to: .url(url)) {
            WebSocket { TCP() }
                .autoReplyPing(true)
        }
        connection.onStateUpdate { [weak self, weak connection] _, state in
            guard let connection else {
                return
            }
            Task {
                await self?.handleConnectionState(
                    state,
                    endpoint: endpoint,
                    connection: connection
                )
            }
        }
        self.connection = connection
        connectedEndpoint = endpoint

        receiveTask = Task { [weak self] in
            await self?.receiveLoop(for: connection)
        }

        do {
            try await performHandshake(
                clientName: "CodexMobile",
                clientTitle: "Codex Mobile",
                clientVersion: "0.1.0",
                using: connection,
                timeout: handshakeTimeout
            )
            guard self.connection === connection else {
                throw ClientError.disconnected
            }
            CodexLog.info("[connection] Handshake completed endpoint=\(endpoint.logDescription)")
            yieldConnectionEvent(.connected(endpoint))
        } catch {
            CodexLog.error("[connection] Handshake failed endpoint=\(endpoint.logDescription) error=\(CodexLog.describe(error))")
            await closeFailedConnection(connection, with: error)
            throw error
        }
    }

    public func disconnect() async {
        let endpoint = connectedEndpoint
        let connection = connection
        receiveTask?.cancel()
        receiveTask = nil
        self.connection = nil
        connectedEndpoint = nil
        finishPending(with: ClientError.disconnected)
        if let connection {
            try? await connection.close(reason: "Client disconnected")
        }
        if let endpoint {
            CodexLog.info("[connection] Disconnected endpoint=\(endpoint.logDescription)")
            yieldConnectionEvent(.disconnected(endpoint, reason: nil))
        }
    }

    public func listModels(includeHidden: Bool = false) async throws -> [CodexModel] {
        var allModels: [CodexModel] = []
        var cursor: String?

        repeat {
            var params: [String: JSONValue] = [
                "limit": .number(200),
                "includeHidden": .bool(includeHidden)
            ]
            if let cursor {
                params["cursor"] = .string(cursor)
            }

            let response = try await rpc(method: "model/list", params: params)
            let page = try response.decoded(as: ModelListResponse.self)
            allModels.append(contentsOf: page.data)
            cursor = page.nextCursor
        } while cursor?.isEmpty == false

        return allModels
    }

    public func readConfig(cwd: String? = nil) async throws -> CodexConfigSnapshot {
        var params: [String: JSONValue] = ["includeLayers": .bool(false)]
        if let cwd, !cwd.isEmpty {
            params["cwd"] = .string(cwd)
        }
        let response = try await rpc(method: "config/read", params: params)
        return try response.decoded()
    }

    public func writeConfigValue(keyPath: String, value: JSONValue) async throws {
        _ = try await rpc(
            method: "config/value/write",
            params: [
                "keyPath": .string(keyPath),
                "mergeStrategy": .string("upsert"),
                "value": value
            ]
        )
    }

    public func setDefaults(model: String?, reasoningEffort: CodexReasoningEffort?) async throws {
        if let model, !model.isEmpty {
            try await writeConfigValue(keyPath: "model", value: .string(model))
        }
        if let reasoningEffort {
            try await writeConfigValue(
                keyPath: "model_reasoning_effort",
                value: .string(reasoningEffort.rawValue)
            )
        }
    }

    public func listThreads(cwd: String? = nil) async throws -> [CodexThread] {
        var allThreads: [CodexThread] = []
        var cursor: String?
        var seenCursors = Set<String>()

        while true {
            var params: [String: JSONValue] = [
                "archived": .bool(false),
                "sortKey": .string("updated_at"),
                "limit": .number(200)
            ]
            if let cwd, !cwd.isEmpty {
                params["cwd"] = .string(cwd)
            }
            if let cursor {
                params["cursor"] = .string(cursor)
            }

            let response = try await rpc(method: "thread/list", params: params)
            let page = try response.decoded(as: ThreadListResponse.self)
            allThreads.append(contentsOf: page.data)

            guard let nextCursor = page.nextCursor,
                  !nextCursor.isEmpty,
                  !seenCursors.contains(nextCursor) else {
                break
            }

            seenCursors.insert(nextCursor)
            cursor = nextCursor
        }

        return allThreads
    }

    public func listProjects() async throws -> [CodexProject] {
        CodexProject.projects(from: try await listThreads())
    }

    public func readThread(threadID: String) async throws -> CodexThread {
        let response = try await rpc(
            method: "thread/read",
            params: [
                "threadId": .string(threadID),
                "includeTurns": .bool(true)
            ]
        )
        return try response.decoded(as: ThreadReadResponse.self).thread
    }

    public func archiveThread(threadID: String) async throws {
        _ = try await rpc(
            method: "thread/archive",
            params: [
                "threadId": .string(threadID)
            ]
        )
    }

    public func deleteThread(threadID: String) async throws {
        try await archiveThread(threadID: threadID)
    }

    public func resumeThread(
        threadID: String,
        cwd: String?,
        model: String?
    ) async throws -> CodexSessionConfiguration {
        var params: [String: JSONValue] = ["threadId": .string(threadID)]
        if let cwd, !cwd.isEmpty {
            params["cwd"] = .string(cwd)
        }
        if let model, !model.isEmpty {
            params["model"] = .string(model)
        }

        let response = try await rpc(method: "thread/resume", params: params)
        return try response.decoded()
    }

    public func startThread(
        cwd: String?,
        model: String?,
        reasoningEffort: CodexReasoningEffort?
    ) async throws -> CodexSessionConfiguration {
        var params: [String: JSONValue] = ["ephemeral": .bool(false)]
        if let cwd, !cwd.isEmpty {
            params["cwd"] = .string(cwd)
        }
        if let model, !model.isEmpty {
            params["model"] = .string(model)
        }
        if let reasoningEffort {
            params["config"] = .object([
                "model_reasoning_effort": .string(reasoningEffort.rawValue)
            ])
        }

        let response = try await rpc(method: "thread/start", params: params)
        return try response.decoded()
    }

    public func startTurn(
        threadID: String,
        text: String,
        cwd: String?,
        model: String?,
        reasoningEffort: CodexReasoningEffort?
    ) async throws -> CodexTurn {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID),
            "input": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text)
                ])
            ])
        ]
        if let cwd, !cwd.isEmpty {
            params["cwd"] = .string(cwd)
        }
        if let model, !model.isEmpty {
            params["model"] = .string(model)
        }
        if let reasoningEffort {
            params["effort"] = .string(reasoningEffort.rawValue)
        }

        let response = try await rpc(method: "turn/start", params: params, timeout: 45)
        return try response.decoded(as: TurnStartResponse.self).turn
    }

    public func steerTurn(
        threadID: String,
        expectedTurnID: String,
        text: String
    ) async throws -> String {
        let response = try await rpc(
            method: "turn/steer",
            params: [
                "threadId": .string(threadID),
                "expectedTurnId": .string(expectedTurnID),
                "input": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(text)
                    ])
                ])
            ],
            timeout: 45
        )
        return try response.decoded(as: TurnSteerResponse.self).turnID
    }

    private func performHandshake(
        clientName: String,
        clientTitle: String,
        clientVersion: String,
        using connection: NetworkConnection<WebSocket>,
        timeout: TimeInterval = 12
    ) async throws {
        CodexLog.info("[connection] Performing handshake connectionID=\(connection.id)")
        _ = try await rpc(
            method: "initialize",
            params: InitializeParams(
                clientInfo: ClientInfo(
                    name: clientName,
                    title: clientTitle,
                    version: clientVersion
                ),
                capabilities: ClientCapabilities(experimentalApi: true)
            ),
            timeout: timeout,
            using: connection
        )
        try await notify(method: "initialized", params: nil, using: connection)
    }

    private func notify(
        method: String,
        params: [String: JSONValue]?,
        using connection: NetworkConnection<WebSocket>
    ) async throws {
        guard self.connection === connection else {
            throw ClientError.disconnected
        }

        let request = RPCRequest(id: nil, method: method, params: params.map(JSONValue.object))
        let data = try encoder.encode(request)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ClientError.missingResponse
        }
        CodexLog.debug("[rpc] -> notification method=\(method) bytes=\(data.count)")
        try await connection.send(text)
    }

    private func rpc<Params: Encodable>(
        method: String,
        params: Params,
        timeout: TimeInterval = 30,
        using connection: NetworkConnection<WebSocket>? = nil
    ) async throws -> JSONValue {
        let data = try encoder.encode(params)
        let value = try decoder.decode(JSONValue.self, from: data)
        return try await rpc(
            method: method,
            params: value.objectValue,
            timeout: timeout,
            using: connection
        )
    }

    private func rpc(
        method: String,
        params: [String: JSONValue]?,
        timeout: TimeInterval = 30,
        using expectedConnection: NetworkConnection<WebSocket>? = nil
    ) async throws -> JSONValue {
        guard let connection else {
            throw ClientError.disconnected
        }
        if let expectedConnection, connection !== expectedConnection {
            throw ClientError.disconnected
        }

        let requestID = nextRequestID
        nextRequestID += 1
        let request = RPCRequest(id: requestID, method: method, params: params.map(JSONValue.object))

        return try await withCheckedThrowingContinuation { continuation in
            pendingResponses[requestID] = continuation
            timeoutTasks[requestID] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                await self?.failRequestIfPending(requestID, error: ClientError.timeout(method: method))
            }

            Task { [weak self] in
                do {
                    try await self?.send(request, using: connection)
                } catch {
                    await self?.failRequestIfPending(requestID, error: error)
                }
            }
        }
    }

    private func send(
        _ request: RPCRequest,
        using connection: NetworkConnection<WebSocket>
    ) async throws {
        guard self.connection === connection else {
            throw ClientError.disconnected
        }

        let data = try encoder.encode(request)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ClientError.missingResponse
        }
        CodexLog.debug("[rpc] -> request id=\(request.id ?? -1) method=\(request.method) bytes=\(data.count)")
        try await connection.send(text)
    }

    private func receiveLoop(for connection: NetworkConnection<WebSocket>) async {
        CodexLog.debug("[connection] Receive loop started connectionID=\(connection.id)")
        while !Task.isCancelled {
            guard self.connection === connection else {
                return
            }

            do {
                let message = try await connection.receive()
                guard self.connection === connection else {
                    return
                }
                try handle(message: message)
            } catch is CancellationError {
                CodexLog.debug("[connection] Receive loop cancelled connectionID=\(connection.id)")
                return
            } catch {
                CodexLog.error("[connection] Receive loop failed connectionID=\(connection.id) error=\(CodexLog.describe(error))")
                closeAfterReceiveFailure(error, from: connection)
                return
            }
        }
    }

    private func closeAfterReceiveFailure(
        _ error: Error,
        from connection: NetworkConnection<WebSocket>
    ) {
        guard self.connection === connection else {
            return
        }
        let endpoint = connectedEndpoint
        self.connection = nil
        connectedEndpoint = nil
        receiveTask = nil
        finishPending(with: error)
        if let endpoint {
            CodexLog.warning("[connection] Closed after receive failure endpoint=\(endpoint.logDescription) error=\(CodexLog.describe(error))")
            yieldConnectionEvent(.disconnected(endpoint, reason: error.localizedDescription))
        }
    }

    private func closeFailedConnection(
        _ connection: NetworkConnection<WebSocket>,
        with error: Error
    ) async {
        guard self.connection === connection else {
            try? await connection.close(reason: "Superseded connection failed")
            return
        }
        receiveTask?.cancel()
        receiveTask = nil
        self.connection = nil
        connectedEndpoint = nil
        finishPending(with: error)
        try? await connection.close(reason: "Connection failed")
    }

    private func handle(message: WebSocket.Message<Data>) throws {
        let data = message.content

        let response = try decoder.decode(RPCResponse.self, from: data)
        if let method = response.method {
            CodexLog.debug("[rpc] <- notification method=\(method) bytes=\(data.count)")
            yieldNotification(CodexServerNotification(method: method, params: response.params))
            return
        }

        guard let id = response.id?.intValue else {
            CodexLog.warning("[rpc] <- response missing id bytes=\(data.count)")
            return
        }

        if let error = response.error {
            CodexLog.warning("[rpc] <- error id=\(id) code=\(error.code.map(String.init) ?? "nil") message=\(error.message)")
            failRequestIfPending(id, error: ClientError.server(error))
            return
        }

        guard let continuation = pendingResponses.removeValue(forKey: id) else {
            CodexLog.warning("[rpc] <- unexpected response id=\(id) bytes=\(data.count)")
            return
        }
        CodexLog.debug("[rpc] <- response id=\(id) bytes=\(data.count)")
        timeoutTasks[id]?.cancel()
        timeoutTasks.removeValue(forKey: id)
        continuation.resume(returning: response.result ?? .null)
    }

    private func failRequestIfPending(_ id: Int, error: Error) {
        guard let continuation = pendingResponses.removeValue(forKey: id) else {
            return
        }
        CodexLog.warning("[rpc] Failing pending request id=\(id) error=\(CodexLog.describe(error))")
        timeoutTasks[id]?.cancel()
        timeoutTasks.removeValue(forKey: id)
        continuation.resume(throwing: error)
    }

    private func finishPending(with error: Error) {
        let continuations = pendingResponses
        pendingResponses.removeAll()
        timeoutTasks.values.forEach { $0.cancel() }
        timeoutTasks.removeAll()

        for continuation in continuations.values {
            continuation.resume(throwing: error)
        }
    }

    private func handleConnectionState(
        _ state: NetworkChannel<WebSocket>.State,
        endpoint: CodexServerEndpoint,
        connection: NetworkConnection<WebSocket>
    ) {
        switch state {
        case .setup:
            CodexLog.debug("[connection] State setup endpoint=\(endpoint.logDescription)")
        case .preparing:
            CodexLog.debug("[connection] State preparing endpoint=\(endpoint.logDescription)")
        case .ready:
            CodexLog.info("[connection] Transport ready endpoint=\(endpoint.logDescription)")
        case .waiting(let error):
            CodexLog.warning("[connection] State waiting endpoint=\(endpoint.logDescription) error=\(CodexLog.describe(error))")
        case .failed(let error):
            CodexLog.error("[connection] State failed endpoint=\(endpoint.logDescription) error=\(CodexLog.describe(error))")
            closeAfterReceiveFailure(error, from: connection)
        case .cancelled:
            CodexLog.info("[connection] State cancelled endpoint=\(endpoint.logDescription)")
        @unknown default:
            CodexLog.warning("[connection] State unknown endpoint=\(endpoint.logDescription)")
        }
    }
}

private struct ModelListResponse: Decodable {
    let data: [CodexModel]
    let nextCursor: String?
}

private struct ThreadListResponse: Decodable {
    let data: [CodexThread]
    let nextCursor: String?
}

private struct ThreadReadResponse: Decodable {
    let thread: CodexThread
}

private struct TurnStartResponse: Decodable {
    let turn: CodexTurn
}

private struct TurnSteerResponse: Decodable {
    let turnID: String

    enum CodingKeys: String, CodingKey {
        case turnID = "turnId"
        case turnIDSnake = "turn_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.turnID = try container.decodeIfPresent(String.self, forKey: .turnID)
            ?? container.decode(String.self, forKey: .turnIDSnake)
    }
}
