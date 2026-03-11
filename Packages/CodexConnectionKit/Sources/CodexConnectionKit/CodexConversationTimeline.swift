import Foundation

public enum CodexConversationTimelineStreamKind: String, Sendable, Hashable, Codable {
    case reasoning
    case plan
    case command
    case fileChange
}

public struct CodexConversationTimelineStreamItem: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let kind: CodexConversationTimelineStreamKind
    public var title: String
    public var text: String
    public var detail: String?

    public init(
        id: String,
        kind: CodexConversationTimelineStreamKind,
        title: String,
        text: String,
        detail: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.detail = detail
    }
}

public enum CodexConversationTimelineItem: Identifiable, Hashable, Sendable {
    case message(CodexConversationTurn)
    case stream(CodexConversationTimelineStreamItem)

    public var id: String {
        switch self {
        case .message(let turn):
            return "message-\(turn.id)"
        case .stream(let item):
            return "stream-\(item.id)"
        }
    }
}

public enum CodexThreadPresentationState: String, Sendable, Hashable, Codable {
    case idle
    case thinking
    case streaming
}

public struct CodexThreadLivePresentationState: Sendable, Hashable, Codable {
    public var state: CodexThreadPresentationState
    public var reasoningLabel: String?

    public init(
        state: CodexThreadPresentationState = .idle,
        reasoningLabel: String? = nil
    ) {
        self.state = state
        self.reasoningLabel = reasoningLabel
    }
}

public struct CodexConversationTimelineState: Sendable, Hashable, Codable {
    public var messages: [CodexConversationTurn]
    public var streamItems: [CodexConversationTimelineStreamItem]
    public var livePresentation: CodexThreadLivePresentationState

    public init(
        messages: [CodexConversationTurn] = [],
        streamItems: [CodexConversationTimelineStreamItem] = [],
        livePresentation: CodexThreadLivePresentationState = .init()
    ) {
        self.messages = messages
        self.streamItems = streamItems
        self.livePresentation = livePresentation
    }

    public var items: [CodexConversationTimelineItem] {
        let messageIDs = Set(messages.map(\.id))
        let visibleStreamItems = streamItems.filter { !messageIDs.contains($0.id) }
        return messages.map(CodexConversationTimelineItem.message)
            + visibleStreamItems.map(CodexConversationTimelineItem.stream)
    }
}

public enum CodexConversationTimelineAction: Sendable {
    case setMessages([CodexConversationTurn])
    case turnStarted
    case turnCompleted
    case turnErrored
    case agentMessageDelta(itemID: String, delta: String)
    case reasoningSummaryDelta(itemID: String, delta: String)
    case reasoningSummaryBoundary(itemID: String)
    case reasoningTextDelta(itemID: String, delta: String)
    case planDelta(itemID: String, delta: String)
    case turnPlanUpdated(turnID: String, explanation: String?)
    case commandOutputDelta(itemID: String, delta: String)
    case fileChangeOutputDelta(itemID: String, delta: String)
    case terminalInteraction(itemID: String, stdin: String)
}

public func codexReduceConversationTimeline(
    state: inout CodexConversationTimelineState,
    action: CodexConversationTimelineAction
) {
    switch action {
    case .setMessages(let messages):
        state.messages = messages

    case .turnStarted:
        state.livePresentation = .init(state: .thinking)

    case .turnCompleted, .turnErrored:
        state.livePresentation = .init()

    case .agentMessageDelta(let itemID, let delta):
        upsertAssistantMessage(
            id: itemID,
            delta: delta,
            into: &state
        )

    case .reasoningSummaryDelta(let itemID, let delta):
        upsert(
            id: itemID,
            kind: .reasoning,
            title: "Thinking",
            text: delta,
            detail: nil,
            into: &state,
            appendToText: false,
            appendToTitle: true
        )
        state.livePresentation.state = .thinking
        state.livePresentation.reasoningLabel = normalizedReasoningLabel(
            currentStreamItem(id: itemID, in: state.streamItems)?.title ?? delta
        )

    case .reasoningSummaryBoundary(let itemID):
        guard let index = state.streamItems.firstIndex(where: { $0.id == itemID }) else {
            return
        }
        if !state.streamItems[index].text.hasSuffix("\n\n") {
            state.streamItems[index].text += "\n\n"
        }

    case .reasoningTextDelta(let itemID, let delta):
        upsert(
            id: itemID,
            kind: .reasoning,
            title: "Thinking",
            text: delta,
            detail: nil,
            into: &state,
            appendToText: true
        )
        state.livePresentation.state = .thinking

    case .planDelta(let itemID, let delta):
        upsert(
            id: itemID,
            kind: .plan,
            title: "Plan",
            text: delta,
            detail: nil,
            into: &state,
            appendToText: true
        )
        state.livePresentation.state = .thinking

    case .turnPlanUpdated(let turnID, let explanation):
        upsert(
            id: turnID,
            kind: .plan,
            title: "Plan",
            text: explanation ?? "",
            detail: "Updated",
            into: &state,
            appendToText: false
        )

    case .commandOutputDelta(let itemID, let delta):
        upsert(
            id: itemID,
            kind: .command,
            title: "Command Output",
            text: delta,
            detail: nil,
            into: &state,
            appendToText: true
        )
        state.livePresentation.state = .thinking

    case .fileChangeOutputDelta(let itemID, let delta):
        upsert(
            id: itemID,
            kind: .fileChange,
            title: "File Changes",
            text: delta,
            detail: nil,
            into: &state,
            appendToText: true
        )
        state.livePresentation.state = .thinking

    case .terminalInteraction(let itemID, let stdin):
        upsert(
            id: itemID,
            kind: .command,
            title: "Terminal Input",
            text: stdin,
            detail: "Awaiting input",
            into: &state,
            appendToText: true
        )
    }
}

private func upsert(
    id: String,
    kind: CodexConversationTimelineStreamKind,
    title: String,
    text: String,
    detail: String?,
    into state: inout CodexConversationTimelineState,
    appendToText: Bool,
    appendToTitle: Bool = false
) {
    if let index = state.streamItems.firstIndex(where: { $0.id == id }) {
        if appendToTitle {
            state.streamItems[index].title += title
        } else if state.streamItems[index].title.isEmpty {
            state.streamItems[index].title = title
        }
        if appendToText {
            state.streamItems[index].text += text
        } else if !text.isEmpty {
            state.streamItems[index].text = text
        }
        if let detail {
            state.streamItems[index].detail = detail
        }
        return
    }

    state.streamItems.append(
        .init(id: id, kind: kind, title: title, text: text, detail: detail)
    )
}

private func upsertAssistantMessage(
    id: String,
    delta: String,
    into state: inout CodexConversationTimelineState
) {
    state.streamItems.removeAll { $0.id == id }

    if let index = state.messages.firstIndex(where: { $0.id == id }) {
        let existing = state.messages[index]
        state.messages[index] = .init(
            id: existing.id,
            role: existing.role,
            text: existing.text + delta,
            timestamp: existing.timestamp
        )
        return
    }

    state.messages.append(
        .init(
            id: id,
            role: "assistant",
            text: delta,
            timestamp: nil
        )
    )
}

private func currentStreamItem(
    id: String,
    in items: [CodexConversationTimelineStreamItem]
) -> CodexConversationTimelineStreamItem? {
    items.first(where: { $0.id == id })
}

private func normalizedReasoningLabel(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        return nil
    }
    if let firstLine = trimmed.split(separator: "\n").first {
        return String(firstLine)
    }
    return trimmed
}
