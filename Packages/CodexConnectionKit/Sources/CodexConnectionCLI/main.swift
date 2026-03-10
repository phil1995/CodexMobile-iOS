import CodexConnectionKit
import Foundation

@main
struct CodexConnectionCLI {
    static func main() async {
        do {
            let options = try CLIOptions(arguments: CommandLine.arguments)
            let endpoint = CodexWebSocketEndpoint(host: options.host, port: options.port)
            let client = try CodexWebSocketRPCClient(endpoint: endpoint, timeout: options.timeout)
            defer {
                Task {
                    await client.close()
                }
            }

            print("Connecting to \(options.host):\(options.port)...")
            try await performHandshake(
                clientName: options.clientName,
                clientVersion: options.clientVersion,
                using: client
            )
            print("Handshake completed")

            print("Requesting thread/list...")
            let threads = try await client.listThreads(limit: options.limit, archived: false, sortKey: "updated_at")

            print("Connected to \(options.host):\(options.port)")
            print("Threads: \(threads.count)")
            for thread in threads.prefix(10) {
                let title = thread.title ?? "(untitled)"
                print("- \(thread.id) | \(title)")
            }

            let selectedThreadID = options.threadID ?? threads.first?.id

            if options.resumeFirst, let selectedThreadID {
                try await client.resumeThread(threadID: selectedThreadID)
                print("Resumed thread: \(selectedThreadID)")
            }

            if options.readFirstThread, let selectedThreadID {
                let turns = try await client.readConversation(threadID: selectedThreadID)
                print("Loaded conversation for \(selectedThreadID): \(turns.count) turn items")
                for turn in turns.suffix(10) {
                    print("  [\(turn.role)] \(turn.text)")
                }
            }

            if let message = options.sendMessage, let selectedThreadID {
                print("Sending message to \(selectedThreadID): \(message)")
                try await client.sendUserMessage(
                    threadID: selectedThreadID,
                    message: message,
                    timeout: options.timeout
                ) { event in
                    switch event {
                    case .itemStarted(let payload):
                        print("  event item/started id=\(payload.itemID)")
                    case .itemCompleted(let payload):
                        print("  event item/completed id=\(payload.itemID)")
                    case .agentMessageDelta(let payload):
                        print("  event item/agentMessage/delta id=\(payload.itemID) chars=\(payload.delta.count)")
                    }
                } onThreadEvent: { event in
                    switch event {
                    case .turnStarted(let payload):
                        print("  event turn/started turn=\(payload.turnID ?? "nil")")
                    case .turnCompleted(let payload):
                        print("  event turn/completed turn=\(payload.turnID ?? "nil")")
                    case .turnError(let payload):
                        print("  event error turn=\(payload.turnID ?? "nil") retry=\(payload.willRetry) message=\(payload.message)")
                    default:
                        break
                    }
                }
                let turns = try await client.readConversation(threadID: selectedThreadID)
                print("Conversation after send: \(turns.count) turn items")
                for turn in turns.suffix(10) {
                    print("  [\(turn.role)] \(turn.text)")
                }
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}

private struct CLIOptions {
    let host: String
    let port: Int
    let clientName: String
    let clientVersion: String
    let timeout: TimeInterval
    let limit: Int
    let resumeFirst: Bool
    let readFirstThread: Bool
    let sendMessage: String?
    let threadID: String?

    init(arguments: [String]) throws {
        var host = "127.0.0.1"
        var port = 8000
        var clientName = "CodexConnectionCLI"
        var clientVersion = "0.1.0"
        var timeout: TimeInterval = 6
        var limit = 50
        var resumeFirst = false
        var readFirstThread = false
        var sendMessage: String?
        var threadID: String?
        let value: (_ index: Int, _ name: String) throws -> String = { index, name in
            guard index < arguments.count else {
                throw CLIError.missingValue(name)
            }
            return arguments[index]
        }

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--host":
                index += 1
                host = try value(index, "host")
            case "--port":
                index += 1
                let portValue = try value(index, "port")
                guard let parsed = Int(portValue) else {
                    throw CLIError.invalidValue("port", portValue)
                }
                port = parsed
            case "--client-name":
                index += 1
                clientName = try value(index, "client-name")
            case "--client-version":
                index += 1
                clientVersion = try value(index, "client-version")
            case "--timeout":
                index += 1
                let timeoutValue = try value(index, "timeout")
                guard let parsed = Double(timeoutValue) else {
                    throw CLIError.invalidValue("timeout", timeoutValue)
                }
                timeout = parsed
            case "--limit":
                index += 1
                let limitValue = try value(index, "limit")
                guard let parsed = Int(limitValue) else {
                    throw CLIError.invalidValue("limit", limitValue)
                }
                limit = parsed
            case "--resume-first":
                resumeFirst = true
            case "--read-first-thread":
                readFirstThread = true
            case "--send-message":
                index += 1
                sendMessage = try value(index, "send-message")
            case "--thread-id":
                index += 1
                threadID = try value(index, "thread-id")
            case "--help", "-h":
                print(Self.help)
                exit(0)
            default:
                throw CLIError.unknownArgument(arg)
            }
            index += 1
        }

        self.host = host
        self.port = port
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.timeout = timeout
        self.limit = limit
        self.resumeFirst = resumeFirst
        self.readFirstThread = readFirstThread
        self.sendMessage = sendMessage
        self.threadID = threadID
    }

    static let help = """
Usage: codex-connection-cli [options]
  --host <host>              Hostname or IP address (default: 127.0.0.1)
  --port <port>              WebSocket port (default: 8000)
  --client-name <name>       Handshake client name (default: CodexConnectionCLI)
  --client-version <version> Handshake client version (default: 0.1.0)
  --timeout <seconds>        Response timeout in seconds (default: 6)
  --limit <count>            thread/list limit (default: 50)
  --resume-first             Resume the first thread after listing
  --read-first-thread        Load thread/read for the first thread and print recent turns
  --send-message <text>      Send turn/start text to the first thread and reload conversation
  --thread-id <id>           Use a specific thread id instead of the first thread
  --help                     Show this help
"""
}

private enum CLIError: Error, LocalizedError {
    case unknownArgument(String)
    case missingValue(String)
    case invalidValue(String, String)

    var errorDescription: String? {
        switch self {
        case .unknownArgument(let argument):
            return "Unknown argument: \(argument)"
        case .missingValue(let name):
            return "Missing value for --\(name)"
        case .invalidValue(let name, let value):
            return "Invalid value for --\(name): \(value)"
        }
    }
}
