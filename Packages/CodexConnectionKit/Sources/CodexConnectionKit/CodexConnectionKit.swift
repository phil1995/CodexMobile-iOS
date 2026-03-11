import Foundation
import Network

public struct CodexClientInfo: Encodable, Sendable {
    public let name: String
    public let version: String

    public init(name: String, version: String) {
        self.name = name
        self.version = version
    }
}

public struct CodexWebSocketEndpoint: Sendable {
    public let host: String
    public let port: Int
    public let path: String

    public init(host: String, port: Int, path: String = "/") {
        self.host = host
        self.port = port
        self.path = path
    }

    public func websocketURL() -> URL? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            return nil
        }

        let normalizedPath: String = {
            let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPath.isEmpty else {
                return "/"
            }
            return trimmedPath.hasPrefix("/") ? trimmedPath : "/\(trimmedPath)"
        }()

        if var components = URLComponents(string: trimmedHost), components.host != nil {
            components.scheme = components.scheme ?? "ws"
            components.port = port
            if components.path.isEmpty {
                components.path = normalizedPath
            }
            return components.url
        }

        var hostLiteral = trimmedHost
        if hostLiteral.hasPrefix("[") && hostLiteral.hasSuffix("]") {
            hostLiteral.removeFirst()
            hostLiteral.removeLast()
        }
        hostLiteral = hostLiteral.replacingOccurrences(of: "%", with: "%25")
        if hostLiteral.contains(":") {
            hostLiteral = "[\(hostLiteral)]"
        }

        return URL(string: "ws://\(hostLiteral):\(port)\(normalizedPath)")
    }
}

public struct CodexRPCError: Decodable, Error, Sendable {
    public let code: Int
    public let message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
}

public enum CodexConnectionError: Error, LocalizedError {
    case invalidEndpoint(String, Int)
    case operationTimedOut
    case responseTimeout(Int)
    case missingResult(Int)
    case turnFailed(String)
    case rpcError(CodexRPCError)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let host, let port):
            return "Invalid WS URL for \(host):\(port)"
        case .operationTimedOut:
            return "Operation timed out"
        case .responseTimeout(let id):
            return "Response timeout for id \(id)"
        case .missingResult(let id):
            return "Missing result for response id \(id)"
        case .turnFailed(let message):
            return message
        case .rpcError(let error):
            return error.message
        }
    }
}

public struct CodexConversationTurn: Sendable, Equatable, Hashable, Codable {
    public let id: String
    public let role: String
    public let text: String
    public let timestamp: String?

    public init(id: String, role: String, text: String, timestamp: String?) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
    }
}

public enum CodexItemStreamEvent: Sendable, Equatable {
    case itemStarted(CodexItemLifecycleEvent)
    case itemCompleted(CodexItemLifecycleEvent)
    case agentMessageDelta(CodexAgentMessageDeltaEvent)
}

public struct CodexItemLifecycleEvent: Sendable, Equatable {
    public let itemID: String
    public let threadID: String?

    public init(itemID: String, threadID: String?) {
        self.itemID = itemID
        self.threadID = threadID
    }
}

public struct CodexAgentMessageDeltaEvent: Sendable, Equatable {
    public let itemID: String
    public let threadID: String?
    public let delta: String

    public init(itemID: String, threadID: String?, delta: String) {
        self.itemID = itemID
        self.threadID = threadID
        self.delta = delta
    }
}

public enum CodexThreadStreamEvent: Sendable, Equatable {
    case threadStarted(CodexThreadStartedEvent)
    case threadNameUpdated(CodexThreadNameUpdatedEvent)
    case threadStatusChanged(CodexThreadStatusChangedEvent)
    case threadArchived(threadID: String)
    case threadUnarchived(threadID: String)
    case turnStarted(CodexTurnStartedEvent)
    case turnCompleted(CodexTurnCompletedEvent)
    case turnPlanUpdated(CodexTurnPlanUpdatedEvent)
    case turnDiffUpdated(CodexTurnDiffUpdatedEvent)
    case turnError(CodexTurnErrorEvent)
    case itemStarted(CodexItemLifecycleEvent)
    case itemCompleted(CodexItemLifecycleEvent)
    case agentMessageDelta(CodexAgentMessageDeltaEvent)
    case reasoningSummaryTextDelta(CodexTextDeltaEvent)
    case reasoningSummaryBoundary(CodexReasoningSummaryBoundaryEvent)
    case reasoningTextDelta(CodexTextDeltaEvent)
    case planDelta(CodexTextDeltaEvent)
    case commandOutputDelta(CodexTextDeltaEvent)
    case fileChangeOutputDelta(CodexTextDeltaEvent)
    case terminalInteraction(CodexTerminalInteractionEvent)
    case requestUserInput(CodexRequestUserInputEvent)
    case threadTokenUsageUpdated(CodexThreadTokenUsageUpdatedEvent)
    case backgroundThread(CodexBackgroundThreadEvent)
    case accountRateLimitsUpdated(CodexAccountRateLimitsUpdatedEvent)
    case accountUpdated(CodexAccountUpdatedEvent)
    case accountLoginCompleted(CodexAccountLoginCompletedEvent)
}

public struct CodexThreadStartedEvent: Sendable, Equatable {
    public let threadID: String
    public let title: String?

    public init(threadID: String, title: String?) {
        self.threadID = threadID
        self.title = title
    }
}

public struct CodexThreadNameUpdatedEvent: Sendable, Equatable {
    public let threadID: String
    public let threadName: String?

    public init(threadID: String, threadName: String?) {
        self.threadID = threadID
        self.threadName = threadName
    }
}

public struct CodexThreadStatusChangedEvent: Sendable, Equatable {
    public let threadID: String
    public let statusType: String?

    public init(threadID: String, statusType: String?) {
        self.threadID = threadID
        self.statusType = statusType
    }
}

public struct CodexTurnStartedEvent: Sendable, Equatable {
    public let threadID: String
    public let turnID: String?

    public init(threadID: String, turnID: String?) {
        self.threadID = threadID
        self.turnID = turnID
    }
}

public struct CodexTurnCompletedEvent: Sendable, Equatable {
    public let threadID: String
    public let turnID: String?

    public init(threadID: String, turnID: String?) {
        self.threadID = threadID
        self.turnID = turnID
    }
}

public struct CodexTurnPlanUpdatedEvent: Sendable, Equatable {
    public let threadID: String
    public let turnID: String?
    public let explanation: String?

    public init(threadID: String, turnID: String?, explanation: String?) {
        self.threadID = threadID
        self.turnID = turnID
        self.explanation = explanation
    }
}

public struct CodexTurnDiffUpdatedEvent: Sendable, Equatable {
    public let threadID: String
    public let diff: String

    public init(threadID: String, diff: String) {
        self.threadID = threadID
        self.diff = diff
    }
}

public struct CodexTurnErrorEvent: Sendable, Equatable {
    public let threadID: String
    public let turnID: String?
    public let message: String
    public let willRetry: Bool

    public init(threadID: String, turnID: String?, message: String, willRetry: Bool) {
        self.threadID = threadID
        self.turnID = turnID
        self.message = message
        self.willRetry = willRetry
    }
}

public struct CodexTextDeltaEvent: Sendable, Equatable {
    public let itemID: String
    public let threadID: String?
    public let delta: String

    public init(itemID: String, threadID: String?, delta: String) {
        self.itemID = itemID
        self.threadID = threadID
        self.delta = delta
    }
}

public struct CodexTerminalInteractionEvent: Sendable, Equatable {
    public let itemID: String
    public let threadID: String?
    public let stdin: String

    public init(itemID: String, threadID: String?, stdin: String) {
        self.itemID = itemID
        self.threadID = threadID
        self.stdin = stdin
    }
}

public struct CodexRequestUserInputEvent: Sendable, Equatable {
    public let requestID: String?
    public let threadID: String?
    public let turnID: String?
    public let itemID: String?

    public init(requestID: String?, threadID: String?, turnID: String?, itemID: String?) {
        self.requestID = requestID
        self.threadID = threadID
        self.turnID = turnID
        self.itemID = itemID
    }
}

public struct CodexReasoningSummaryBoundaryEvent: Sendable, Equatable {
    public let itemID: String
    public let threadID: String?

    public init(itemID: String, threadID: String?) {
        self.itemID = itemID
        self.threadID = threadID
    }
}

public struct CodexThreadTokenUsageUpdatedEvent: Sendable, Equatable {
    public let threadID: String
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let reasoningTokens: Int?
    public let totalTokens: Int?

    public init(
        threadID: String,
        inputTokens: Int?,
        outputTokens: Int?,
        reasoningTokens: Int?,
        totalTokens: Int?
    ) {
        self.threadID = threadID
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.totalTokens = totalTokens
    }
}

public struct CodexBackgroundThreadEvent: Sendable, Equatable {
    public let threadID: String
    public let action: String

    public init(threadID: String, action: String) {
        self.threadID = threadID
        self.action = action
    }
}

public struct CodexAccountRateLimitsUpdatedEvent: Sendable, Equatable {
    public let rawJSON: String

    public init(rawJSON: String) {
        self.rawJSON = rawJSON
    }
}

public struct CodexAccountUpdatedEvent: Sendable, Equatable {
    public let authMode: String?

    public init(authMode: String?) {
        self.authMode = authMode
    }
}

public struct CodexAccountLoginCompletedEvent: Sendable, Equatable {
    public let loginID: String?
    public let success: Bool
    public let error: String?

    public init(loginID: String?, success: Bool, error: String?) {
        self.loginID = loginID
        self.success = success
        self.error = error
    }
}

public actor CodexWebSocketRPCClient {
    private let connection: NetworkConnection<WebSocket>
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let timeout: TimeInterval
    private var receiveLoopTask: Task<Void, Never>?
    private var pendingResponses: [Int: CheckedContinuation<Data, Error>] = [:]
    private var notificationContinuations: [UUID: AsyncStream<CodexRPCNotification>.Continuation] = [:]

    public init(url: URL, timeout: TimeInterval = 6) {
        self.timeout = timeout
        self.connection = NetworkConnection(to: .url(url)) {
            WebSocket {
                TCP()
            }
            .autoReplyPing(true)
        }
    }

    public init(endpoint: CodexWebSocketEndpoint, timeout: TimeInterval = 6) throws {
        guard let url = endpoint.websocketURL() else {
            throw CodexConnectionError.invalidEndpoint(endpoint.host, endpoint.port)
        }
        self.init(url: url, timeout: timeout)
    }

    public func close() async {
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        failAllPendingResponses(with: CodexConnectionError.operationTimedOut)
        finishAllNotificationStreams()
        try? await connection.close()
    }

    public func send<Payload: Encodable>(_ payload: Payload) async throws {
        let data = try encoder.encode(payload)
        if let text = String(data: data, encoding: .utf8) {
            try await withOperationTimeout(timeout) { [self] in
                try await self.connection.send(text)
            }
            return
        }

        try await withOperationTimeout(timeout) { [self] in
            try await self.connection.send(data)
        }
    }

    public func request<Params: Encodable, Result: Decodable>(
        id: Int,
        method: String,
        params: Params,
        resultType: Result.Type
    ) async throws -> Result {
        startReceiveLoopIfNeeded()
        try await send(JSONRPCRequest(id: id, method: method, params: params))
        let payloadData = try await waitForResponsePayload(expectedID: id, timeout: timeout)
        let typedEnvelope = try decoder.decode(JSONRPCEnvelope<Result>.self, from: payloadData)
        if let result = typedEnvelope.result {
            return result
        }
        throw CodexConnectionError.missingResult(id)
    }

    public func waitForResponse<Result: Decodable>(
        expectedID: Int,
        resultType: Result.Type
    ) async throws -> Result {
        let payloadData = try await waitForResponsePayload(expectedID: expectedID, timeout: timeout)
        let typedEnvelope = try decoder.decode(JSONRPCEnvelope<Result>.self, from: payloadData)
        if let result = typedEnvelope.result {
            return result
        }
        throw CodexConnectionError.missingResult(expectedID)
    }

    public func listThreads(
        limit: Int = 50,
        archived: Bool = false,
        sortKey: String = "updated_at"
    ) async throws -> [CodexThreadSummary] {
        let result = try await request(
            id: 2,
            method: "thread/list",
            params: CodexThreadListParams(archived: archived, sortKey: sortKey, limit: limit),
            resultType: CodexThreadListResult.self
        )
        return result.data
    }

    public func resumeThread(threadID: String) async throws {
        _ = try await request(
            id: 3,
            method: "thread/resume",
            params: CodexThreadResumeParams(threadId: threadID),
            resultType: CodexJSONValue.self
        )
    }

    public func readConversation(threadID: String) async throws -> [CodexConversationTurn] {
        let response = try await request(
            id: 4,
            method: "thread/read",
            params: CodexThreadReadParams(threadId: threadID, includeTurns: true),
            resultType: CodexJSONValue.self
        )
        return Self.parseConversationTurns(from: response)
    }

    public func sendUserMessage(
        threadID: String,
        message: String,
        timeout: TimeInterval? = nil,
        requireTurnCompletion: Bool = false,
        onEvent: (@Sendable (CodexItemStreamEvent) async -> Void)? = nil,
        onThreadEvent: (@Sendable (CodexThreadStreamEvent) async -> Void)? = nil
    ) async throws {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }

        let effectiveTimeout = timeout ?? self.timeout
        do {
            try await resumeThread(threadID: threadID)
        } catch {
            // Resume is best-effort. Some servers still accept turn/start directly.
        }
        guard onEvent != nil || requireTurnCompletion else {
            _ = try await startTurn(threadID: threadID, message: trimmed, timeout: effectiveTimeout)
            return
        }

        let stream = makeNotificationStream()
        let turnID = try await startTurn(threadID: threadID, message: trimmed, timeout: effectiveTimeout)
        guard let turnID else {
            return
        }

        do {
            try await awaitTurnCompletion(
                stream: stream,
                threadID: threadID,
                turnID: turnID,
                timeout: effectiveTimeout
            ) { event in
                await onEvent?(event)
            } onThreadEvent: { event in
                await onThreadEvent?(event)
            }
        } catch CodexConnectionError.operationTimedOut {
            if requireTurnCompletion {
                throw CodexConnectionError.operationTimedOut
            }
            return
        }
    }

    public func streamTurn(
        threadID: String,
        message: String,
        timeout: TimeInterval? = nil
    ) -> AsyncThrowingStream<CodexItemStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else {
                        continuation.finish()
                        return
                    }

                    let effectiveTimeout = timeout ?? self.timeout
                    do {
                        try await self.resumeThread(threadID: threadID)
                    } catch {
                        // Resume is best-effort. Some servers still accept turn/start directly.
                    }
                    let stream = self.makeNotificationStream()
                    guard let turnID = try await self.startTurn(
                        threadID: threadID,
                        message: trimmed,
                        timeout: effectiveTimeout
                    ) else {
                        continuation.finish(
                            throwing: CodexConnectionError.missingResult(5)
                        )
                        return
                    }

                    try await self.awaitTurnCompletion(
                        stream: stream,
                        threadID: threadID,
                        turnID: turnID,
                        timeout: effectiveTimeout
                    ) { event in
                        continuation.yield(event)
                    } onThreadEvent: { _ in
                        // streamTurn intentionally exposes only item-level deltas.
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func streamThreadEvents(
        threadID: String? = nil
    ) -> AsyncStream<CodexThreadStreamEvent> {
        let stream = makeNotificationStream()
        return AsyncStream(bufferingPolicy: .bufferingNewest(512)) { continuation in
            let task = Task {
                for await notification in stream {
                    guard let params = notification.params.objectValue else {
                        continue
                    }
                    if let event = Self.parseThreadStreamEvent(
                        method: notification.method,
                        params: params,
                        expectedThreadID: threadID,
                        requestID: notification.id
                    ) {
                        continuation.yield(event)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func receiveFrame(timeout: TimeInterval) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                let (data, _) = try await self.connection.receive()
                return data
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw CodexConnectionError.operationTimedOut
            }

            guard let result = try await group.next() else {
                throw CodexConnectionError.operationTimedOut
            }
            group.cancelAll()
            return result
        }
    }

    private func withOperationTimeout<T: Sendable>(
        _ timeout: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw CodexConnectionError.operationTimedOut
            }

            guard let result = try await group.next() else {
                throw CodexConnectionError.operationTimedOut
            }
            group.cancelAll()
            return result
        }
    }

    private func payloadDatas(from frameData: Data) -> [Data] {
        guard !frameData.isEmpty else {
            return []
        }

        if let object = try? JSONSerialization.jsonObject(with: frameData) {
            if let dict = object as? [String: Any],
               let data = try? JSONSerialization.data(withJSONObject: dict) {
                return [data]
            }

            if let array = object as? [[String: Any]] {
                return array.compactMap { dict in
                    try? JSONSerialization.data(withJSONObject: dict)
                }
            }
        }

        guard let text = String(data: frameData, encoding: .utf8) else {
            return []
        }

        return text.split(separator: "\n").compactMap { line in
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let lineData = trimmed.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                return nil
            }
            return try? JSONSerialization.data(withJSONObject: dict)
        }
    }

    private func receivePayloadObjects(timeout: TimeInterval) async throws -> [[String: Any]] {
        let frameData = try await receiveFrame(timeout: timeout)
        return payloadDatas(from: frameData).compactMap { data in
            try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
    }

    private func startReceiveLoopIfNeeded() {
        guard receiveLoopTask == nil else {
            return
        }

        receiveLoopTask = Task { [self] in
            while !Task.isCancelled {
                do {
                    let (frameData, _) = try await self.connection.receive()
                    for payloadData in self.payloadDatas(from: frameData) {
                        self.handleIncomingPayload(payloadData)
                    }
                } catch {
                    self.failAllPendingResponses(with: error)
                    self.finishAllNotificationStreams()
                    return
                }
            }
        }
    }

    private func handleIncomingPayload(_ payloadData: Data) {
        if let envelope = try? decoder.decode(JSONRPCEnvelope<CodexJSONValue>.self, from: payloadData),
           let id = envelope.id?.intValue,
           let continuation = pendingResponses.removeValue(forKey: id) {
            if let error = envelope.error {
                continuation.resume(throwing: CodexConnectionError.rpcError(error))
                return
            }
            if envelope.result != nil {
                continuation.resume(returning: payloadData)
                return
            }
            continuation.resume(throwing: CodexConnectionError.missingResult(id))
            return
        }

        if let notification = try? decoder.decode(CodexRPCNotification.self, from: payloadData) {
            for continuation in notificationContinuations.values {
                continuation.yield(notification)
            }
        }
    }

    private func waitForResponsePayload(expectedID: Int, timeout: TimeInterval) async throws -> Data {
        startReceiveLoopIfNeeded()
        return try await withCheckedThrowingContinuation { continuation in
            pendingResponses[expectedID] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                await self?.timeoutPendingResponse(expectedID: expectedID)
            }
        }
    }

    private func timeoutPendingResponse(expectedID: Int) {
        guard let continuation = pendingResponses.removeValue(forKey: expectedID) else {
            return
        }
        continuation.resume(throwing: CodexConnectionError.responseTimeout(expectedID))
    }

    private func failAllPendingResponses(with error: Error) {
        let pending = pendingResponses
        pendingResponses.removeAll()
        for continuation in pending.values {
            continuation.resume(throwing: error)
        }
    }

    private func makeNotificationStream() -> AsyncStream<CodexRPCNotification> {
        startReceiveLoopIfNeeded()
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(256)) { continuation in
            Task { [weak self] in
                await self?.addNotificationContinuation(id: id, continuation: continuation)
            }
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeNotificationContinuation(id: id)
                }
            }
        }
    }

    private func addNotificationContinuation(
        id: UUID,
        continuation: AsyncStream<CodexRPCNotification>.Continuation
    ) {
        notificationContinuations[id] = continuation
    }

    private func removeNotificationContinuation(id: UUID) {
        notificationContinuations[id] = nil
    }

    private func finishAllNotificationStreams() {
        let continuations = notificationContinuations
        notificationContinuations.removeAll()
        for continuation in continuations.values {
            continuation.finish()
        }
    }

    private func startTurn(threadID: String, message: String, timeout: TimeInterval) async throws -> String? {
        let requestID = 5
        try await send(
            JSONRPCRequest(
                id: requestID,
                method: "turn/start",
                params: CodexTurnStartParams(
                    threadId: threadID,
                    input: [.init(text: message)]
                )
            )
        )
        let payloadData = try await waitForResponsePayload(expectedID: requestID, timeout: timeout)
        let typedEnvelope = try decoder.decode(JSONRPCEnvelope<CodexJSONValue>.self, from: payloadData)
        return typedEnvelope.result?.objectValue?["turn"]?.objectValue?["id"]?.stringValue
    }

    private func awaitTurnCompletion(
        stream: AsyncStream<CodexRPCNotification>,
        threadID: String,
        turnID: String,
        timeout: TimeInterval,
        onEvent: @escaping @Sendable (CodexItemStreamEvent) async -> Void,
        onThreadEvent: @escaping @Sendable (CodexThreadStreamEvent) async -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var sawAnyMatchedTurnEvent = false
                for await notification in stream {
                    guard let params = notification.params.objectValue else {
                        continue
                    }
                    let normalizedParams = params.mapValues { $0.foundationValue }
                    if let event = Self.parseThreadStreamEvent(
                        method: notification.method,
                        params: normalizedParams,
                        expectedThreadID: threadID,
                        requestID: notification.id
                    ) {
                        await onThreadEvent(event)
                        if case .turnError(let payload) = event,
                           payload.threadID == threadID,
                           payload.turnID == turnID || payload.turnID == nil {
                            throw CodexConnectionError.turnFailed(payload.message)
                        }
                    }

                    if notification.method == "turn/completed" {
                        let completedThreadID = Self.extractThreadID(from: normalizedParams)
                        let completedTurnID = Self.extractTurnID(from: normalizedParams)
                        if completedThreadID == threadID, completedTurnID == turnID {
                            return
                        }
                        if completedThreadID == threadID, completedTurnID == nil, sawAnyMatchedTurnEvent {
                            return
                        }
                        continue
                    }

                    if let event = Self.parseItemStreamEvent(
                        method: notification.method,
                        params: params,
                        expectedThreadID: threadID,
                        expectedTurnID: turnID
                    ) {
                        sawAnyMatchedTurnEvent = true
                        await onEvent(event)
                    }
                }
            }

            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw CodexConnectionError.operationTimedOut
            }

            _ = try await group.next()
            group.cancelAll()
        }
    }

    private static func parseItemStreamEvent(
        method: String,
        params: [String: Any],
        expectedThreadID: String,
        expectedTurnID: String? = nil
    ) -> CodexItemStreamEvent? {
        let threadID = extractThreadID(from: params)
        if let threadID, threadID != expectedThreadID {
            return nil
        }
        if let expectedTurnID {
            let turnID = extractTurnID(from: params)
            if let turnID, turnID != expectedTurnID {
                return nil
            }
        }

        switch method {
        case "item/started":
            guard let itemID = extractItemID(from: params) else {
                return nil
            }
            return .itemStarted(.init(itemID: itemID, threadID: threadID))
        case "item/completed":
            guard let itemID = extractItemID(from: params) else {
                return nil
            }
            return .itemCompleted(.init(itemID: itemID, threadID: threadID))
        case "item/agentMessage/delta":
            guard let itemID = extractItemID(from: params),
                  let delta = extractDelta(from: params),
                  !delta.isEmpty else {
                return nil
            }
            return .agentMessageDelta(.init(itemID: itemID, threadID: threadID, delta: delta))
        default:
            return nil
        }
    }

    private static func parseThreadStreamEvent(
        method: String,
        params: [String: CodexJSONValue],
        expectedThreadID: String?,
        requestID: String?
    ) -> CodexThreadStreamEvent? {
        let normalizedParams = params.mapValues { $0.foundationValue }
        return parseThreadStreamEvent(
            method: method,
            params: normalizedParams,
            expectedThreadID: expectedThreadID,
            requestID: requestID
        )
    }

    private static func parseThreadStreamEvent(
        method: String,
        params: [String: Any],
        expectedThreadID: String?,
        requestID: String?
    ) -> CodexThreadStreamEvent? {
        func threadMatches(_ threadID: String?) -> Bool {
            guard let expectedThreadID else { return true }
            guard let threadID else { return false }
            return threadID == expectedThreadID
        }

        switch method {
        case "thread/started":
            let thread = params["thread"] as? [String: Any]
            let threadID = (thread?["id"] as? String) ?? extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            let title = (thread?["title"] as? String) ?? (thread?["name"] as? String)
            return .threadStarted(.init(threadID: threadID, title: title))

        case "thread/name/updated":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            let threadName = (params["threadName"] as? String) ?? (params["thread_name"] as? String)
            return .threadNameUpdated(.init(threadID: threadID, threadName: threadName))

        case "thread/status/changed":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            let statusObject = params["status"] as? [String: Any]
            let statusType =
                (statusObject?["type"] as? String) ??
                (statusObject?["statusType"] as? String) ??
                (statusObject?["status_type"] as? String) ??
                (params["status"] as? String)
            return .threadStatusChanged(.init(threadID: threadID, statusType: statusType))

        case "thread/archived":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            return .threadArchived(threadID: threadID)

        case "thread/unarchived":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            return .threadUnarchived(threadID: threadID)

        case "turn/started":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            return .turnStarted(.init(threadID: threadID, turnID: extractTurnID(from: params)))

        case "turn/completed":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            return .turnCompleted(.init(threadID: threadID, turnID: extractTurnID(from: params)))

        case "turn/plan/updated":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            let explanation =
                (params["explanation"] as? String) ??
                ((params["explanation"] as? [String: Any])?["text"] as? String)
            return .turnPlanUpdated(
                .init(threadID: threadID, turnID: extractTurnID(from: params), explanation: explanation)
            )

        case "turn/diff/updated":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            let diff = (params["diff"] as? String) ?? ""
            guard !diff.isEmpty else { return nil }
            return .turnDiffUpdated(.init(threadID: threadID, diff: diff))

        case "error":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            let errorObject = params["error"] as? [String: Any]
            let message = (errorObject?["message"] as? String) ?? ""
            guard !message.isEmpty else { return nil }
            let willRetry = (params["willRetry"] as? Bool) ?? (params["will_retry"] as? Bool) ?? false
            return .turnError(
                .init(
                    threadID: threadID,
                    turnID: extractTurnID(from: params),
                    message: message,
                    willRetry: willRetry
                )
            )

        case "item/started":
            guard let itemID = extractItemID(from: params) else { return nil }
            let threadID = extractThreadID(from: params)
            guard threadMatches(threadID) else { return nil }
            return .itemStarted(.init(itemID: itemID, threadID: threadID))

        case "item/completed":
            guard let itemID = extractItemID(from: params) else { return nil }
            let threadID = extractThreadID(from: params)
            guard threadMatches(threadID) else { return nil }
            return .itemCompleted(.init(itemID: itemID, threadID: threadID))

        case "item/agentMessage/delta":
            guard let itemID = extractItemID(from: params),
                  let delta = extractDelta(from: params),
                  !delta.isEmpty else {
                return nil
            }
            let threadID = extractThreadID(from: params)
            guard threadMatches(threadID) else { return nil }
            return .agentMessageDelta(.init(itemID: itemID, threadID: threadID, delta: delta))

        case "item/reasoning/summaryTextDelta":
            guard let event = extractTextDeltaEvent(from: params, expectedThreadID: expectedThreadID) else {
                return nil
            }
            return .reasoningSummaryTextDelta(event)

        case "item/reasoning/summaryPartAdded":
            let threadID = extractThreadID(from: params)
            if !threadMatches(threadID) {
                return nil
            }
            guard let itemID = extractItemID(from: params) else {
                return nil
            }
            return .reasoningSummaryBoundary(.init(itemID: itemID, threadID: threadID))

        case "item/reasoning/textDelta":
            guard let event = extractTextDeltaEvent(from: params, expectedThreadID: expectedThreadID) else {
                return nil
            }
            return .reasoningTextDelta(event)

        case "item/plan/delta":
            guard let event = extractTextDeltaEvent(from: params, expectedThreadID: expectedThreadID) else {
                return nil
            }
            return .planDelta(event)

        case "item/commandExecution/outputDelta":
            guard let event = extractTextDeltaEvent(from: params, expectedThreadID: expectedThreadID) else {
                return nil
            }
            return .commandOutputDelta(event)

        case "item/fileChange/outputDelta":
            guard let event = extractTextDeltaEvent(from: params, expectedThreadID: expectedThreadID) else {
                return nil
            }
            return .fileChangeOutputDelta(event)

        case "item/commandExecution/terminalInteraction":
            let threadID = extractThreadID(from: params)
            guard threadMatches(threadID), let itemID = extractItemID(from: params) else {
                return nil
            }
            let stdin = (params["stdin"] as? String) ?? ""
            return .terminalInteraction(.init(itemID: itemID, threadID: threadID, stdin: stdin))

        case "item/tool/requestUserInput":
            let threadID = extractThreadID(from: params)
            guard threadMatches(threadID) else {
                return nil
            }
            let turnID = extractTurnID(from: params)
            let itemID = extractItemID(from: params)
            return .requestUserInput(
                .init(requestID: requestID, threadID: threadID, turnID: turnID, itemID: itemID)
            )

        case "thread/tokenUsage/updated":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            let tokenUsageObject =
                (params["tokenUsage"] as? [String: Any]) ??
                (params["token_usage"] as? [String: Any]) ??
                [:]
            return .threadTokenUsageUpdated(
                .init(
                    threadID: threadID,
                    inputTokens: extractInt(from: tokenUsageObject["inputTokens"] ?? tokenUsageObject["input_tokens"]),
                    outputTokens: extractInt(from: tokenUsageObject["outputTokens"] ?? tokenUsageObject["output_tokens"]),
                    reasoningTokens: extractInt(from: tokenUsageObject["reasoningTokens"] ?? tokenUsageObject["reasoning_tokens"]),
                    totalTokens: extractInt(from: tokenUsageObject["totalTokens"] ?? tokenUsageObject["total_tokens"])
                )
            )

        case "codex/backgroundThread":
            let threadID = extractThreadID(from: params)
            guard let threadID, threadMatches(threadID) else {
                return nil
            }
            let action = (params["action"] as? String) ?? "hide"
            return .backgroundThread(.init(threadID: threadID, action: action))

        case "account/rateLimits/updated":
            if expectedThreadID != nil {
                return nil
            }
            let rateLimitsObject =
                (params["rateLimits"] as? [String: Any]) ??
                (params["rate_limits"] as? [String: Any]) ??
                [:]
            return .accountRateLimitsUpdated(
                .init(rawJSON: serializeJSONObject(rateLimitsObject) ?? "{}")
            )

        case "account/updated":
            if expectedThreadID != nil {
                return nil
            }
            let authMode = (params["authMode"] as? String) ?? (params["auth_mode"] as? String)
            return .accountUpdated(.init(authMode: authMode))

        case "account/login/completed":
            if expectedThreadID != nil {
                return nil
            }
            let loginID = (params["loginId"] as? String) ?? (params["login_id"] as? String)
            let success = (params["success"] as? Bool) ?? false
            let error = params["error"] as? String
            return .accountLoginCompleted(.init(loginID: loginID, success: success, error: error))

        default:
            return nil
        }
    }

    private static func extractTextDeltaEvent(
        from params: [String: Any],
        expectedThreadID: String?
    ) -> CodexTextDeltaEvent? {
        let threadID = extractThreadID(from: params)
        if let expectedThreadID, threadID != expectedThreadID {
            return nil
        }
        guard let itemID = extractItemID(from: params),
              let delta = extractDelta(from: params),
              !delta.isEmpty else {
            return nil
        }
        return .init(itemID: itemID, threadID: threadID, delta: delta)
    }

    private static func extractInt(from value: Any?) -> Int? {
        switch value {
        case let intValue as Int:
            return intValue
        case let numberValue as NSNumber:
            return numberValue.intValue
        case let stringValue as String:
            return Int(stringValue)
        default:
            return nil
        }
    }

    private static func serializeJSONObject(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    private static func parseItemStreamEvent(
        method: String,
        params: [String: CodexJSONValue],
        expectedThreadID: String,
        expectedTurnID: String
    ) -> CodexItemStreamEvent? {
        let normalizedParams = params.mapValues { value -> Any in
            switch value {
            case .string(let string):
                return string
            case .number(let number):
                return number
            case .bool(let bool):
                return bool
            case .null:
                return NSNull()
            case .array(let array):
                return array.map { $0.foundationValue }
            case .object(let object):
                return object.mapValues { $0.foundationValue }
            }
        }
        return parseItemStreamEvent(
            method: method,
            params: normalizedParams,
            expectedThreadID: expectedThreadID,
            expectedTurnID: expectedTurnID
        )
    }

    private static func extractTurnID(from params: [String: Any]) -> String? {
        if let direct = (params["turnId"] as? String) ?? (params["turnID"] as? String) ?? (params["turn_id"] as? String),
           !direct.isEmpty {
            return direct
        }
        if let turn = params["turn"] as? [String: Any],
           let nested = turn["id"] as? String,
           !nested.isEmpty {
            return nested
        }
        return nil
    }

    private static func extractItemID(from params: [String: Any]) -> String? {
        if let direct = (params["itemId"] as? String) ?? (params["itemID"] as? String) ?? (params["item_id"] as? String),
           !direct.isEmpty {
            return direct
        }
        if let item = params["item"] as? [String: Any],
           let nested = item["id"] as? String,
           !nested.isEmpty {
            return nested
        }
        return nil
    }

    private static func extractThreadID(from params: [String: Any]) -> String? {
        let keys = ["threadId", "threadID", "thread_id", "sessionId", "sessionID", "conversationId", "conversationID"]
        for key in keys {
            if let value = params[key] as? String, !value.isEmpty {
                return value
            }
        }
        if let item = params["item"] as? [String: Any],
           let value = (item["threadId"] as? String) ?? (item["thread_id"] as? String),
           !value.isEmpty {
            return value
        }
        if let turn = params["turn"] as? [String: Any],
           let value = (turn["threadId"] as? String) ?? (turn["thread_id"] as? String),
           !value.isEmpty {
            return value
        }
        if let thread = params["thread"] as? [String: Any],
           let value = thread["id"] as? String,
           !value.isEmpty {
            return value
        }
        return nil
    }

    private static func extractDelta(from params: [String: Any]) -> String? {
        if let delta = params["delta"] as? String {
            return delta
        }
        if let text = params["text"] as? String {
            return text
        }
        if let deltaObject = params["delta"] as? [String: Any],
           let text = deltaObject["text"] as? String {
            return text
        }
        return nil
    }

    private static func parseConversationTurns(from response: CodexJSONValue) -> [CodexConversationTurn] {
        guard let root = response.objectValue,
              let thread = root["thread"]?.objectValue,
              let turns = thread["turns"]?.arrayValue else {
            return []
        }

        var result: [CodexConversationTurn] = []
        for turn in turns {
            guard let turnObject = turn.objectValue else {
                continue
            }

            let turnID = turnObject["id"]?.stringValue ?? UUID().uuidString
            let timestamp = turnObject["createdAt"]?.stringValue ?? turnObject["created_at"]?.stringValue
            guard let items = turnObject["items"]?.arrayValue else {
                continue
            }

            for item in items {
                guard let itemObject = item.objectValue else {
                    continue
                }
                guard let text = extractText(from: item), !text.isEmpty else {
                    continue
                }
                guard let role = extractRole(from: itemObject) else {
                    continue
                }
                let itemID = itemObject["id"]?.stringValue ?? turnID
                result.append(
                    CodexConversationTurn(
                        id: itemID,
                        role: role,
                        text: text,
                        timestamp: timestamp
                    )
                )
            }
        }
        return result
    }

    private static func extractRole(from item: [String: CodexJSONValue]) -> String? {
        if let explicit = item["role"]?.stringValue, !explicit.isEmpty {
            return explicit
        }

        let type = item["type"]?.stringValue?.lowercased() ?? ""
        if type.contains("user") {
            return "user"
        }
        if type.contains("assistant") || type.contains("agent") {
            return "assistant"
        }
        return nil
    }

    private static func extractText(from value: CodexJSONValue) -> String? {
        if let string = value.stringValue {
            return string
        }

        if let object = value.objectValue {
            for key in ["text", "delta", "message"] {
                if let string = object[key]?.stringValue, !string.isEmpty {
                    return string
                }
            }
            if let content = object["content"], let text = extractText(from: content), !text.isEmpty {
                return text
            }
            if let delta = object["delta"], let text = extractText(from: delta), !text.isEmpty {
                return text
            }
            if let item = object["item"], let text = extractText(from: item), !text.isEmpty {
                return text
            }
        }

        if let array = value.arrayValue {
            let parts = array.compactMap { extractText(from: $0)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !parts.isEmpty {
                return parts.joined(separator: "")
            }
        }
        return nil
    }
}

public func performHandshake(
    clientName: String,
    clientVersion: String,
    using client: CodexWebSocketRPCClient
) async throws {
    let initialize = InitializeRequest(
        id: 1,
        params: .init(
            clientInfo: .init(name: clientName, version: clientVersion),
            capabilities: .init(experimentalAPI: true)
        )
    )

    try await client.send(initialize)
    _ = try await client.waitForResponse(expectedID: 1, resultType: InitializeResult.self)
    try await client.send(InitializedNotification())
}

public struct CodexThreadListParams: Encodable, Sendable {
    public let archived: Bool
    public let sortKey: String
    public let limit: Int

    public init(archived: Bool, sortKey: String, limit: Int) {
        self.archived = archived
        self.sortKey = sortKey
        self.limit = limit
    }
}

public struct CodexThreadSummary: Decodable, Sendable {
    public let id: String
    public let title: String?
    public let preview: String?
    public let cwd: String?
    public let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case preview
        case cwd
        case updatedAt = "updated_at"
    }
}

public struct CodexThreadListResult: Decodable, Sendable {
    public let data: [CodexThreadSummary]
}

public struct CodexThreadResumeParams: Encodable, Sendable {
    public let threadId: String

    public init(threadId: String) {
        self.threadId = threadId
    }
}

public struct CodexThreadReadParams: Encodable, Sendable {
    public let threadId: String
    public let includeTurns: Bool

    public init(threadId: String, includeTurns: Bool) {
        self.threadId = threadId
        self.includeTurns = includeTurns
    }
}

public struct CodexTurnStartParams: Encodable, Sendable {
    public let threadId: String
    public let input: [CodexTextUserInput]

    public init(threadId: String, input: [CodexTextUserInput]) {
        self.threadId = threadId
        self.input = input
    }
}

public struct CodexRPCNotification: Decodable, Sendable {
    public let id: String?
    public let method: String
    public let params: CodexJSONValue

    enum CodingKeys: String, CodingKey {
        case id
        case method
        case params
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        method = try container.decode(String.self, forKey: .method)
        params = try container.decodeIfPresent(CodexJSONValue.self, forKey: .params) ?? .null
        if let intID = try container.decodeIfPresent(Int.self, forKey: .id) {
            id = String(intID)
        } else if let stringID = try container.decodeIfPresent(String.self, forKey: .id) {
            id = stringID
        } else {
            id = nil
        }
    }

}

public struct CodexTextUserInput: Encodable, Sendable {
    public let type: String = "text"
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

public struct EmptyParams: Encodable, Sendable {
    public init() {}
}

public indirect enum CodexJSONValue: Decodable, Sendable {
    case object([String: CodexJSONValue])
    case array([CodexJSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: DynamicCodingKey.self) {
            var dict: [String: CodexJSONValue] = [:]
            for key in container.allKeys {
                dict[key.stringValue] = try container.decode(CodexJSONValue.self, forKey: key)
            }
            self = .object(dict)
            return
        }

        if var container = try? decoder.unkeyedContainer() {
            var array: [CodexJSONValue] = []
            while !container.isAtEnd {
                array.append(try container.decode(CodexJSONValue.self))
            }
            self = .array(array)
            return
        }

        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let intValue = try? container.decode(Int.self) {
            self = .number(Double(intValue))
        } else if let doubleValue = try? container.decode(Double.self) {
            self = .number(doubleValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else {
            throw DecodingError.typeMismatch(
                CodexJSONValue.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value")
            )
        }
    }
}

private extension CodexJSONValue {
    var objectValue: [String: CodexJSONValue]? {
        guard case .object(let object) = self else {
            return nil
        }
        return object
    }

    var arrayValue: [CodexJSONValue]? {
        guard case .array(let array) = self else {
            return nil
        }
        return array
    }

    var stringValue: String? {
        guard case .string(let string) = self else {
            return nil
        }
        return string
    }

    var foundationValue: Any {
        switch self {
        case .object(let object):
            return object.mapValues { $0.foundationValue }
        case .array(let array):
            return array.map { $0.foundationValue }
        case .string(let string):
            return string
        case .number(let number):
            return number
        case .bool(let bool):
            return bool
        case .null:
            return NSNull()
        }
    }
}

private struct JSONRPCRequest<Params: Encodable>: Encodable {
    let jsonrpc: String = "2.0"
    let id: Int
    let method: String
    let params: Params
}

private struct InitializeRequest: Encodable {
    let jsonrpc: String = "2.0"
    let id: Int
    let method: String = "initialize"
    let params: InitializeParams
}

private struct InitializeParams: Encodable {
    let clientInfo: CodexClientInfo
    let capabilities: CodexClientCapabilities?
}

private struct CodexClientCapabilities: Encodable {
    let experimentalAPI: Bool

    enum CodingKeys: String, CodingKey {
        case experimentalAPI = "experimentalApi"
    }
}

private struct InitializeResult: Decodable {}

private struct InitializedNotification: Encodable {
    let jsonrpc: String = "2.0"
    let method: String = "initialized"
}

private struct JSONRPCEnvelope<Result: Decodable>: Decodable {
    let jsonrpc: String?
    let id: RPCID?
    let result: Result?
    let error: CodexRPCError?
}

private enum RPCID: Decodable {
    case int(Int)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intValue = try? container.decode(Int.self) {
            self = .int(intValue)
            return
        }
        if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
            return
        }
        throw DecodingError.typeMismatch(
            RPCID.self,
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unsupported RPC id type")
        )
    }

    func matches(expectedID: Int) -> Bool {
        switch self {
        case .int(let id):
            return id == expectedID
        case .string(let id):
            return Int(id) == expectedID
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let id):
            return id
        case .string(let id):
            return Int(id)
        }
    }
}

private struct DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}
