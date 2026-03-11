import CodexConnectionKit
import Foundation

@main
struct CodexConnectionCLI {
    static func main() async {
        do {
            let options = try CLIOptions(arguments: CommandLine.arguments)
            let session = try CodexConnectionSession(
                endpoint: CodexWebSocketEndpoint(host: options.host, port: options.port),
                clientName: options.clientName,
                clientVersion: options.clientVersion,
                timeout: options.timeout
            )
            defer {
                Task {
                    await session.close()
                }
            }

            print("Connecting to \(options.host):\(options.port)...")
            try await session.connect()
            print("Handshake completed")

            print("Requesting thread/list...")
            let threads = try await session.refreshThreads(
                limit: options.limit,
                archived: false,
                sortKey: "updated_at",
                resumeFirstThread: options.resumeFirst
            )

            print("Connected to \(options.host):\(options.port)")
            print("Threads: \(threads.count)")
            for thread in threads.prefix(10) {
                let title = thread.title ?? "(untitled)"
                print("- \(thread.id) | \(title)")
            }

            let selectedThreadID = options.threadID ?? threads.first?.id

            if options.resumeFirst, let selectedThreadID {
                print("Resumed thread: \(selectedThreadID)")
            }

            if options.readFirstThread, let selectedThreadID {
                let turns = try await session.loadConversation(threadID: selectedThreadID)
                print("Loaded conversation for \(selectedThreadID): \(turns.count) turn items")
                for turn in turns.suffix(10) {
                    print("  [\(turn.role)] \(turn.text)")
                }
            }

            if let message = options.sendMessage, let selectedThreadID {
                print("Sending message to \(selectedThreadID): \(message)")
                let turns = try await session.sendMessage(
                    threadID: selectedThreadID,
                    message: message
                ) { turns in
                    if let lastTurn = turns.last {
                        print("  update [\(lastTurn.role)] \(lastTurn.text)")
                    }
                }
                print("Conversation after send: \(turns.count) turn items")
                for turn in turns.suffix(10) {
                    print("  [\(turn.role)] \(turn.text)")
                }
            }

            if options.json {
                let snapshot = await session.snapshot()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(CLISnapshot(snapshot: snapshot))
                if let text = String(data: data, encoding: .utf8) {
                    print(text)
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
    let json: Bool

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
        var json = false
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
            case "--json":
                json = true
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
        self.json = json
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
  --json                     Print the final shared-session snapshot as JSON
  --help                     Show this help
"""
}

private struct CLISnapshot: Encodable {
    let endpoint: Endpoint
    let state: String
    let lastErrorDescription: String?
    let threads: [Thread]
    let conversationStatus: [String: String]
    let conversations: [String: [Turn]]
    let timelines: [String: Timeline]

    init(snapshot: CodexConnectionSessionSnapshot) {
        endpoint = Endpoint(
            host: snapshot.endpoint.host,
            port: snapshot.endpoint.port,
            path: snapshot.endpoint.path
        )
        state = snapshot.state.rawValue
        lastErrorDescription = snapshot.lastErrorDescription
        threads = snapshot.threads.map {
            Thread(
                id: $0.id,
                title: $0.title,
                preview: $0.preview,
                cwd: $0.cwd,
                updatedAt: $0.updatedAt
            )
        }
        conversationStatus = snapshot.conversationStatus
        conversations = snapshot.conversations.mapValues { turns in
            turns.map {
                Turn(
                    id: $0.id,
                    role: $0.role,
                    text: $0.text,
                    timestamp: $0.timestamp
                )
            }
        }
        timelines = snapshot.timelines.mapValues(Timeline.init)
    }

    struct Endpoint: Encodable {
        let host: String
        let port: Int
        let path: String
    }

    struct Thread: Encodable {
        let id: String
        let title: String?
        let preview: String?
        let cwd: String?
        let updatedAt: String?
    }

    struct Turn: Encodable {
        let id: String
        let role: String
        let text: String
        let timestamp: String?
    }

    struct Timeline: Encodable {
        let messages: [Turn]
        let streamItems: [StreamItem]
        let livePresentation: LivePresentation

        init(state: CodexConversationTimelineState) {
            messages = state.messages.map {
                Turn(id: $0.id, role: $0.role, text: $0.text, timestamp: $0.timestamp)
            }
            streamItems = state.streamItems.map(StreamItem.init)
            livePresentation = LivePresentation(state: state.livePresentation)
        }
    }

    struct StreamItem: Encodable {
        let id: String
        let kind: String
        let title: String
        let text: String
        let detail: String?

        init(item: CodexConversationTimelineStreamItem) {
            id = item.id
            kind = item.kind.rawValue
            title = item.title
            text = item.text
            detail = item.detail
        }
    }

    struct LivePresentation: Encodable {
        let state: String
        let reasoningLabel: String?

        init(state: CodexThreadLivePresentationState) {
            self.state = state.state.rawValue
            reasoningLabel = state.reasoningLabel
        }
    }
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
