import CodexConnectionKit
import Dependencies
import Foundation
import Observation

@MainActor
@Observable
final class CodexConversationViewModel {
    var selectedProjectCWD: String?
    var selectedThreadID: String?
    var selectedThread: CodexThread?
    var messages: [CodexMessage] = []
    var composerText = ""
    var isCreatingThread = false
    var isLoadingThread = false
    var isSending = false
    var statusMessage: String?

    @ObservationIgnored @Dependency(\.codexServerClient) private var client
    @ObservationIgnored @Dependency(\.continuousClock) private var clock
    @ObservationIgnored @Dependency(\.uuid) private var uuid

    func prepareNewChat(in cwd: String?) {
        selectedProjectCWD = cwd
        selectedThreadID = nil
        selectedThread = nil
        messages = []
        statusMessage = nil
    }

    func prepareExistingChat(_ thread: CodexThread) {
        selectedProjectCWD = thread.cwd
        selectedThreadID = thread.id
        selectedThread = thread
        messages = CodexConversationTimeline.messages(from: thread)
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

        if selectedThreadID == nil {
            guard await ensureThread() else {
                return
            }
        }
        guard let threadID = selectedThreadID else {
            return
        }

        composerText = ""
        isSending = true
        messages.append(
            CodexMessage(
                id: "local-\(uuid().uuidString)",
                role: .user,
                text: text
            )
        )

        do {
            _ = try await client.startTurn(
                threadID,
                text,
                selectedProjectCWD,
                model,
                reasoningEffort
            )
            try? await clock.sleep(for: .milliseconds(800))
            await refreshSelectedThread()
            await refreshThreads()
        } catch {
            CodexLog.error("[conversation] Start turn failed threadID=\(threadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }

        isSending = false
    }

    func refreshSelectedThread() async {
        guard let selectedThreadID else {
            return
        }

        do {
            let thread = try await client.readThread(selectedThreadID)
            selectedThread = thread
            messages = CodexConversationTimeline.messages(from: thread)
        } catch {
            CodexLog.error("[conversation] Refresh selected thread failed threadID=\(selectedThreadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    func handle(_ notification: CodexServerNotification) {
        switch notification.method {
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
            ?? "stream-\(selectedThreadID ?? uuid().uuidString)"
    }

    private func notificationItemID(in object: [String: JSONValue]) -> String? {
        object["itemId"]?.stringValue ?? object["item_id"]?.stringValue
    }

    private func notificationTurnID(in object: [String: JSONValue]) -> String? {
        object["turnId"]?.stringValue ?? object["turn_id"]?.stringValue
    }
}
