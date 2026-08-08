import CodexConnectionKit
import Dependencies
import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class CodexMobileViewModel {
    enum ConnectionPhase: Equatable {
        case idle
        case scanning
        case connecting
        case connected(CodexServerEndpoint)
        case failed(String)

        var isConnected: Bool {
            if case .connected = self {
                return true
            }
            return false
        }
    }

    var phase: ConnectionPhase = .idle
    var endpoints: [CodexServerEndpoint] = []
    var projects: [CodexProject] = []
    var threads: [CodexThread] = []
    var conversation: CodexConversationSessionViewModel
    var models: [CodexModel] = []
    var selectedModelID: String?
    var selectedReasoning: CodexReasoningEffort = .medium
    var isRefreshing = false
    var statusMessage: String?

    private static let discoveryTimeout: TimeInterval = 4
    private static let cachedEndpointHandshakeTimeout: TimeInterval = 2
    @ObservationIgnored private let discovery: CodexServiceDiscoveryClient
    @ObservationIgnored private let endpointCache: CodexEndpointCacheClient
    @ObservationIgnored private let client: CodexServerClient
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let makeConversation: @MainActor () -> CodexConversationSessionViewModel
    @ObservationIgnored private var notificationTask: Task<Void, Never>?
    @ObservationIgnored private var connectionEventTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var activeThreadRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored private var shouldMaintainConnection = false
    @ObservationIgnored private var preferredEndpoint: CodexServerEndpoint?
    @ObservationIgnored private var backgroundedRunningThreadID: String?
    @ObservationIgnored private var backgroundedActiveTurnID: String?
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    init(
        discovery: CodexServiceDiscoveryClient? = nil,
        endpointCache: CodexEndpointCacheClient? = nil,
        client: CodexServerClient? = nil,
        conversation: CodexConversationSessionViewModel? = nil,
        sleep: (@Sendable (Duration) async -> Void)? = nil,
        uuid: (@Sendable () -> UUID)? = nil
    ) {
        @Dependency(\.codexServiceDiscovery) var defaultDiscovery
        @Dependency(\.codexEndpointCache) var defaultEndpointCache
        @Dependency(\.codexServerClient) var defaultClient
        @Dependency(\.continuousClock) var defaultClock
        @Dependency(\.uuid) var defaultUUID

        let resolvedClient = client ?? defaultClient
        let resolvedSleep = sleep ?? { duration in
            try? await defaultClock.sleep(for: duration)
        }
        let resolvedUUID = uuid ?? {
            defaultUUID()
        }
        let conversationFactory: @MainActor () -> CodexConversationSessionViewModel = {
            CodexConversationSessionViewModel(
                client: resolvedClient,
                sleep: resolvedSleep,
                uuid: resolvedUUID
            )
        }
        self.discovery = discovery ?? defaultDiscovery
        self.endpointCache = endpointCache ?? defaultEndpointCache
        self.client = resolvedClient
        self.sleep = resolvedSleep
        self.makeConversation = conversationFactory
        self.conversation = conversation ?? conversationFactory()
    }

    var visibleThreads: [CodexThread] {
        guard let selectedProjectCWD else {
            return threads
        }
        return threads.filter { $0.cwd == selectedProjectCWD }
    }

    func threads(for project: CodexProject) -> [CodexThread] {
        threads.filter { $0.cwd == project.cwd }
    }

    var selectedModel: CodexModel? {
        guard let selectedModelID else {
            return models.first(where: \.isDefault) ?? models.first
        }
        return models.first { $0.id == selectedModelID || $0.requestValue == selectedModelID }
    }

    var selectedModelRequestValue: String? {
        selectedModel?.requestValue ?? selectedModelID
    }

    var selectedProjectCWD: String? {
        get { conversation.selectedProjectCWD }
        set { conversation.selectedProjectCWD = newValue }
    }

    var selectedThreadID: String? {
        get { conversation.selectedThreadID }
        set { conversation.selectedThreadID = newValue }
    }

    var selectedThread: CodexThread? {
        get { conversation.selectedThread }
        set { conversation.selectedThread = newValue }
    }

    var messages: [CodexMessage] {
        get { conversation.messages }
        set { conversation.messages = newValue }
    }

    var composerText: String {
        get { conversation.composerText }
        set { conversation.composerText = newValue }
    }

    var isSending: Bool {
        get { conversation.isSending }
        set { conversation.isSending = newValue }
    }

    var reasoningOptions: [CodexReasoningEffort] {
        let modelOptions = selectedModel?.supportedReasoningEfforts.map(\.reasoningEffort) ?? []
        return modelOptions.isEmpty ? CodexReasoningEffort.allCases : modelOptions
    }

    var connectionTitle: String {
        switch phase {
        case .idle:
            return "Offline"
        case .scanning:
            return "Scanning"
        case .connecting:
            return "Connecting"
        case .connected(let endpoint):
            return endpoint.name
        case .failed:
            return "Offline"
        }
    }

    var connectedComputerName: String {
        guard case .connected(let endpoint) = phase else {
            return connectionTitle
        }

        return endpoint.name.removingCodexMobilePrefix
    }

    var isReconnecting: Bool {
        shouldMaintainConnection && !phase.isConnected
    }

    func bootstrap() async {
        guard !didBootstrap else {
            return
        }
        didBootstrap = true
        CodexLog.info("[viewmodel] Bootstrap started")
        startListeningForConnectionEvents()
        await scanAndConnect()
    }

    /// Connects to the bridge with a cold-launch fast path.
    ///
    /// A previously successful Bonjour hostname is tried with a short handshake timeout while
    /// Bonjour resolves the first available service in the background. If the cached endpoint is
    /// stale, discovery remains the source of truth and supplies the fallback endpoint.
    func scanAndConnect() async {
        CodexLog.info("[viewmodel] Scan and connect requested")
        startListeningForConnectionEvents()

        let cachedEndpoint = endpointCache.load()
        let firstDiscoveredEndpoint = Task<CodexServerEndpoint?, Never> { [discovery] in
            guard !Task.isCancelled else {
                return nil
            }
            return await discovery.discoverFirst(timeout: Self.discoveryTimeout)
        }

        if let cachedEndpoint {
            CodexLog.info("[viewmodel] Trying cached endpoint fast path endpoint=\(cachedEndpoint.logDescription)")
            let didConnect = await connectToEndpoint(
                cachedEndpoint,
                handshakeTimeout: Self.cachedEndpointHandshakeTimeout
            )
            if didConnect {
                endpoints = [cachedEndpoint]
                firstDiscoveredEndpoint.cancel()
                discovery.stop()
                CodexLog.info("[viewmodel] Connected using cached endpoint fast path")
                return
            }
            CodexLog.info("[viewmodel] Cached endpoint unavailable; waiting for Bonjour fallback")
        }

        phase = .scanning
        statusMessage = nil
        guard let endpoint = await firstDiscoveredEndpoint.value else {
            endpoints = []
            CodexLog.warning("[viewmodel] First endpoint discovery completed without endpoints")
            let message = "No Codex bridge found"
            phase = .failed(message)
            statusMessage = message
            return
        }

        endpoints = [endpoint]
        await connect(to: endpoint)
    }

    func scan() async {
        CodexLog.info("[viewmodel] Scanning for Codex bridge")
        phase = .scanning
        endpoints = await discovery.discover(timeout: Self.discoveryTimeout)
        CodexLog.info("[viewmodel] Scan finished endpoints=\(endpoints.count)")
        if endpoints.isEmpty {
            phase = .failed("No Codex bridge found")
        } else if !phase.isConnected {
            phase = .idle
        }
    }

    func connect(to endpoint: CodexServerEndpoint) async {
        _ = await connectToEndpoint(endpoint, handshakeTimeout: nil)
    }

    @discardableResult
    private func connectToEndpoint(
        _ endpoint: CodexServerEndpoint,
        handshakeTimeout: TimeInterval?
    ) async -> Bool {
        startListeningForConnectionEvents()
        phase = .connecting
        statusMessage = nil
        CodexLog.info("[viewmodel] Connecting endpoint=\(endpoint.logDescription)")

        do {
            try await client.connect(endpoint: endpoint, handshakeTimeout: handshakeTimeout)
            isRefreshing = true
            shouldMaintainConnection = true
            rememberSuccessfulEndpoint(endpoint)
            phase = .connected(endpoint)
            CodexLog.info("[viewmodel] Connected endpoint=\(endpoint.logDescription)")
            startListeningForServerEvents()
            await refreshServerState()
            await recoverActiveThreadAfterLifecycle(
                threadID: selectedThreadID,
                reason: "connect"
            )
            return true
        } catch {
            CodexLog.error("[viewmodel] Connect failed endpoint=\(endpoint.logDescription) error=\(CodexLog.describe(error))")
            phase = .failed(error.localizedDescription)
            statusMessage = error.localizedDescription
            scheduleReconnectIfNeeded()
            return false
        }
    }

    func disconnect() {
        CodexLog.info("[viewmodel] Disconnect requested")
        shouldMaintainConnection = false
        preferredEndpoint = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        notificationTask?.cancel()
        notificationTask = nil
        activeThreadRecoveryTask?.cancel()
        activeThreadRecoveryTask = nil
        endBackgroundTaskIfNeeded()
        Task {
            await client.disconnect()
        }
        phase = .idle
        projects = []
        threads = []
        replaceConversation(with: makeConversation())
    }

    func refreshServerState() async {
        guard phase.isConnected else {
            CodexLog.debug("[viewmodel] Skipping server refresh while disconnected")
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }
        CodexLog.debug("[viewmodel] Refreshing server state")

        do {
            async let fetchedThreads = client.listThreads(cwd: nil)
            async let fetchedModels = client.listModels(includeHidden: false)
            async let fetchedConfig = client.readConfig(cwd: selectedProjectCWD)

            let threadSnapshot = try await fetchedThreads
            threads = threadSnapshot
            projects = CodexProject.projects(from: threadSnapshot)
            models = try await fetchedModels

            let config = try await fetchedConfig
            apply(config: config)
            normalizeSelections()
            statusMessage = nil
            CodexLog.info("[viewmodel] Refreshed server state projects=\(projects.count) threads=\(threads.count) models=\(models.count)")
        } catch {
            CodexLog.error("[viewmodel] Server refresh failed error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
            if shouldMaintainConnection {
                phase = .connecting
                statusMessage = "Connection lost: \(error.localizedDescription). Reconnecting..."
                scheduleReconnectIfNeeded()
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func reconnectIfNeededAfterForeground() async {
        startListeningForConnectionEvents()
        let recoveryThreadID = consumeBackgroundedRunningThreadID() ?? selectedThreadID

        guard shouldMaintainConnection, let endpoint = preferredEndpoint else {
            CodexLog.debug("[viewmodel] Foreground reconnect skipped shouldMaintainConnection=\(shouldMaintainConnection)")
            endBackgroundTaskIfNeeded()
            return
        }

        if phase.isConnected {
            CodexLog.info("[viewmodel] Foreground refresh for connected endpoint=\(endpoint.logDescription)")
            await refreshServerState()
            await recoverActiveThreadAfterLifecycle(
                threadID: recoveryThreadID,
                reason: "foreground"
            )
            endBackgroundTaskIfNeeded()
            return
        }

        guard phase != .connecting else {
            CodexLog.debug("[viewmodel] Foreground reconnect skipped because connection is already in progress")
            endBackgroundTaskIfNeeded()
            return
        }

        CodexLog.info("[viewmodel] Foreground reconnect endpoint=\(endpoint.logDescription)")
        await reconnect(to: endpoint, recoveryThreadID: recoveryThreadID)
        endBackgroundTaskIfNeeded()
    }

    func recordPossibleLifecycleInterruption() {
        guard let selectedThreadID,
              let activeTurnID = conversation.activeTurnID else {
            return
        }

        backgroundedRunningThreadID = selectedThreadID
        backgroundedActiveTurnID = activeTurnID
        CodexLog.info("[viewmodel] Recorded running thread before lifecycle interruption threadID=\(selectedThreadID) turnID=\(activeTurnID)")
    }

    func prepareForBackground() {
        recordPossibleLifecycleInterruption()
        startBackgroundTaskIfNeeded()
    }

    func selectProject(_ cwd: String?) async {
        let session = makeConversation()
        session.prepareNewChat(in: cwd)
        replaceConversation(with: session)
        await refreshConfiguration()
    }

    func selectModel(_ model: CodexModel) async {
        selectedModelID = model.id
        selectedReasoning = model.defaultReasoningEffort
        await persistDefaults()
    }

    func selectReasoning(_ effort: CodexReasoningEffort) async {
        selectedReasoning = effort
        await persistDefaults()
    }

    func startNewChat() async {
        let session = conversation
        await session.startNewChat(
            selectedModel: { [weak self] in
                self?.selectedModelRequestValue
            },
            reasoningEffort: selectedReasoning,
            ensureConnected: { [weak self] in
                guard let self else {
                    return false
                }
                if !phase.isConnected {
                    await scanAndConnect()
                }
                return phase.isConnected
            },
            refreshConfiguration: { [weak self] in
                await self?.refreshConfiguration()
            },
            refreshThreads: { [weak self] in
                await self?.refreshThreadsOnly()
            }
        )
        guard conversation === session else {
            return
        }
        if let message = session.statusMessage {
            statusMessage = message
        }
    }

    func startNewChat(in cwd: String) async {
        prepareNewChat(in: cwd)
        await startNewChat()
    }

    func prepareNewChat(in cwd: String) {
        let session = makeConversation()
        session.prepareNewChat(in: cwd)
        replaceConversation(with: session)
    }

    func selectThread(_ thread: CodexThread) {
        let session = makeConversation()
        session.prepareExistingChat(thread)
        replaceConversation(with: session)

        session.loadExistingChat(
            model: selectedModelRequestValue,
            refreshThreads: { [weak self] in
                await self?.refreshThreadsOnly()
            },
            didLoadSession: { [weak self, weak session] configuration in
                guard let self,
                      let session,
                      conversation === session else {
                    return
                }
                apply(sessionConfiguration: configuration)
            },
            didFinish: { [weak self, weak session] in
                guard let self,
                      let session,
                      conversation === session,
                      let message = session.statusMessage else {
                    return
                }
                statusMessage = message
            }
        )
    }

    func archiveThread(_ thread: CodexThread) async {
        guard phase.isConnected else {
            statusMessage = "Connect to Codex before archiving chats."
            return
        }

        do {
            try await client.archiveThread(thread.id)
            removeThreadFromOverview(thread)
            await refreshThreadsOnly()
            statusMessage = nil
        } catch {
            CodexLog.error("[viewmodel] Archive thread failed threadID=\(thread.id) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    func deleteThread(_ thread: CodexThread) async {
        guard phase.isConnected else {
            statusMessage = "Connect to Codex before deleting chats."
            return
        }

        do {
            try await client.deleteThread(thread.id)
            removeThreadFromOverview(thread)
            await refreshThreadsOnly()
            statusMessage = nil
        } catch {
            CodexLog.error("[viewmodel] Delete thread failed threadID=\(thread.id) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    func sendComposerMessage() async {
        let session = conversation
        await session.sendComposerMessage(
            model: selectedModelRequestValue,
            reasoningEffort: selectedReasoning,
            ensureThread: { [weak self] in
                guard let self else {
                    return false
                }
                await startNewChat()
                return selectedThreadID != nil
            },
            refreshSelectedThread: { [weak session] in
                await session?.refreshSelectedThread()
            },
            refreshThreads: { [weak self] in
                await self?.refreshThreadsOnly()
            }
        )
        guard conversation === session else {
            return
        }
        if let message = session.statusMessage {
            statusMessage = message
        }
    }

    func sendNextQueuedMessageIfPossible() async {
        let session = conversation
        await session.sendNextQueuedMessageIfPossible(
            model: selectedModelRequestValue,
            reasoningEffort: selectedReasoning,
            refreshSelectedThread: { [weak session] in
                await session?.refreshSelectedThread()
            },
            refreshThreads: { [weak self] in
                await self?.refreshThreadsOnly()
            }
        )
        guard conversation === session else {
            return
        }
        if let message = session.statusMessage {
            statusMessage = message
        }
    }

    func retryFailedMessage(_ messageID: String) async {
        let session = conversation
        await session.retryFailedMessage(
            messageID,
            model: selectedModelRequestValue,
            reasoningEffort: selectedReasoning,
            refreshSelectedThread: { [weak session] in
                await session?.refreshSelectedThread()
            },
            refreshThreads: { [weak self] in
                await self?.refreshThreadsOnly()
            }
        )
        guard conversation === session else {
            return
        }
        if let message = session.statusMessage {
            statusMessage = message
        }
    }

    func steerQueuedMessage(_ message: QueuedComposerMessage) async {
        let session = conversation
        await session.steerQueuedMessage(message)
        guard conversation === session else {
            return
        }
        if let message = session.statusMessage {
            statusMessage = message
        }
    }

    func deleteQueuedMessage(_ message: QueuedComposerMessage) {
        conversation.deleteQueuedMessage(message)
    }

    private func refreshConfiguration() async {
        guard phase.isConnected else {
            return
        }

        do {
            let config = try await client.readConfig(cwd: selectedProjectCWD)
            apply(config: config)
        } catch {
            CodexLog.error("[viewmodel] Refresh configuration failed cwd=\(selectedProjectCWD ?? "nil") error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    private func refreshThreadsOnly() async {
        guard phase.isConnected else {
            return
        }

        do {
            let threadSnapshot = try await client.listThreads(cwd: nil)
            threads = threadSnapshot
            projects = CodexProject.projects(from: threadSnapshot)
        } catch {
            CodexLog.error("[viewmodel] Refresh threads failed error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    private func refreshSelectedThread() async {
        let session = conversation
        await session.refreshSelectedThread()
        guard conversation === session else {
            return
        }
        if let message = session.statusMessage {
            statusMessage = message
        }
    }

    private func persistDefaults() async {
        guard phase.isConnected else {
            return
        }

        do {
            try await client.setDefaults(
                model: selectedModelRequestValue,
                reasoningEffort: selectedReasoning
            )
        } catch {
            CodexLog.error("[viewmodel] Persist defaults failed model=\(selectedModelRequestValue ?? "nil") reasoning=\(selectedReasoning.rawValue) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    private func apply(config: CodexConfigSnapshot) {
        if let configuredModel = config.model,
           let matchingModel = models.first(where: { $0.requestValue == configuredModel || $0.id == configuredModel }) {
            selectedModelID = matchingModel.id
        } else if selectedModelID == nil {
            selectedModelID = models.first(where: \.isDefault)?.id ?? models.first?.id
        }

        if let effort = config.reasoningEffort {
            selectedReasoning = effort
        } else if let defaultEffort = selectedModel?.defaultReasoningEffort {
            selectedReasoning = defaultEffort
        }
    }

    private func apply(sessionConfiguration: CodexSessionConfiguration) {
        selectedModelID = models.first {
            $0.requestValue == sessionConfiguration.model || $0.id == sessionConfiguration.model
        }?.id ?? selectedModelID

        if let effort = sessionConfiguration.reasoningEffort {
            selectedReasoning = effort
        }
    }

    /// Installs a new conversation lifetime and deterministically retires the previous one.
    ///
    /// A session owns navigation-scoped work such as `thread/read`. Explicit cancellation prevents
    /// stale work from continuing while the old instance is still retained by an RPC. Its `deinit`
    /// performs the same cancellation as a final safety net.
    private func replaceConversation(with replacement: CodexConversationSessionViewModel) {
        guard conversation !== replacement else {
            return
        }
        conversation.cancelInFlightWork()
        conversation = replacement
    }

    private func normalizeSelections() {
        if let selectedProjectCWD,
           !projects.contains(where: { $0.cwd == selectedProjectCWD }) {
            self.selectedProjectCWD = nil
        }

        if let selectedThreadID,
           !threads.contains(where: { $0.id == selectedThreadID }) {
            replaceConversation(with: makeConversation())
        }
    }

    private func removeThreadFromOverview(_ thread: CodexThread) {
        threads.removeAll { $0.id == thread.id }
        projects = CodexProject.projects(from: threads)

        if selectedThreadID == thread.id {
            replaceConversation(with: makeConversation())
        }
    }

    private func startListeningForServerEvents() {
        notificationTask?.cancel()
        CodexLog.debug("[viewmodel] Starting server notification listener")
        notificationTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            for await notification in client.notifications() {
                await handle(notification)
            }
            CodexLog.debug("[viewmodel] Server notification listener ended")
        }
    }

    private func startListeningForConnectionEvents() {
        guard connectionEventTask == nil else {
            return
        }

        CodexLog.debug("[viewmodel] Starting connection event listener")
        connectionEventTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            for await event in client.connectionEvents() {
                await handle(event)
            }
            CodexLog.debug("[viewmodel] Connection event listener ended")
        }
    }

    private func handle(_ event: CodexConnectionEvent) async {
        switch event {
        case .connected(let endpoint):
            CodexLog.debug("[viewmodel] Connection event connected endpoint=\(endpoint.logDescription)")
        case .disconnected(let endpoint, let reason):
            CodexLog.warning("[viewmodel] Connection event disconnected endpoint=\(endpoint.logDescription) reason=\(reason ?? "nil")")
            guard shouldMaintainConnection,
                  preferredEndpoint?.id == endpoint.id,
                  phase != .connecting else {
                CodexLog.debug("[viewmodel] Ignoring disconnect event shouldMaintainConnection=\(shouldMaintainConnection) preferred=\(preferredEndpoint?.id ?? "nil") phase=\(phase.logDescription)")
                return
            }

            notificationTask?.cancel()
            notificationTask = nil
            phase = .connecting
            if let reason, !reason.isEmpty {
                statusMessage = "Connection lost: \(reason). Reconnecting..."
            } else {
                statusMessage = "Connection lost. Reconnecting..."
            }
            scheduleReconnectIfNeeded()
        }
    }

    private func scheduleReconnectIfNeeded() {
        guard shouldMaintainConnection,
              preferredEndpoint != nil,
              reconnectTask == nil else {
            CodexLog.debug("[viewmodel] Reconnect not scheduled shouldMaintainConnection=\(shouldMaintainConnection) preferred=\(preferredEndpoint?.id ?? "nil") hasTask=\(reconnectTask != nil)")
            return
        }

        CodexLog.info("[viewmodel] Scheduling reconnect loop endpoint=\(preferredEndpoint?.logDescription ?? "nil")")
        reconnectTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            while !Task.isCancelled,
                  shouldMaintainConnection,
                  let endpoint = preferredEndpoint,
                  !phase.isConnected {
                await sleep(.seconds(2))
                guard !Task.isCancelled,
                      shouldMaintainConnection,
                      !phase.isConnected else {
                    break
                }
                CodexLog.info("[viewmodel] Reconnect attempt endpoint=\(endpoint.logDescription)")
                await reconnect(to: endpoint)
            }

            CodexLog.debug("[viewmodel] Reconnect loop ended")
            reconnectTask = nil
        }
    }

    private func reconnect(to endpoint: CodexServerEndpoint, recoveryThreadID: String? = nil) async {
        guard shouldMaintainConnection else {
            CodexLog.debug("[viewmodel] Reconnect skipped because connection maintenance is disabled")
            return
        }

        phase = .connecting
        statusMessage = "Reconnecting..."
        CodexLog.info("[viewmodel] Reconnecting endpoint=\(endpoint.logDescription)")

        do {
            try await client.connect(endpoint: endpoint, handshakeTimeout: nil)
            rememberSuccessfulEndpoint(endpoint)
            phase = .connected(endpoint)
            statusMessage = nil
            CodexLog.info("[viewmodel] Reconnected endpoint=\(endpoint.logDescription)")
            startListeningForServerEvents()
            await refreshServerState()
            await recoverActiveThreadAfterLifecycle(
                threadID: recoveryThreadID ?? selectedThreadID,
                reason: "reconnect"
            )
        } catch {
            CodexLog.error("[viewmodel] Reconnect failed endpoint=\(endpoint.logDescription) error=\(CodexLog.describe(error))")
            phase = .connecting
            statusMessage = "Connection lost: \(error.localizedDescription). Reconnecting..."
            scheduleReconnectIfNeeded()
        }
    }

    private func rememberSuccessfulEndpoint(_ endpoint: CodexServerEndpoint) {
        preferredEndpoint = endpoint
        endpointCache.save(endpoint)
        CodexLog.debug("[viewmodel] Remembered successful endpoint=\(endpoint.logDescription)")
    }

    private func consumeBackgroundedRunningThreadID() -> String? {
        defer {
            backgroundedRunningThreadID = nil
            backgroundedActiveTurnID = nil
        }
        return backgroundedRunningThreadID
    }

    private func recoverActiveThreadAfterLifecycle(threadID: String?, reason: String) async {
        guard let threadID else {
            return
        }

        if let activeThreadRecoveryTask {
            CodexLog.debug("[viewmodel] Awaiting existing active-thread recovery reason=\(reason) threadID=\(threadID)")
            await activeThreadRecoveryTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            await performActiveThreadRecovery(threadID: threadID, reason: reason)
        }
        activeThreadRecoveryTask = task
        await task.value
        activeThreadRecoveryTask = nil
    }

    private func performActiveThreadRecovery(threadID: String, reason: String) async {
        guard phase.isConnected else {
            CodexLog.debug("[viewmodel] Skipping active-thread recovery while disconnected reason=\(reason) threadID=\(threadID)")
            return
        }

        CodexLog.info("[viewmodel] Recovering active thread reason=\(reason) threadID=\(threadID)")
        await refreshThreadAuthoritatively(threadID)

        guard selectedThreadID == threadID else {
            return
        }

        guard conversation.activeTurnID != nil else {
            await sendNextQueuedMessageIfPossible()
            return
        }

        for _ in 0..<15 {
            await sleep(.seconds(2))
            guard !Task.isCancelled,
                  phase.isConnected,
                  selectedThreadID == threadID,
                  conversation.activeTurnID != nil else {
                break
            }
            await refreshThreadAuthoritatively(threadID)
        }

        await sendNextQueuedMessageIfPossible()
    }

    private func refreshThreadAuthoritatively(_ threadID: String) async {
        do {
            let thread = try await client.readThread(threadID)
            upsertThreadInOverview(thread)
            if selectedThreadID == threadID {
                conversation.applyAuthoritativeThread(thread)
            }
            statusMessage = nil
        } catch {
            CodexLog.error("[viewmodel] Authoritative thread refresh failed threadID=\(threadID) error=\(CodexLog.describe(error))")
            statusMessage = error.localizedDescription
        }
    }

    private func upsertThreadInOverview(_ thread: CodexThread) {
        if let index = threads.firstIndex(where: { $0.id == thread.id }) {
            threads[index] = thread
        } else {
            threads.append(thread)
        }
        projects = CodexProject.projects(from: threads)
    }

    private func startBackgroundTaskIfNeeded() {
        guard conversation.activeTurnID != nil,
              backgroundTaskID == .invalid else {
            return
        }

        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "CodexRunGrace") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundTaskIfNeeded()
            }
        }
        CodexLog.info("[viewmodel] Started background task for active turn")
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else {
            return
        }

        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
        CodexLog.debug("[viewmodel] Ended background task")
    }

    private func handle(_ notification: CodexServerNotification) async {
        let session = conversation
        session.handle(notification)

        switch notification.method {
        case "item/completed":
            await session.refreshSelectedThread()
            await refreshThreadsOnly()
        case "turn/completed":
            await session.refreshSelectedThread()
            await refreshThreadsOnly()
            guard conversation === session else {
                return
            }
            await sendNextQueuedMessageIfPossible()
        case "thread/name/updated", "thread/tokenUsage/updated":
            await session.refreshSelectedThread()
            await refreshThreadsOnly()
        case "thread/started", "thread/archived", "thread/unarchived":
            await refreshThreadsOnly()
        case "error":
            let message = notification.params?.objectValue?["error"]?.objectValue?["message"]?.stringValue
                ?? "Codex server reported an error."
            CodexLog.error("[viewmodel] Server error notification message=\(message)")
            statusMessage = message
        default:
            break
        }
    }
}

enum ProjectPresentation {
    static func displayName(for cwd: String) -> String {
        let lastComponent = URL(fileURLWithPath: cwd).lastPathComponent
        return lastComponent.isEmpty ? cwd : lastComponent
    }

    static func parentPath(for cwd: String) -> String {
        let url = URL(fileURLWithPath: cwd)
        let parent = url.deletingLastPathComponent().path
        return parent == "/" ? cwd : parent
    }
}

private extension CodexMobileViewModel.ConnectionPhase {
    var logDescription: String {
        switch self {
        case .idle:
            return "idle"
        case .scanning:
            return "scanning"
        case .connecting:
            return "connecting"
        case .connected(let endpoint):
            return "connected(\(endpoint.logDescription))"
        case .failed(let message):
            return "failed(\(message))"
        }
    }
}

private extension String {
    var removingCodexMobilePrefix: String {
        let prefix = "codexmobile-"
        guard lowercased().hasPrefix(prefix) else {
            return self
        }
        return String(dropFirst(prefix.count))
    }
}
