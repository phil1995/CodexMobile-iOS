import Foundation
import Network

// MARK: - Item Stream Models

enum ItemStreamEvent: Sendable, Equatable {
    case itemStarted(ItemLifecycleEvent)
    case itemCompleted(ItemLifecycleEvent)
    case agentMessageDelta(AgentMessageDeltaEvent)
}

struct ItemLifecycleEvent: Sendable, Equatable {
    let itemID: String
    let threadID: String?
}

struct AgentMessageDeltaEvent: Sendable, Equatable {
    let itemID: String
    let threadID: String?
    let delta: String
}

enum ItemEventStreamServiceError: Error, LocalizedError {
    case noActiveConnection
    case invalidPayload
    case invalidEndpoint(String, Int)
    case rpcError(String)

    var errorDescription: String? {
        switch self {
        case .noActiveConnection:
            return "No active WebSocket connection"
        case .invalidPayload:
            return "Invalid WebSocket payload"
        case .invalidEndpoint(let urlString, let port):
            return "Invalid WebSocket endpoint \(urlString):\(port)"
        case .rpcError(let message):
            return message
        }
    }
}

// MARK: - Item Stream Service

actor ItemEventStreamService {
    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    init(session: URLSession = .shared) {
        self.session = session
    }

    func openStream(
        urlString: String,
        port: Int,
        path: String = "/",
        clientName: String = "CodexMobile",
        clientVersion: String = "0.1.0"
    ) -> AsyncThrowingStream<ItemStreamEvent, Error> {
        stopCurrentConnection(closeCode: .normalClosure)
        
        guard let url = makeWebSocketURL(
            urlString: urlString,
            port: port,
            path: path
        ) else {
            return AsyncThrowingStream { continuation in
                continuation.finish(
                    throwing: ItemEventStreamServiceError.invalidEndpoint(urlString, port)
                )
            }
        }
        
        let connection = NetworkConnection(to: .url(url)) {
            WebSocket {
                TCP()
            }
            .autoReplyPing(true)
        }

        return AsyncThrowingStream { continuation in
            let receiveTask = Task {
                do {
                    try await performHandshake(clientName: clientName, clientVersion: clientVersion, using: connection)
                    while !Task.isCancelled {
                        let (data, _) = try await connection.receive()
                        print("[ps] received data: \(data)")
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                    try await connection.close()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                receiveTask.cancel()
            }
        }
    }

    func stop() {
        stopCurrentConnection(closeCode: .goingAway)
    }

    private func setReceiveTask(_ task: Task<Void, Never>) {
        receiveTask = task
    }

    private func makeWebSocketURL(
        urlString: String,
        port: Int,
        path: String
    ) -> URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let normalizedPath: String = {
            let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPath.isEmpty else {
                return "/"
            }
            return trimmedPath.hasPrefix("/") ? trimmedPath : "/\(trimmedPath)"
        }()

        if var components = URLComponents(string: trimmed), components.host != nil {
            components.scheme = components.scheme ?? "ws"
            components.port = port
            if components.path.isEmpty {
                components.path = normalizedPath
            }
            return components.url
        }

        var host = trimmed
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        host = host.replacingOccurrences(of: "%", with: "%25")
        if host.contains(":") {
            host = "[\(host)]"
        }
        return URL(string: "ws://\(host):\(port)\(normalizedPath)")
    }

    private func stopCurrentConnection(closeCode: URLSessionWebSocketTask.CloseCode) {
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: closeCode, reason: nil)
        webSocketTask = nil
    }
    
    private func performHandshake(
        clientName: String,
        clientVersion: String,
        using connection: NetworkConnection<WebSocket>
    ) async throws {
        let initialData: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "clientInfo": [
                    "name": clientName,
                    "version": clientVersion
                ],
                "capabilities": [
                    "experimentalApi": true
                ]
            ]
        ]
        
        let payload = try JSONSerialization.data(withJSONObject: initialData)
        try await connection.send(payload)
        let (receivedData,_) = try await connection.receive()

        let response = try JSONDecoder().decode(InitializeResponse.self, from: receivedData)
        
        if let error = response.error {
            throw ItemStreamEventParserError.handshakeFailed(error)
        }
       
        let data = try JSONEncoder().encode(InitializedNotification())
        try await connection.send(data)
    }
    

    private func performHandshake(
        clientName: String,
        clientVersion: String,
        continuation: AsyncThrowingStream<ItemStreamEvent, Error>.Continuation
    ) async throws {
        try await send(json: [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "clientInfo": [
                    "name": clientName,
                    "version": clientVersion
                ],
                "capabilities": [
                    "experimentalApi": true
                ]
            ]
        ])

        _ = try await waitForResponse(
            expectedID: 1,
            forwardingEventsTo: continuation
        )

        try await send(json: [
            "jsonrpc": "2.0",
            "method": "initialized"
        ])
    }

    private func streamIncomingEvents(
        continuation: AsyncThrowingStream<ItemStreamEvent, Error>.Continuation
    ) async throws {
        while !Task.isCancelled {
            let payloadObjects = try await receivePayloadObjects()
            for payload in payloadObjects {
                if let event = ItemStreamEventParser.parse(payload: payload) {
                    continuation.yield(event)
                }
            }
        }
    }

    @discardableResult
    private func waitForResponse(
        expectedID: Int,
        forwardingEventsTo continuation: AsyncThrowingStream<ItemStreamEvent, Error>.Continuation
    ) async throws -> [String: Any] {
        while !Task.isCancelled {
            let payloads = try await receivePayloadObjects()
            for payload in payloads {
                if matchesExpectedID(payload["id"], expectedID: expectedID) {
                    try throwIfRPCError(payload)
                    return payload
                }

                if let event = ItemStreamEventParser.parse(payload: payload) {
                    continuation.yield(event)
                }
            }
        }

        throw CancellationError()
    }

    private func send(json: [String: Any]) async throws {
        guard let webSocketTask else {
            throw ItemEventStreamServiceError.noActiveConnection
        }

        let payload = try JSONSerialization.data(withJSONObject: json)
        guard let text = String(data: payload, encoding: .utf8) else {
            throw ItemEventStreamServiceError.invalidPayload
        }

        try await webSocketTask.send(.string(text))
    }

    private func receivePayloadObjects() async throws -> [[String: Any]] {
        guard let webSocketTask else {
            throw ItemEventStreamServiceError.noActiveConnection
        }

        let message = try await webSocketTask.receive()
        let text: String

        switch message {
        case .string(let value):
            text = value
        case .data(let data):
            text = String(data: data, encoding: .utf8) ?? ""
        @unknown default:
            text = ""
        }

        return ItemEventStreamParser.extractPayloadObjects(from: text)
    }

    private func throwIfRPCError(_ payload: [String: Any]) throws {
        guard let errorObject = payload["error"] as? [String: Any],
              let message = errorObject["message"] as? String,
              !message.isEmpty else {
            return
        }
        throw ItemEventStreamServiceError.rpcError(message)
    }

    private func matchesExpectedID(_ value: Any?, expectedID: Int) -> Bool {
        if let id = value as? Int {
            return id == expectedID
        }
        if let id = value as? NSNumber {
            return id.intValue == expectedID
        }
        if let id = value as? String, let parsedID = Int(id) {
            return parsedID == expectedID
        }
        return false
    }
}

// MARK: - Event Parsing

enum ItemEventStreamParser {
    nonisolated static func extractPayloadObjects(from text: String) -> [[String: Any]] {
        guard !text.isEmpty else {
            return []
        }

        if let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            if let dict = object as? [String: Any] {
                return [dict]
            }
            if let array = object as? [[String: Any]] {
                return array
            }
        }

        var result: [[String: Any]] = []
        for line in text.split(separator: "\n") {
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            result.append(dict)
        }
        return result
    }
}

enum ItemStreamEventParser {
    nonisolated static func parse(payload: [String: Any]) -> ItemStreamEvent? {
        guard let method = payload["method"] as? String,
              let params = payload["params"] as? [String: Any] else {
            return nil
        }

        switch method {
        case "item/started":
            guard let itemID = extractItemID(from: params) else {
                return nil
            }
            return .itemStarted(
                ItemLifecycleEvent(
                    itemID: itemID,
                    threadID: extractThreadID(from: params)
                )
            )

        case "item/completed":
            guard let itemID = extractItemID(from: params) else {
                return nil
            }
            return .itemCompleted(
                ItemLifecycleEvent(
                    itemID: itemID,
                    threadID: extractThreadID(from: params)
                )
            )

        case "item/agentMessage/delta":
            guard let itemID = extractItemID(from: params),
                  let delta = extractDelta(from: params),
                  !delta.isEmpty else {
                return nil
            }
            return .agentMessageDelta(
                AgentMessageDeltaEvent(
                    itemID: itemID,
                    threadID: extractThreadID(from: params),
                    delta: delta
                )
            )

        default:
            return nil
        }
    }

    private nonisolated static func extractItemID(from params: [String: Any]) -> String? {
        let directItemID =
            (params["itemId"] as? String) ??
            (params["itemID"] as? String)

        if let directItemID, !directItemID.isEmpty {
            return directItemID
        }

        if let item = params["item"] as? [String: Any],
           let nestedID = item["id"] as? String,
           !nestedID.isEmpty {
            return nestedID
        }

        return nil
    }

    private nonisolated static func extractThreadID(from params: [String: Any]) -> String? {
        let keys = [
            "threadId",
            "threadID",
            "sessionId",
            "sessionID",
            "conversationId",
            "conversationID"
        ]

        for key in keys {
            if let value = params[key] as? String,
               !value.isEmpty {
                return value
            }
        }

        if let item = params["item"] as? [String: Any],
           let value = item["threadId"] as? String,
           !value.isEmpty {
            return value
        }

        return nil
    }

    private nonisolated static func extractDelta(from params: [String: Any]) -> String? {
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
}


// MARK: Models

nonisolated struct InitializeResponse: Decodable, Sendable {
    let jsonrpc: String
    let id: Int
    let result: InitializeResult?
    let error: RPCError?
}

struct InitializeResult: Decodable, Sendable {
    // Keep this empty/minimal for now; add fields only when needed.
}

struct RPCError: Decodable, Sendable {
    let code: Int
    let message: String
}

nonisolated struct InitializedNotification: Encodable {
    let jsonrpc: String = "2.0"
    let method: String = "initialized"
}


enum ItemStreamEventParserError: Error {
    case handshakeFailed(RPCError)
}
