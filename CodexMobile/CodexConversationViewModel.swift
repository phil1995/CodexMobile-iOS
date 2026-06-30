import CodexConnectionKit
import Dependencies
import Foundation
import Observation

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
    var timelineState = CodexTimelineState()
    var messages: [CodexMessage] {
        get { timelineState.messages }
        set { timelineState.messages = newValue }
    }
    var composerText = ""
    var activeTurnID: String? {
        get { timelineState.activeTurnID }
        set { timelineState.activeTurnID = newValue }
    }
    var queuedComposerMessages: [QueuedComposerMessage] = []
    var isCreatingThread = false
    var isLoadingThread = false
    var isSending = false
    var statusMessage: String?

    var isTurnActive: Bool {
        activeTurnID != nil
    }

    var activity: CodexThreadActivity {
        timelineState.activity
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
        reduceTimeline(.cleared)
        queuedComposerMessages = []
        statusMessage = nil
    }

    func prepareExistingChat(_ thread: CodexThread) {
        selectedProjectCWD = thread.cwd
        selectedThreadID = thread.id
        selectedThread = thread
        reduceTimeline(.loadedThread(thread))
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
            reduceTimeline(.loadedThread(session.thread))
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
            reduceTimeline(.loadedThread(loaded))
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
        if activeTurnID != nil {
            queuedComposerMessages.append(
                QueuedComposerMessage(
                    id: "queued-\(generateUUID().uuidString)",
                    text: text
                )
            )
            return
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
            applyAuthoritativeThread(thread)
        } catch {
            CodexLog.error("[conversation] Refresh selected thread failed threadID=\(selectedThreadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    func applyAuthoritativeThread(_ thread: CodexThread) {
        guard selectedThreadID == thread.id else {
            return
        }

        selectedThread = thread
        reduceTimeline(.loadedThread(thread))
    }

    func handle(_ notification: CodexServerNotification) {
        reduceTimeline(.serverNotification(notification, selectedThreadID: selectedThreadID))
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
        reduceTimeline(
            .localUserMessage(
                id: "local-\(generateUUID().uuidString)",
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
        reduceTimeline(
            .localSteerMessage(
                id: "local-\(generateUUID().uuidString)",
                text: text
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

    private func reduceTimeline(_ event: CodexTimelineEvent) {
        CodexTimelineReducer.reduce(&timelineState, event: event)
    }
}
