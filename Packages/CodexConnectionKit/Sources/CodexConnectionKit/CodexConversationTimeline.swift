import Foundation

public enum CodexMessageRole: String, Equatable, Sendable {
    case user
    case assistant
    case reasoning
    case tool
    case system
}

public enum CodexMessageDeliveryState: Equatable, Sendable {
    case pending
    case failed
}

public struct CodexMessage: Identifiable, Equatable, Sendable {
    public let id: String
    public var role: CodexMessageRole
    public var title: String?
    public var text: String
    public var status: String?
    public var deliveryState: CodexMessageDeliveryState?

    public init(
        id: String,
        role: CodexMessageRole,
        title: String? = nil,
        text: String,
        status: String? = nil,
        deliveryState: CodexMessageDeliveryState? = nil
    ) {
        self.id = id
        self.role = role
        self.title = title
        self.text = text
        self.status = status
        self.deliveryState = deliveryState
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

public enum CodexThreadActivity: Equatable, Sendable {
    case idle
    case thinking
    case responding
    case processing(String?)

    public var isActive: Bool {
        self != .idle
    }

    public var title: String {
        switch self {
        case .idle:
            "Idle"
        case .thinking:
            "Thinking"
        case .responding:
            "Responding"
        case .processing(let label):
            label ?? "Processing"
        }
    }
}

public struct CodexTimelineState: Equatable, Sendable {
    public var messages: [CodexMessage]
    public var activeTurnID: String?

    public init(messages: [CodexMessage] = [], activeTurnID: String? = nil) {
        self.messages = messages
        self.activeTurnID = activeTurnID
    }

    public var activity: CodexThreadActivity {
        CodexConversationTimeline.activity(
            activeTurnID: activeTurnID,
            messages: messages
        )
    }
}

public enum CodexTimelineEvent: Equatable, Sendable {
    case loadedThread(CodexThread)
    case serverNotification(CodexServerNotification, selectedThreadID: String?)
    case localUserMessage(id: String, text: String)
    case localSteerMessage(id: String, text: String)
    case localMessageDeliveryUpdated(id: String, state: CodexMessageDeliveryState?)
    case localMessageRemoved(id: String)
    case cleared
}

public enum CodexTimelineReducer {
    public static func reduce(
        _ state: inout CodexTimelineState,
        event: CodexTimelineEvent
    ) {
        switch event {
        case .loadedThread(let thread):
            state.messages = CodexConversationTimeline.messages(from: thread)
            state.activeTurnID = thread.currentActiveTurnID

        case .serverNotification(let notification, let selectedThreadID):
            reduceServerNotification(
                notification,
                selectedThreadID: selectedThreadID,
                state: &state
            )

        case .localUserMessage(let id, let text):
            upsertLocalMessage(
                id: id,
                text: text,
                status: nil,
                state: &state
            )

        case .localSteerMessage(let id, let text):
            upsertLocalMessage(
                id: id,
                text: text,
                status: "steering",
                state: &state
            )

        case .localMessageDeliveryUpdated(let id, let deliveryState):
            guard let index = state.messages.lastIndex(where: { $0.id == id }) else {
                return
            }
            state.messages[index].deliveryState = deliveryState
            if deliveryState == nil, state.messages[index].role == .user {
                state.messages[index].status = nil
            }

        case .localMessageRemoved(let id):
            state.messages.removeAll { $0.id == id }

        case .cleared:
            state = CodexTimelineState()
        }
    }

    private static func upsertLocalMessage(
        id: String,
        text: String,
        status: String?,
        state: inout CodexTimelineState
    ) {
        if let index = state.messages.lastIndex(where: { $0.id == id }) {
            state.messages[index].role = .user
            state.messages[index].text = text
            state.messages[index].status = status
            state.messages[index].deliveryState = .pending
        } else {
            state.messages.append(
                CodexMessage(
                    id: id,
                    role: .user,
                    text: text,
                    status: status,
                    deliveryState: .pending
                )
            )
        }
    }

    public static func reducing(
        _ state: CodexTimelineState,
        event: CodexTimelineEvent
    ) -> CodexTimelineState {
        var state = state
        reduce(&state, event: event)
        return state
    }

    private static func reduceServerNotification(
        _ notification: CodexServerNotification,
        selectedThreadID: String?,
        state: inout CodexTimelineState
    ) {
        switch notification.method {
        case "turn/started":
            applyTurnStarted(notification.params, selectedThreadID: selectedThreadID, state: &state)
        case "turn/completed":
            applyTurnCompleted(notification.params, selectedThreadID: selectedThreadID, state: &state)
        case "item/started":
            applyStartedItem(notification.params, selectedThreadID: selectedThreadID, state: &state)
        case "item/agentMessage/delta":
            applyAgentDelta(notification.params, selectedThreadID: selectedThreadID, state: &state)
        case "item/plan/delta":
            applyItemDelta(
                notification.params,
                selectedThreadID: selectedThreadID,
                role: .assistant,
                title: "Plan",
                state: &state
            )
        case "item/commandExecution/outputDelta":
            applyItemDelta(
                notification.params,
                selectedThreadID: selectedThreadID,
                role: .tool,
                title: "Command",
                state: &state
            )
        case "item/fileChange/outputDelta":
            applyItemDelta(
                notification.params,
                selectedThreadID: selectedThreadID,
                role: .tool,
                title: "Files",
                state: &state
            )
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            applyReasoningDelta(notification.params, selectedThreadID: selectedThreadID, state: &state)
        case "item/reasoning/summaryPartAdded":
            applyReasoningPartStarted(notification.params, selectedThreadID: selectedThreadID, state: &state)
        case "item/completed":
            markCompletedItem(notification.params, selectedThreadID: selectedThreadID, state: &state)
        default:
            break
        }
    }

    private static func applyTurnStarted(
        _ params: JSONValue?,
        selectedThreadID: String?,
        state: inout CodexTimelineState
    ) {
        guard let object = params?.objectValue,
              isSelectedThread(object, selectedThreadID: selectedThreadID),
              let turnID = notificationTurnID(in: object) ?? object["turn"]?.objectValue?["id"]?.stringValue else {
            return
        }

        state.activeTurnID = turnID
    }

    private static func applyTurnCompleted(
        _ params: JSONValue?,
        selectedThreadID: String?,
        state: inout CodexTimelineState
    ) {
        guard let object = params?.objectValue,
              isSelectedThread(object, selectedThreadID: selectedThreadID) else {
            return
        }

        let completedTurnID = notificationTurnID(in: object)
            ?? object["turn"]?.objectValue?["id"]?.stringValue
        guard state.activeTurnID == nil || completedTurnID == nil || state.activeTurnID == completedTurnID else {
            return
        }

        state.activeTurnID = nil
    }

    private static func applyStartedItem(
        _ params: JSONValue?,
        selectedThreadID: String?,
        state: inout CodexTimelineState
    ) {
        guard let object = params?.objectValue,
              isSelectedThread(object, selectedThreadID: selectedThreadID),
              let item = object["item"]?.objectValue,
              let type = item["type"]?.stringValue else {
            return
        }

        let itemID = item["id"]?.stringValue
            ?? notificationItemID(in: object)
            ?? streamingItemID(in: object, selectedThreadID: selectedThreadID)
        let turnID = notificationTurnID(in: object) ?? itemID
        let initialMessage = CodexConversationTimeline.message(
            from: .object(item),
            turnID: turnID
        )

        let role: CodexMessageRole
        let title: String
        var initialText = initialMessage?.text ?? ""
        switch type {
        case "reasoning":
            role = .reasoning
            title = "Thinking"
        case "plan":
            role = .assistant
            title = "Plan"
        case "commandExecution":
            role = .tool
            title = "Command"
            initialText = streamPreamble(initialText)
        case "fileChange":
            role = .tool
            title = "Files"
            initialText = streamPreamble(initialText)
        default:
            return
        }

        upsertStreamingMessage(
            id: itemID,
            role: role,
            title: title,
            initialText: initialText,
            state: &state
        )
    }

    private static func applyAgentDelta(
        _ params: JSONValue?,
        selectedThreadID: String?,
        state: inout CodexTimelineState
    ) {
        guard let object = params?.objectValue,
              isSelectedThread(object, selectedThreadID: selectedThreadID),
              let delta = object["delta"]?.stringValue,
              !delta.isEmpty else {
            return
        }

        upsertStreamingMessage(
            id: streamingItemID(in: object, selectedThreadID: selectedThreadID),
            role: .assistant,
            delta: delta,
            state: &state
        )
    }

    private static func applyReasoningDelta(
        _ params: JSONValue?,
        selectedThreadID: String?,
        state: inout CodexTimelineState
    ) {
        guard let object = params?.objectValue,
              isSelectedThread(object, selectedThreadID: selectedThreadID),
              let delta = object["delta"]?.stringValue,
              !delta.isEmpty else {
            return
        }

        upsertStreamingMessage(
            id: streamingItemID(in: object, selectedThreadID: selectedThreadID),
            role: .reasoning,
            title: "Thinking",
            delta: delta,
            state: &state
        )
    }

    private static func applyItemDelta(
        _ params: JSONValue?,
        selectedThreadID: String?,
        role: CodexMessageRole,
        title: String,
        state: inout CodexTimelineState
    ) {
        guard let params,
              let delta = try? params.decoded(as: TimelineItemDelta.self),
              delta.threadID == selectedThreadID,
              !delta.delta.isEmpty else {
            return
        }

        upsertStreamingMessage(
            id: delta.itemID,
            role: role,
            title: title,
            delta: delta.delta,
            state: &state
        )
    }

    private static func applyReasoningPartStarted(
        _ params: JSONValue?,
        selectedThreadID: String?,
        state: inout CodexTimelineState
    ) {
        guard let object = params?.objectValue,
              isSelectedThread(object, selectedThreadID: selectedThreadID) else {
            return
        }

        let itemID = streamingItemID(in: object, selectedThreadID: selectedThreadID)
        if let index = state.messages.lastIndex(where: { $0.id == itemID }) {
            state.messages[index].role = .reasoning
            state.messages[index].title = "Thinking"
            state.messages[index].status = "running"
            if !state.messages[index].text.isEmpty, !state.messages[index].text.hasSuffix("\n") {
                state.messages[index].text += "\n"
            }
        } else {
            state.messages.append(
                CodexMessage(
                    id: itemID,
                    role: .reasoning,
                    title: "Thinking",
                    text: "",
                    status: "running"
                )
            )
        }
    }

    private static func markCompletedItem(
        _ params: JSONValue?,
        selectedThreadID: String?,
        state: inout CodexTimelineState
    ) {
        guard let object = params?.objectValue,
              isSelectedThread(object, selectedThreadID: selectedThreadID),
              let item = object["item"]?.objectValue else {
            return
        }

        let itemID = item["id"]?.stringValue ?? notificationItemID(in: object)
        guard let itemID else {
            return
        }

        let completed = CodexConversationTimeline.message(
            from: .object(item),
            turnID: notificationTurnID(in: object) ?? itemID
        )

        if let index = state.messages.lastIndex(where: { $0.id == itemID }) {
            if let completed {
                state.messages[index].role = completed.role
                state.messages[index].title = completed.title
                state.messages[index].text = completed.text
            }

            if item["type"]?.stringValue == "reasoning" {
                state.messages[index].role = .reasoning
                state.messages[index].title = "Thinking"
            }
            state.messages[index].status = "completed"
        } else if var completed,
                  let type = item["type"]?.stringValue,
                  ["plan", "commandExecution", "fileChange"].contains(type) {
            completed.status = "completed"
            state.messages.append(completed)
        }
    }

    private static func streamPreamble(_ text: String) -> String {
        guard !text.isEmpty, !text.hasSuffix("\n\n") else {
            return text
        }
        return text + "\n\n"
    }

    private static func upsertStreamingMessage(
        id: String,
        role: CodexMessageRole,
        title: String? = nil,
        initialText: String = "",
        delta: String? = nil,
        state: inout CodexTimelineState
    ) {
        if let index = state.messages.lastIndex(where: { $0.id == id }) {
            state.messages[index].role = role
            state.messages[index].title = title
            state.messages[index].status = "running"
            if let delta {
                state.messages[index].text += delta
            } else if state.messages[index].text.isEmpty {
                state.messages[index].text = initialText
            }
        } else {
            state.messages.append(
                CodexMessage(
                    id: id,
                    role: role,
                    title: title,
                    text: delta ?? initialText,
                    status: "running"
                )
            )
        }
    }

    private static func isSelectedThread(
        _ object: [String: JSONValue],
        selectedThreadID: String?
    ) -> Bool {
        guard let selectedThreadID else {
            return false
        }

        return object["threadId"]?.stringValue == selectedThreadID
            || object["thread_id"]?.stringValue == selectedThreadID
    }

    private static func streamingItemID(
        in object: [String: JSONValue],
        selectedThreadID: String?
    ) -> String {
        notificationItemID(in: object)
            ?? notificationTurnID(in: object)
            ?? "stream-\(selectedThreadID ?? "unknown")"
    }

    private static func notificationItemID(in object: [String: JSONValue]) -> String? {
        object["itemId"]?.stringValue ?? object["item_id"]?.stringValue
    }

    private static func notificationTurnID(in object: [String: JSONValue]) -> String? {
        object["turnId"]?.stringValue ?? object["turn_id"]?.stringValue
    }
}

private struct TimelineItemDelta: Decodable {
    let threadID: String
    let turnID: String
    let itemID: String
    let delta: String

    private enum CodingKeys: String, CodingKey {
        case threadID = "threadId"
        case turnID = "turnId"
        case itemID = "itemId"
        case threadIDSnake = "thread_id"
        case turnIDSnake = "turn_id"
        case itemIDSnake = "item_id"
        case delta
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID)
            ?? container.decode(String.self, forKey: .threadIDSnake)
        turnID = try container.decodeIfPresent(String.self, forKey: .turnID)
            ?? container.decode(String.self, forKey: .turnIDSnake)
        itemID = try container.decodeIfPresent(String.self, forKey: .itemID)
            ?? container.decode(String.self, forKey: .itemIDSnake)
        delta = try container.decode(String.self, forKey: .delta)
    }
}

public enum CodexConversationTimeline {
    public static func messages(from thread: CodexThread) -> [CodexMessage] {
        thread.turns.flatMap { turn in
            turn.items.compactMap { message(from: $0, turnID: turn.id) }
        }
    }

    public static func activity(
        activeTurnID: String?,
        messages: [CodexMessage]
    ) -> CodexThreadActivity {
        if let streamingMessage = messages.last(where: \.isStreaming) {
            switch streamingMessage.role {
            case .reasoning:
                return .thinking
            case .assistant:
                return .responding
            case .tool:
                return .processing(streamingMessage.title)
            case .user, .system:
                return .processing(nil)
            }
        }

        return activeTurnID == nil ? .idle : .processing(nil)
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
