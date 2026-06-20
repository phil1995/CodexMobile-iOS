import Foundation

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

    public nonisolated let notifications: AsyncStream<CodexServerNotification>
    public nonisolated let connectionEvents: AsyncStream<CodexConnectionEvent>

    private let notificationContinuation: AsyncStream<CodexServerNotification>.Continuation
    private let connectionEventContinuation: AsyncStream<CodexConnectionEvent>.Continuation
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder.codex

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pendingResponses: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var timeoutTasks: [Int: Task<Void, Never>] = [:]
    private var nextRequestID = 1
    private var connectedEndpoint: CodexServerEndpoint?

    public init() {
        var continuation: AsyncStream<CodexServerNotification>.Continuation?
        self.notifications = AsyncStream { streamContinuation in
            continuation = streamContinuation
        }
        guard let continuation else {
            fatalError("Could not create notification stream")
        }
        self.notificationContinuation = continuation

        var connectionEventContinuation: AsyncStream<CodexConnectionEvent>.Continuation?
        self.connectionEvents = AsyncStream { streamContinuation in
            connectionEventContinuation = streamContinuation
        }
        guard let connectionEventContinuation else {
            fatalError("Could not create connection event stream")
        }
        self.connectionEventContinuation = connectionEventContinuation
    }

    deinit {
        receiveTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        notificationContinuation.finish()
        connectionEventContinuation.finish()
    }

    public func connect(to endpoint: CodexServerEndpoint) async throws {
        guard let url = endpoint.webSocketURL else {
            throw ClientError.invalidEndpoint
        }

        disconnect()

        let request = URLRequest(url: url, timeoutInterval: 12)
        let task = URLSession.shared.webSocketTask(with: request)
        webSocketTask = task
        connectedEndpoint = endpoint
        task.resume()

        receiveTask = Task { [weak self] in
            await self?.receiveLoop()
        }

        do {
            _ = try await rpc(
                method: "initialize",
                params: [
                    "clientInfo": .object([
                        "name": .string("CodexMobile"),
                        "title": .string("Codex Mobile"),
                        "version": .string("0.1.0")
                    ]),
                    "capabilities": .object([
                        "experimentalApi": .bool(true)
                    ])
                ],
                timeout: 12
            )
            try await notify(method: "initialized", params: nil)
            connectionEventContinuation.yield(.connected(endpoint))
        } catch {
            closeFailedConnection(with: error)
            throw error
        }
    }

    public func disconnect() {
        let endpoint = connectedEndpoint
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        connectedEndpoint = nil
        finishPending(with: ClientError.disconnected)
        if let endpoint {
            connectionEventContinuation.yield(.disconnected(endpoint, reason: nil))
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
        let threads = try await listThreads()
        let grouped = Dictionary(grouping: threads) { $0.cwd }
        return grouped.map { cwd, threads in
            CodexProject(
                cwd: cwd,
                threadCount: threads.count,
                updatedAt: threads.compactMap(\.updatedAt).max()
            )
        }
        .sorted { lhs, rhs in
            switch (lhs.updatedAt, rhs.updatedAt) {
            case let (left?, right?):
                return left > right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.cwd.localizedCaseInsensitiveCompare(rhs.cwd) == .orderedAscending
            }
        }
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

    private func notify(method: String, params: [String: JSONValue]?) async throws {
        guard let webSocketTask else {
            throw ClientError.disconnected
        }

        let request = RPCRequest(id: nil, method: method, params: params.map(JSONValue.object))
        let data = try encoder.encode(request)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ClientError.missingResponse
        }
        try await webSocketTask.send(.string(text))
    }

    private func rpc(
        method: String,
        params: [String: JSONValue]?,
        timeout: TimeInterval = 30
    ) async throws -> JSONValue {
        guard webSocketTask != nil else {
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
                    try await self?.send(request)
                } catch {
                    await self?.failRequestIfPending(requestID, error: error)
                }
            }
        }
    }

    private func send(_ request: RPCRequest) async throws {
        guard let webSocketTask else {
            throw ClientError.disconnected
        }

        let data = try encoder.encode(request)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ClientError.missingResponse
        }
        try await webSocketTask.send(.string(text))
    }

    private func receiveLoop() async {
        while !Task.isCancelled {
            guard let webSocketTask else {
                finishPending(with: ClientError.disconnected)
                return
            }

            do {
                let message = try await webSocketTask.receive()
                try handle(message: message)
            } catch {
                closeAfterReceiveFailure(error)
                return
            }
        }
    }

    private func closeAfterReceiveFailure(_ error: Error) {
        let endpoint = connectedEndpoint
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        connectedEndpoint = nil
        receiveTask = nil
        finishPending(with: error)
        if let endpoint {
            connectionEventContinuation.yield(.disconnected(endpoint, reason: error.localizedDescription))
        }
    }

    private func closeFailedConnection(with error: Error) {
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        connectedEndpoint = nil
        finishPending(with: error)
    }

    private func handle(message: URLSessionWebSocketTask.Message) throws {
        let data: Data
        switch message {
        case .data(let value):
            data = value
        case .string(let value):
            data = Data(value.utf8)
        @unknown default:
            return
        }

        let response = try decoder.decode(RPCResponse.self, from: data)
        if let method = response.method {
            notificationContinuation.yield(CodexServerNotification(method: method, params: response.params))
            return
        }

        guard let id = response.id?.intValue else {
            return
        }

        if let error = response.error {
            failRequestIfPending(id, error: ClientError.server(error))
            return
        }

        guard let continuation = pendingResponses.removeValue(forKey: id) else {
            return
        }
        timeoutTasks[id]?.cancel()
        timeoutTasks.removeValue(forKey: id)
        continuation.resume(returning: response.result ?? .null)
    }

    private func failRequestIfPending(_ id: Int, error: Error) {
        guard let continuation = pendingResponses.removeValue(forKey: id) else {
            return
        }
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
