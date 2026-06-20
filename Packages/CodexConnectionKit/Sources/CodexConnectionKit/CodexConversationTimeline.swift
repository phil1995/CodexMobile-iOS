import Foundation

public enum CodexMessageRole: String, Equatable, Sendable {
    case user
    case assistant
    case reasoning
    case tool
    case system
}

public struct CodexMessage: Identifiable, Equatable, Sendable {
    public let id: String
    public var role: CodexMessageRole
    public var title: String?
    public var text: String
    public var status: String?

    public init(
        id: String,
        role: CodexMessageRole,
        title: String? = nil,
        text: String,
        status: String? = nil
    ) {
        self.id = id
        self.role = role
        self.title = title
        self.text = text
        self.status = status
    }

    public var isStreaming: Bool {
        guard let status else {
            return false
        }

        return status == "running" || status == "inProgress" || status == "in_progress"
    }

    public var isCollapsedByDefault: Bool {
        role == .reasoning && !isStreaming
    }
}

public enum CodexConversationTimeline {
    public static func messages(from thread: CodexThread) -> [CodexMessage] {
        thread.turns.flatMap { turn in
            turn.items.compactMap { message(from: $0, turnID: turn.id) }
        }
    }

    public static func message(from item: JSONValue, turnID: String) -> CodexMessage? {
        guard let object = item.objectValue else {
            return nil
        }

        let type = object["type"]?.stringValue ?? "item"
        let id = object["id"]?.stringValue ?? "\(turnID)-\(type)-\(abs(object.description.hashValue))"
        let status = object["status"]?.stringValue

        switch type {
        case "userMessage":
            let text = object["content"]?.arrayValue?
                .compactMap(extractText(from:))
                .joined(separator: "\n\n") ?? ""
            return text.isEmpty ? nil : CodexMessage(id: id, role: .user, text: text, status: status)

        case "agentMessage":
            let text = object["text"]?.stringValue ?? ""
            return text.isEmpty ? nil : CodexMessage(id: id, role: .assistant, text: text, status: status)

        case "reasoning":
            let summary = object["summary"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let content = object["content"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let text = (summary + content).joined(separator: "\n")
            return text.isEmpty ? nil : CodexMessage(id: id, role: .reasoning, title: "Thinking", text: text, status: status)

        case "plan":
            let text = object["text"]?.stringValue ?? ""
            return text.isEmpty ? nil : CodexMessage(id: id, role: .assistant, title: "Plan", text: text, status: status)

        case "commandExecution":
            let command = object["command"]?.stringValue ?? "Command"
            let output = object["aggregatedOutput"]?.stringValue
            let text = [command, output].compactMap { value in
                guard let value, !value.isEmpty else { return nil }
                return value
            }.joined(separator: "\n\n")
            return CodexMessage(id: id, role: .tool, title: "Command", text: text, status: status)

        case "fileChange":
            let count = object["changes"]?.arrayValue?.count ?? 0
            return CodexMessage(id: id, role: .tool, title: "Files", text: "\(count) file change(s)", status: status)

        case "mcpToolCall":
            let server = object["server"]?.stringValue
            let tool = object["tool"]?.stringValue ?? "Tool"
            let text = [server, tool].compactMap { $0 }.joined(separator: " / ")
            return CodexMessage(id: id, role: .tool, title: "Tool", text: text, status: status)

        case "webSearch":
            let query = object["query"]?.stringValue ?? "Web search"
            return CodexMessage(id: id, role: .tool, title: "Search", text: query, status: status)

        default:
            guard let text = extractText(from: item), !text.isEmpty else {
                return nil
            }
            return CodexMessage(id: id, role: .system, title: type, text: text, status: status)
        }
    }

    public static func extractText(from value: JSONValue) -> String? {
        switch value {
        case .string(let text):
            return text
        case .number, .bool, .null:
            return nil
        case .array(let values):
            let text = values.compactMap(extractText(from:)).joined(separator: "\n")
            return text.isEmpty ? nil : text
        case .object(let object):
            for key in ["text", "output", "message", "review", "query"] {
                if let text = object[key]?.stringValue, !text.isEmpty {
                    return text
                }
            }
            if let content = object["content"] {
                return extractText(from: content)
            }
            if let result = object["result"] {
                return extractText(from: result)
            }
            return nil
        }
    }
}
