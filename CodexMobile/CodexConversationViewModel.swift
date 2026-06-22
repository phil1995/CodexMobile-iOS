import CodexConnectionKit
import Dependencies
import Foundation
import Observation

enum ConversationSendMode: String, CaseIterable, Hashable, Identifiable, Sendable {
    case queue
    case steer

    var id: Self { self }
}

struct QueuedComposerMessage: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
}

@MainActor
@Observable
final class CodexConversationViewModel {
    var selectedProjectCWD: String?
    var selectedThreadID: String?
    var selectedThread: CodexThread?
    var messages: [CodexMessage] = []
    var composerText = ""
    var composerSendMode: ConversationSendMode = .queue
    var activeTurnID: String?
    var queuedComposerMessages: [QueuedComposerMessage] = []
    var isCreatingThread = false
    var isLoadingThread = false
    var isSending = false
    var statusMessage: String?

    var isTurnActive: Bool {
        activeTurnID != nil
    }

    @ObservationIgnored private let client: CodexServerClient
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let generateUUID: @Sendable () -> UUID

    init(
        client: CodexServerClient? = nil,
        sleep: (@Sendable (Duration) async -> Void)? = nil,
        uuid: (@Sendable () -> UUID)? = nil
    ) {
        @Dependency(\.codexServerClient) var defaultClient
        @Dependency(\.continuousClock) var defaultClock
        @Dependency(\.uuid) var defaultUUID

        self.client = client ?? defaultClient
        self.sleep = sleep ?? { duration in
            try? await defaultClock.sleep(for: duration)
        }
        self.generateUUID = uuid ?? {
            defaultUUID()
        }
    }

    func prepareNewChat(in cwd: String?) {
        selectedProjectCWD = cwd
        selectedThreadID = nil
        selectedThread = nil
        messages = []
        activeTurnID = nil
        queuedComposerMessages = []
        statusMessage = nil
    }

    func prepareExistingChat(_ thread: CodexThread) {
        selectedProjectCWD = thread.cwd
        selectedThreadID = thread.id
        selectedThread = thread
        messages = CodexConversationTimeline.messages(from: thread)
        activeTurnID = thread.currentActiveTurnID
        queuedComposerMessages = []
        statusMessage = nil
    }

    func startNewChat(
        selectedModel: @MainActor () -> String?,
        reasoningEffort: CodexReasoningEffort?,
        ensureConnected: @MainActor () async -> Bool,
        refreshConfiguration: @MainActor () async -> Void,
        refreshThreads: @MainActor () async -> Void
    ) async {
        guard !isCreatingThread else {
            return
        }

        guard await ensureConnected() else {
            return
        }

        isCreatingThread = true
        defer { isCreatingThread = false }

        await refreshConfiguration()

        do {
            let session = try await client.startThread(
                selectedProjectCWD,
                selectedModel(),
                reasoningEffort
            )
            selectedThreadID = session.thread.id
            selectedThread = session.thread
            messages = CodexConversationTimeline.messages(from: session.thread)
            activeTurnID = session.thread.currentActiveTurnID
            await refreshThreads()
        } catch {
            CodexLog.error("[conversation] Start thread failed cwd=\(selectedProjectCWD ?? "nil") error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    func loadExistingChat(
        model: String?,
        refreshThreads: @MainActor () async -> Void
    ) async -> CodexSessionConfiguration? {
        guard let threadID = selectedThreadID else {
            return nil
        }

        isLoadingThread = true
        defer { isLoadingThread = false }

        do {
            let loaded = try await client.readThread(threadID)
            selectedThread = loaded
            messages = CodexConversationTimeline.messages(from: loaded)
            activeTurnID = loaded.currentActiveTurnID
        } catch {
            CodexLog.error("[conversation] Read thread failed threadID=\(threadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }

        do {
            let session = try await client.resumeThread(threadID, selectedProjectCWD, model)
            await refreshThreads()
            return session
        } catch {
            CodexLog.error("[conversation] Resume thread failed threadID=\(threadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
            return nil
        }
    }

    func sendComposerMessage(
        model: String?,
        reasoningEffort: CodexReasoningEffort?,
        ensureThread: @MainActor () async -> Bool,
        refreshSelectedThread: @MainActor () async -> Void,
        refreshThreads: @MainActor () async -> Void
    ) async {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else {
            return
        }
        statusMessage = nil

        if selectedThreadID == nil {
            guard await ensureThread() else {
                return
            }
        }
        guard let threadID = selectedThreadID else {
            return
        }

        composerText = ""
        if let activeTurnID {
            switch composerSendMode {
            case .queue:
                queuedComposerMessages.append(
                    QueuedComposerMessage(
                        id: "queued-\(generateUUID().uuidString)",
                        text: text
                    )
                )
                return

            case .steer:
                _ = await steerText(
                    text,
                    threadID: threadID,
                    expectedTurnID: activeTurnID
                )
                return
            }
        }

        _ = await startTurnText(
            text,
            threadID: threadID,
            model: model,
            reasoningEffort: reasoningEffort,
            refreshSelectedThread: refreshSelectedThread,
            refreshThreads: refreshThreads
        )
    }

    func sendNextQueuedMessageIfPossible(
        model: String?,
        reasoningEffort: CodexReasoningEffort?,
        refreshSelectedThread: @MainActor () async -> Void,
        refreshThreads: @MainActor () async -> Void
    ) async {
        guard activeTurnID == nil,
              !isSending,
              !queuedComposerMessages.isEmpty else {
            return
        }
        guard let threadID = selectedThreadID else {
            return
        }

        let queuedMessage = queuedComposerMessages.removeFirst()
        let didStartTurn = await startTurnText(
            queuedMessage.text,
            threadID: threadID,
            model: model,
            reasoningEffort: reasoningEffort,
            refreshSelectedThread: refreshSelectedThread,
            refreshThreads: refreshThreads
        )
        if !didStartTurn {
            queuedComposerMessages.insert(queuedMessage, at: 0)
        }
    }

    func steerQueuedMessage(_ message: QueuedComposerMessage) async {
        guard let threadID = selectedThreadID,
              let activeTurnID,
              let index = queuedComposerMessages.firstIndex(where: { $0.id == message.id }) else {
            return
        }

        let queuedMessage = queuedComposerMessages.remove(at: index)
        let didSteer = await steerText(
            queuedMessage.text,
            threadID: threadID,
            expectedTurnID: activeTurnID
        )
        if !didSteer {
            queuedComposerMessages.insert(
                queuedMessage,
                at: min(index, queuedComposerMessages.count)
            )
        }
    }

    func deleteQueuedMessage(_ message: QueuedComposerMessage) {
        queuedComposerMessages.removeAll { $0.id == message.id }
    }

    func refreshSelectedThread() async {
        guard let selectedThreadID else {
            return
        }

        do {
            let thread = try await client.readThread(selectedThreadID)
            selectedThread = thread
            messages = CodexConversationTimeline.messages(from: thread)
            activeTurnID = thread.currentActiveTurnID
        } catch {
            CodexLog.error("[conversation] Refresh selected thread failed threadID=\(selectedThreadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    func handle(_ notification: CodexServerNotification) {
        switch notification.method {
        case "turn/started":
            applyTurnStarted(notification.params)
        case "turn/completed":
            applyTurnCompleted(notification.params)
        case "item/started":
            applyStartedItem(notification.params)
        case "item/agentMessage/delta":
            applyAgentDelta(notification.params)
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            applyReasoningDelta(notification.params)
        case "item/reasoning/summaryPartAdded":
            applyReasoningPartStarted(notification.params)
        case "item/completed":
            markCompletedItem(notification.params)
        default:
            break
        }
    }

    private func startTurnText(
        _ text: String,
        threadID: String,
        model: String?,
        reasoningEffort: CodexReasoningEffort?,
        refreshSelectedThread: @MainActor () async -> Void,
        refreshThreads: @MainActor () async -> Void
    ) async -> Bool {
        isSending = true
        statusMessage = nil
        messages.append(
            CodexMessage(
                id: "local-\(generateUUID().uuidString)",
                role: .user,
                text: text
            )
        )

        do {
            let turn = try await client.startTurn(
                threadID,
                text,
                selectedProjectCWD,
                model,
                reasoningEffort
            )
            activeTurnID = turn.id
            await sleep(.milliseconds(800))
            await refreshSelectedThread()
            await refreshThreads()
            isSending = false
            return true
        } catch {
            CodexLog.error("[conversation] Start turn failed threadID=\(threadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
            isSending = false
            return false
        }
    }

    private func steerText(
        _ text: String,
        threadID: String,
        expectedTurnID: String
    ) async -> Bool {
        isSending = true
        statusMessage = nil
        messages.append(
            CodexMessage(
                id: "local-\(generateUUID().uuidString)",
                role: .user,
                text: text,
                status: "steering"
            )
        )

        do {
            activeTurnID = try await client.steerTurn(
                threadID,
                expectedTurnID,
                text
            )
            isSending = false
            return true
        } catch {
            CodexLog.error("[conversation] Steer turn failed threadID=\(threadID) expectedTurnID=\(expectedTurnID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
            isSending = false
            return false
        }
    }

    private func applyTurnStarted(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              isSelectedThread(object),
              let turnID = notificationTurnID(in: object) ?? object["turn"]?.objectValue?["id"]?.stringValue else {
            return
        }

        activeTurnID = turnID
    }

    private func applyTurnCompleted(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              isSelectedThread(object) else {
            return
        }

        let completedTurnID = notificationTurnID(in: object)
            ?? object["turn"]?.objectValue?["id"]?.stringValue
        guard activeTurnID == nil || completedTurnID == nil || activeTurnID == completedTurnID else {
            return
        }

        activeTurnID = nil
    }

    private func applyStartedItem(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              isSelectedThread(object),
              let item = object["item"]?.objectValue,
              item["type"]?.stringValue == "reasoning" else {
            return
        }

        let itemID = item["id"]?.stringValue
            ?? notificationItemID(in: object)
            ?? streamingItemID(in: object)
        let turnID = notificationTurnID(in: object) ?? itemID
        let initialText = CodexConversationTimeline
            .message(from: .object(item), turnID: turnID)?
            .text ?? ""

        upsertStreamingMessage(
            id: itemID,
            role: .reasoning,
            title: "Thinking",
            initialText: initialText
        )
    }

    private func applyAgentDelta(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              isSelectedThread(object),
              let delta = object["delta"]?.stringValue,
              !delta.isEmpty else {
            return
        }

        upsertStreamingMessage(
            id: streamingItemID(in: object),
            role: .assistant,
            delta: delta
        )
    }

    private func applyReasoningDelta(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              isSelectedThread(object),
              let delta = object["delta"]?.stringValue,
              !delta.isEmpty else {
            return
        }

        upsertStreamingMessage(
            id: streamingItemID(in: object),
            role: .reasoning,
            title: "Thinking",
            delta: delta
        )
    }

    private func applyReasoningPartStarted(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              isSelectedThread(object) else {
            return
        }

        let itemID = streamingItemID(in: object)
        if let index = messages.lastIndex(where: { $0.id == itemID }) {
            messages[index].role = .reasoning
            messages[index].title = "Thinking"
            messages[index].status = "running"
            if !messages[index].text.isEmpty, !messages[index].text.hasSuffix("\n") {
                messages[index].text += "\n"
            }
        } else {
            messages.append(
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

    private func markCompletedItem(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              isSelectedThread(object),
              let item = object["item"]?.objectValue else {
            return
        }

        let itemID = item["id"]?.stringValue ?? notificationItemID(in: object)
        guard let itemID,
              let index = messages.lastIndex(where: { $0.id == itemID }) else {
            return
        }

        if let completed = CodexConversationTimeline.message(
            from: .object(item),
            turnID: notificationTurnID(in: object) ?? itemID
        ) {
            messages[index].role = completed.role
            messages[index].title = completed.title
            messages[index].text = completed.text
        }

        if item["type"]?.stringValue == "reasoning" {
            messages[index].role = .reasoning
            messages[index].title = "Thinking"
        }
        messages[index].status = "completed"
    }

    private func upsertStreamingMessage(
        id: String,
        role: CodexMessageRole,
        title: String? = nil,
        initialText: String = "",
        delta: String? = nil
    ) {
        if let index = messages.lastIndex(where: { $0.id == id }) {
            messages[index].role = role
            messages[index].title = title
            messages[index].status = "running"
            if let delta {
                messages[index].text += delta
            } else if messages[index].text.isEmpty {
                messages[index].text = initialText
            }
        } else {
            messages.append(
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

    private func isSelectedThread(_ object: [String: JSONValue]) -> Bool {
        guard let selectedThreadID else {
            return false
        }

        return object["threadId"]?.stringValue == selectedThreadID
            || object["thread_id"]?.stringValue == selectedThreadID
    }

    private func streamingItemID(in object: [String: JSONValue]) -> String {
        notificationItemID(in: object)
            ?? notificationTurnID(in: object)
            ?? "stream-\(selectedThreadID ?? generateUUID().uuidString)"
    }

    private func notificationItemID(in object: [String: JSONValue]) -> String? {
        object["itemId"]?.stringValue ?? object["item_id"]?.stringValue
    }

    private func notificationTurnID(in object: [String: JSONValue]) -> String? {
        object["turnId"]?.stringValue ?? object["turn_id"]?.stringValue
    }
}
