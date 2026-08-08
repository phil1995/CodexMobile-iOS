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
final class CodexConversationSessionViewModel {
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
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadOperationID: Int?
    @ObservationIgnored private var loadGeneration = 0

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

    deinit {
        loadTask?.cancel()
    }

    /// Cancels work whose result is meaningful only while this conversation is selected.
    ///
    /// The owner calls this before replacing the session. `deinit` repeats the cancellation as a
    /// safety net, while the explicit call makes cancellation deterministic even if an RPC keeps the
    /// old session alive briefly.
    func cancelInFlightWork() {
        loadTask?.cancel()
        loadTask = nil
        loadOperationID = nil
        isLoadingThread = false
    }

    func prepareNewChat(in cwd: String?) {
        cancelInFlightWork()
        selectedProjectCWD = cwd
        selectedThreadID = nil
        selectedThread = nil
        reduceTimeline(.cleared)
        queuedComposerMessages = []
        statusMessage = nil
    }

    func prepareExistingChat(_ thread: CodexThread) {
        cancelInFlightWork()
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
        refreshThreads: @escaping @MainActor () async -> Void,
        didLoadSession: @escaping @MainActor (CodexSessionConfiguration) -> Void,
        didFinish: @escaping @MainActor () -> Void
    ) {
        guard let threadID = selectedThreadID else {
            return
        }

        cancelInFlightWork()
        isLoadingThread = true
        loadGeneration += 1
        let operationID = loadGeneration
        let cwd = selectedProjectCWD
        let client = client
        loadOperationID = operationID

        loadTask = Task { @MainActor [weak self] in
            defer {
                self?.finishLoad(operationID: operationID)
                didFinish()
            }

            do {
                let loaded = try await client.readThread(threadID)
                guard !Task.isCancelled else {
                    return
                }
                self?.applyLoadedThread(loaded, expectedThreadID: threadID)
            } catch is CancellationError {
                return
            } catch {
                CodexLog.error("[conversation] Read thread failed threadID=\(threadID) error=\(CodexLog.describe(error))")
                self?.recordLoadError(error, expectedThreadID: threadID)
            }

            guard !Task.isCancelled else {
                return
            }

            do {
                let session = try await client.resumeThread(threadID, cwd, model)
                guard !Task.isCancelled else {
                    return
                }
                await refreshThreads()
                guard !Task.isCancelled else {
                    return
                }
                didLoadSession(session)
            } catch is CancellationError {
                return
            } catch {
                CodexLog.error("[conversation] Resume thread failed threadID=\(threadID) error=\(CodexLog.describe(error))")
                self?.recordLoadError(error, expectedThreadID: threadID)
            }
        }
    }

    func sendComposerMessage(
        model: String?,
        reasoningEffort: CodexReasoningEffort?,
        ensureThread: @MainActor () async -> Bool,
        refreshSelectedThread: @MainActor () async -> Void,
        refreshThreads: @MainActor () async -> Void
    ) async {
        let draft = composerText
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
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

        let retryMessageID = messages.last(where: {
            $0.role == .user
                && $0.deliveryState == .failed
                && $0.text == text
        })?.id
        _ = await startTurnText(
            text,
            localMessageID: retryMessageID ?? "local-\(generateUUID().uuidString)",
            threadID: threadID,
            model: model,
            reasoningEffort: reasoningEffort,
            failedDraftToRestore: draft,
            keepFailedMessage: true,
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
            localMessageID: "local-\(generateUUID().uuidString)",
            threadID: threadID,
            model: model,
            reasoningEffort: reasoningEffort,
            failedDraftToRestore: nil,
            keepFailedMessage: false,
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

    func retryFailedMessage(
        _ messageID: String,
        model: String?,
        reasoningEffort: CodexReasoningEffort?,
        refreshSelectedThread: @MainActor () async -> Void,
        refreshThreads: @MainActor () async -> Void
    ) async {
        guard !isSending,
              activeTurnID == nil,
              let threadID = selectedThreadID,
              let message = messages.last(where: {
                  $0.id == messageID && $0.deliveryState == .failed
              }) else {
            return
        }

        let draftToRestore: String?
        if composerText.trimmingCharacters(in: .whitespacesAndNewlines) == message.text {
            draftToRestore = composerText
            composerText = ""
        } else {
            draftToRestore = nil
        }

        _ = await startTurnText(
            message.text,
            localMessageID: message.id,
            threadID: threadID,
            model: model,
            reasoningEffort: reasoningEffort,
            failedDraftToRestore: draftToRestore,
            keepFailedMessage: true,
            refreshSelectedThread: refreshSelectedThread,
            refreshThreads: refreshThreads
        )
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

    private func applyLoadedThread(_ thread: CodexThread, expectedThreadID: String) {
        guard selectedThreadID == expectedThreadID,
              thread.id == expectedThreadID else {
            return
        }

        selectedThread = thread
        reduceTimeline(.loadedThread(thread))
    }

    private func recordLoadError(_ error: Error, expectedThreadID: String) {
        guard selectedThreadID == expectedThreadID else {
            return
        }
        statusMessage = error.localizedDescription
    }

    private func finishLoad(operationID: Int) {
        guard loadOperationID == operationID else {
            return
        }
        loadTask = nil
        loadOperationID = nil
        isLoadingThread = false
    }

    private func startTurnText(
        _ text: String,
        localMessageID: String,
        threadID: String,
        model: String?,
        reasoningEffort: CodexReasoningEffort?,
        failedDraftToRestore: String?,
        keepFailedMessage: Bool,
        refreshSelectedThread: @MainActor () async -> Void,
        refreshThreads: @MainActor () async -> Void
    ) async -> Bool {
        isSending = true
        statusMessage = nil
        reduceTimeline(
            .localUserMessage(
                id: localMessageID,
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
            reduceTimeline(.localMessageDeliveryUpdated(id: localMessageID, state: nil))
            activeTurnID = turn.id
            await sleep(.milliseconds(800))
            await refreshSelectedThread()
            await refreshThreads()
            isSending = false
            return true
        } catch {
            CodexLog.error("[conversation] Start turn failed threadID=\(threadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
            if keepFailedMessage {
                reduceTimeline(.localMessageDeliveryUpdated(id: localMessageID, state: .failed))
            } else {
                reduceTimeline(.localMessageRemoved(id: localMessageID))
            }
            if let failedDraftToRestore,
               composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                composerText = failedDraftToRestore
            }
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
        let localMessageID = "local-\(generateUUID().uuidString)"
        reduceTimeline(
            .localSteerMessage(
                id: localMessageID,
                text: text
            )
        )

        do {
            activeTurnID = try await client.steerTurn(
                threadID,
                expectedTurnID,
                text
            )
            reduceTimeline(.localMessageDeliveryUpdated(id: localMessageID, state: nil))
            isSending = false
            return true
        } catch {
            CodexLog.error("[conversation] Steer turn failed threadID=\(threadID) expectedTurnID=\(expectedTurnID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
            reduceTimeline(.localMessageRemoved(id: localMessageID))
            isSending = false
            return false
        }
    }

    private func reduceTimeline(_ event: CodexTimelineEvent) {
        CodexTimelineReducer.reduce(&timelineState, event: event)
    }
}
