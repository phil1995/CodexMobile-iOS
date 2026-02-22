import Foundation
import Network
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
    case allHostsFailed([ThreadListCheckAttempt])

    var errorDescription: String? {
        switch self {
        case .noHosts:
            return "No hosts provided"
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

        let hostList = normalizedHosts.joined(separator: ",")
        logger.info(
            "Thread/list check start port=\(port) hosts=\(hostList, privacy: .public) timeout=\(timeout, privacy: .public)"
        )

        var attempts: [ThreadListCheckAttempt] = []
        for host in normalizedHosts {
            do {
                logger.info("Trying host=\(host, privacy: .public) port=\(port)")
                let baseResult = try await runOnSingleHost(
                    host: host,
                    port: port,
                    clientName: clientName,
                    resumeFirstThread: resumeFirstThread,
                    timeout: timeout
                )
                attempts.append(ThreadListCheckAttempt(host: host, port: port, status: "ok"))
                let resumedLabel = baseResult.resumedThreadID ?? "none"
                logger.info(
                    "Host succeeded host=\(host, privacy: .public) threads=\(baseResult.threads.count) resumed=\(resumedLabel, privacy: .public)"
                )
                return ThreadListCheckResult(
                    connectedHost: baseResult.connectedHost,
                    port: baseResult.port,
                    threads: baseResult.threads,
                    resumedThreadID: baseResult.resumedThreadID,
                    attempts: attempts
                )
            } catch {
                logger.error(
                    "Host failed host=\(host, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
                )
                attempts.append(ThreadListCheckAttempt(host: host, port: port, status: "failed: \(error.localizedDescription)"))
            }
        }

        logger.error("All hosts failed for port=\(port)")
        throw ThreadListCheckError.allHostsFailed(attempts)
    }

    private static func runOnSingleHost(
        host: String,
        port: Int,
        clientName: String,
        resumeFirstThread: Bool,
        timeout: TimeInterval
    ) async throws -> ThreadListCheckResult {
        let endpointHost = wsURLHostLiteral(from: host)
        let wsURLString = "ws://\(endpointHost):\(port)/"
        guard let wsURL = URL(string: wsURLString) else {
            throw NSError(
                domain: "CodexThreadListChecker",
                code: 10,
                userInfo: [NSLocalizedDescriptionKey: "Invalid WS URL for \(host):\(port)"]
            )
        }
        let endpoint = NWEndpoint.url(wsURL)
        logger.info("Opening WebSocket \(wsURLString, privacy: .public)")

        let resultBox = ResultBox()
        try await withNetworkConnection(to: endpoint, using: {
            WebSocket {
                TCP()
            }
            .autoReplyPing(true)
        }) { connection in
            connection.onStateUpdate { _, newState in
                logger.debug("WS state update: \(String(describing: newState), privacy: .public)")
            }

            do {
                let result = try await runRPC(
                    on: connection,
                    host: host,
                    port: port,
                    clientName: clientName,
                    resumeFirstThread: resumeFirstThread,
                    timeout: timeout
                )
                await resultBox.set(result)
            } catch {
                throw error
            }
        }

        guard let result = await resultBox.get() else {
            throw NSError(
                domain: "CodexThreadListChecker",
                code: 17,
                userInfo: [NSLocalizedDescriptionKey: "No result from network connection handler"]
            )
        }
        return result
    }

    private static func runRPC(
        on connection: NetworkConnection<WebSocket>,
        host: String,
        port: Int,
        clientName: String,
        resumeFirstThread: Bool,
        timeout: TimeInterval
    ) async throws -> ThreadListCheckResult {
        do {
            try await send(connection, json: [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": [
                    "clientInfo": [
                        "name": clientName,
                        "version": "0.1.0"
                    ]
                ]
            ])
            logger.debug("Sent initialize request id=1")
        } catch {
            throw wrappedError(host: host, stage: "initialize/send", underlying: error)
        }

        do {
            _ = try await waitForResponse(connection, expectedID: 1, timeout: timeout)
            logger.debug("Received initialize response id=1")
        } catch {
            throw wrappedError(host: host, stage: "initialize/receive", underlying: error)
        }

        do {
            try await send(connection, json: [
                "jsonrpc": "2.0",
                "method": "initialized"
            ])
            logger.debug("Sent initialized notification")
        } catch {
            throw wrappedError(host: host, stage: "initialized/send", underlying: error)
        }

        do {
            try await send(connection, json: [
                "jsonrpc": "2.0",
                "id": 2,
                "method": "thread/list",
                "params": [
                    "archived": false,
                    "sortKey": "updated_at",
                    "limit": 50
                ]
            ])
            logger.debug("Sent thread/list request id=2")
        } catch {
            throw wrappedError(host: host, stage: "thread/list/send", underlying: error)
        }

        let listPayload: [String: Any]
        do {
            listPayload = try await waitForResponse(connection, expectedID: 2, timeout: timeout)
        } catch {
            throw wrappedError(host: host, stage: "thread/list/receive", underlying: error)
        }

        let threads = try parseThreadList(from: listPayload)
        logger.info("Parsed thread/list response threads=\(threads.count)")

        var resumedThreadID: String?
        if resumeFirstThread, let firstID = threads.first?.id {
            do {
                try await send(connection, json: [
                    "jsonrpc": "2.0",
                    "id": 3,
                    "method": "thread/resume",
                    "params": [
                        "threadId": firstID
                    ]
                ])
                logger.debug("Sent thread/resume request id=3 threadId=\(firstID, privacy: .public)")
            } catch {
                throw wrappedError(host: host, stage: "thread/resume/send", underlying: error)
            }

            do {
                _ = try await waitForResponse(connection, expectedID: 3, timeout: timeout)
                resumedThreadID = firstID
                logger.info("thread/resume confirmed threadId=\(firstID, privacy: .public)")
            } catch {
                throw wrappedError(host: host, stage: "thread/resume/receive", underlying: error)
            }
        } else if resumeFirstThread {
            logger.info("thread/resume skipped because thread/list was empty")
        }

        return ThreadListCheckResult(
            connectedHost: host,
            port: port,
            threads: threads,
            resumedThreadID: resumedThreadID,
            attempts: []
        )
    }

    private static func send(
        _ connection: NetworkConnection<WebSocket>,
        json: [String: Any]
    ) async throws {
        let payload = try JSONSerialization.data(withJSONObject: json)
        guard let text = String(data: payload, encoding: .utf8) else {
            logger.error("Failed to encode JSON-RPC payload to UTF-8")
            throw NSError(
                domain: "CodexThreadListChecker",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Failed to encode payload"]
            )
        }
        if let method = json["method"] as? String {
            logger.debug("Sending RPC method=\(method, privacy: .public)")
        }
        try await connection.send(text)
    }

    private static func waitForResponse(
        _ connection: NetworkConnection<WebSocket>,
        expectedID: Int,
        timeout: TimeInterval
    ) async throws -> [String: Any] {
        struct ReceiveChunk: Sendable {
            let data: Data
            let isComplete: Bool
        }

        let deadline = Date().addingTimeInterval(timeout)
        var frameBuffer = Data()

        while Date() < deadline {
            let remaining = max(0.2, deadline.timeIntervalSinceNow)
            let chunk = try await withThrowingTaskGroup(of: ReceiveChunk.self) { group in
                group.addTask {
                    let message = try await connection.receive()
                    switch message.metadata.opcode {
                    case .text:
                        break
                    case .close:
                        throw NSError(
                            domain: "CodexThreadListChecker",
                            code: 16,
                            userInfo: [NSLocalizedDescriptionKey: "WebSocket close frame"]
                        )
                    default:
                        let opcode = String(describing: message.metadata.opcode)
                        logger.debug("Skipping non-text opcode=\(opcode, privacy: .public)")
                        return ReceiveChunk(
                            data: Data(),
                            isComplete: message.metadata.isComplete
                        )
                    }
                    logger.debug("Received frame bytes=\(message.content.count) complete=\(message.metadata.isComplete)")
                    return ReceiveChunk(
                        data: message.content,
                        isComplete: message.metadata.isComplete
                    )
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(remaining))
                    throw NSError(
                        domain: "CodexThreadListChecker",
                        code: 13,
                        userInfo: [NSLocalizedDescriptionKey: "Operation timed out"]
                    )
                }

                guard let result = try await group.next() else {
                    throw NSError(
                        domain: "CodexThreadListChecker",
                        code: 14,
                        userInfo: [NSLocalizedDescriptionKey: "No result from timeout operation"]
                    )
                }
                group.cancelAll()
                return result
            }

            if !chunk.data.isEmpty {
                frameBuffer.append(chunk.data)
            }
            if !chunk.isComplete {
                continue
            }
            let text = String(data: frameBuffer, encoding: .utf8) ?? ""
            guard !text.isEmpty else {
                frameBuffer.removeAll(keepingCapacity: true)
                continue
            }

            let payloads = extractPayloadObjects(from: text)
            guard !payloads.isEmpty else {
                logger.debug("Received non-JSON or empty WebSocket frame while waiting for id=\(expectedID)")
                frameBuffer.removeAll(keepingCapacity: true)
                continue
            }
            frameBuffer.removeAll(keepingCapacity: true)

            for payload in payloads {
                guard let idValue = payload["id"] else {
                    if let errorObject = payload["error"] as? [String: Any],
                       let message = errorObject["message"] as? String {
                        logger.error("RPC payload without id contained error=\(message, privacy: .public)")
                    }
                    continue
                }

                if matchesExpectedID(idValue, expectedID: expectedID) {
                    try throwIfRPCError(payload)
                    logger.debug("Matched RPC response id=\(expectedID)")
                    return payload
                }
            }
        }

        logger.error("Timed out waiting for RPC response id=\(expectedID) timeout=\(timeout, privacy: .public)")
        throw NSError(
            domain: "CodexThreadListChecker",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "Response timeout for id \(expectedID)"]
        )
    }

    private static func throwIfRPCError(_ payload: [String: Any]) throws {
        guard let errorObject = payload["error"] as? [String: Any],
              let message = errorObject["message"] as? String else {
            return
        }
        logger.error("RPC error response message=\(message, privacy: .public)")
        throw NSError(
            domain: "CodexThreadListChecker",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    private static func matchesExpectedID(_ value: Any, expectedID: Int) -> Bool {
        if let id = value as? Int {
            return id == expectedID
        }
        if let id = value as? NSNumber {
            return id.intValue == expectedID
        }
        if let id = value as? String, let intID = Int(id) {
            return intID == expectedID
        }
        return false
    }

    private static func extractPayloadObjects(from text: String) -> [[String: Any]] {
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
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
            if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                result.append(dict)
            }
        }
        return result
    }

    private static func parseThreadList(from payload: [String: Any]) throws -> [SessionThread] {
        guard let result = payload["result"] as? [String: Any],
              let data = result["data"] else {
            logger.error("Invalid thread/list response payload: missing result.data")
            throw NSError(
                domain: "CodexThreadListChecker",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Invalid thread/list payload"]
            )
        }

        let raw = try JSONSerialization.data(withJSONObject: data)
        return try JSONDecoder().decode([SessionThread].self, from: raw)
    }

    private static func deduplicate(_ values: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        for rawValue in values {
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            let key = value.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(value)
        }

        return result
    }

    private static func wsURLHostLiteral(from host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("[") && value.hasSuffix("]") {
            value.removeFirst()
            value.removeLast()
        }
        value = value.replacingOccurrences(of: "%", with: "%25")
        if value.contains(":") {
            return "[\(value)]"
        }
        return value
    }

    private static func wrappedError(host: String, stage: String, underlying: Error) -> Error {
        NSError(
            domain: "CodexThreadListChecker",
            code: 6,
            userInfo: [
                NSLocalizedDescriptionKey: "\(stage) failed on \(host): \(underlying.localizedDescription)"
            ]
        )
    }
}

private actor ResultBox {
    private var value: ThreadListCheckResult?

    func set(_ newValue: ThreadListCheckResult) {
        value = newValue
    }

    func get() -> ThreadListCheckResult? {
        value
    }
}
