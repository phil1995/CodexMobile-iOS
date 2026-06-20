import CodexConnectionKit
import Dependencies
import Foundation
import Observation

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
    var selectedProjectCWD: String?
    var selectedThreadID: String?
    var selectedThread: CodexThread?
    var messages: [CodexMessage] = []
    var models: [CodexModel] = []
    var selectedModelID: String?
    var selectedReasoning: CodexReasoningEffort = .medium
    var composerText = ""
    var isRefreshing = false
    var isSending = false
    var statusMessage: String?

    @ObservationIgnored @Dependency(\.codexServiceDiscovery) private var discovery
    @ObservationIgnored @Dependency(\.codexServerClient) private var client
    @ObservationIgnored @Dependency(\.continuousClock) private var clock
    @ObservationIgnored @Dependency(\.uuid) private var uuid
    @ObservationIgnored private var notificationTask: Task<Void, Never>?
    @ObservationIgnored private var connectionEventTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored private var shouldMaintainConnection = false
    @ObservationIgnored private var preferredEndpoint: CodexServerEndpoint?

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
        startListeningForConnectionEvents()
        await scanAndConnect()
    }

    func scanAndConnect() async {
        await scan()
        guard let endpoint = endpoints.first else {
            phase = .failed("No Codex bridge found")
            return
        }
        await connect(to: endpoint)
    }

    func scan() async {
        phase = .scanning
        endpoints = await discovery.discover(timeout: 4)
        if endpoints.isEmpty {
            phase = .failed("No Codex bridge found")
        } else if !phase.isConnected {
            phase = .idle
        }
    }

    func connect(to endpoint: CodexServerEndpoint) async {
        startListeningForConnectionEvents()
        phase = .connecting
        statusMessage = nil

        do {
            try await client.connect(endpoint: endpoint)
            isRefreshing = true
            shouldMaintainConnection = true
            preferredEndpoint = endpoint
            phase = .connected(endpoint)
            startListeningForServerEvents()
            await refreshServerState()
        } catch {
            phase = .failed(error.localizedDescription)
            statusMessage = error.localizedDescription
            scheduleReconnectIfNeeded()
        }
    }

    func disconnect() {
        shouldMaintainConnection = false
        preferredEndpoint = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        notificationTask?.cancel()
        notificationTask = nil
        Task {
            await client.disconnect()
        }
        phase = .idle
        projects = []
        threads = []
        selectedThreadID = nil
        selectedThread = nil
        messages = []
    }

    func refreshServerState() async {
        guard phase.isConnected else {
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }

        do {
            async let fetchedThreads = client.listThreads(cwd: nil)
            async let fetchedProjects = client.listProjects()
            async let fetchedModels = client.listModels(includeHidden: false)
            async let fetchedConfig = client.readConfig(cwd: selectedProjectCWD)

            threads = try await fetchedThreads
            projects = try await fetchedProjects
            models = try await fetchedModels

            let config = try await fetchedConfig
            apply(config: config)
            normalizeSelections()
            statusMessage = nil
        } catch {
            statusMessage = error.localizedDescription
            if shouldMaintainConnection {
                phase = .connecting
                statusMessage = "Connection lost. Reconnecting..."
                scheduleReconnectIfNeeded()
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func reconnectIfNeededAfterForeground() async {
        startListeningForConnectionEvents()

        guard shouldMaintainConnection, let endpoint = preferredEndpoint else {
            return
        }

        if phase.isConnected {
            await refreshServerState()
            return
        }

        guard phase != .connecting else {
            return
        }

        await reconnect(to: endpoint)
    }

    func selectProject(_ cwd: String?) async {
        selectedProjectCWD = cwd
        selectedThreadID = nil
        selectedThread = nil
        messages = []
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
        if !phase.isConnected {
            await scanAndConnect()
            guard phase.isConnected else {
                return
            }
        }

        do {
            let session = try await client.startThread(
                cwd: selectedProjectCWD,
                model: selectedModelRequestValue,
                reasoningEffort: selectedReasoning
            )
            selectedThreadID = session.thread.id
            selectedThread = session.thread
            messages = CodexConversationTimeline.messages(from: session.thread)
            await refreshThreadsOnly()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func startNewChat(in cwd: String) async {
        selectedProjectCWD = cwd
        selectedThreadID = nil
        selectedThread = nil
        messages = []
        await refreshConfiguration()
        await startNewChat()
    }

    func selectThread(_ thread: CodexThread) async {
        selectedProjectCWD = thread.cwd
        selectedThreadID = thread.id
        selectedThread = thread
        messages = CodexConversationTimeline.messages(from: thread)

        do {
            let loaded = try await client.readThread(threadID: thread.id)
            selectedThread = loaded
            messages = CodexConversationTimeline.messages(from: loaded)
        } catch {
            statusMessage = error.localizedDescription
        }

        do {
            let session = try await client.resumeThread(
                threadID: thread.id,
                cwd: selectedProjectCWD,
                model: selectedModelRequestValue
            )
            selectedModelID = models.first { $0.requestValue == session.model || $0.id == session.model }?.id
                ?? selectedModelID
            if let effort = session.reasoningEffort {
                selectedReasoning = effort
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func sendComposerMessage() async {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else {
            return
        }

        if selectedThreadID == nil {
            await startNewChat()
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
                threadID: threadID,
                text: text,
                cwd: selectedProjectCWD,
                model: selectedModelRequestValue,
                reasoningEffort: selectedReasoning
            )
            try? await clock.sleep(for: .milliseconds(800))
            await refreshSelectedThread()
            await refreshThreadsOnly()
        } catch {
            statusMessage = error.localizedDescription
        }

        isSending = false
    }

    private func refreshConfiguration() async {
        guard phase.isConnected else {
            return
        }

        do {
            let config = try await client.readConfig(cwd: selectedProjectCWD)
            apply(config: config)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func refreshThreadsOnly() async {
        guard phase.isConnected else {
            return
        }

        do {
            async let fetchedThreads = client.listThreads(cwd: nil)
            async let fetchedProjects = client.listProjects()
            threads = try await fetchedThreads
            projects = try await fetchedProjects
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func refreshSelectedThread() async {
        guard let selectedThreadID else {
            return
        }

        do {
            let thread = try await client.readThread(threadID: selectedThreadID)
            selectedThread = thread
            messages = CodexConversationTimeline.messages(from: thread)
        } catch {
            statusMessage = error.localizedDescription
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

    private func normalizeSelections() {
        if let selectedProjectCWD,
           !projects.contains(where: { $0.cwd == selectedProjectCWD }) {
            self.selectedProjectCWD = nil
        }

        if let selectedThreadID,
           !threads.contains(where: { $0.id == selectedThreadID }) {
            self.selectedThreadID = nil
            selectedThread = nil
            messages = []
        }
    }

    private func startListeningForServerEvents() {
        notificationTask?.cancel()
        notificationTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            for await notification in client.notifications() {
                await handle(notification)
            }
        }
    }

    private func startListeningForConnectionEvents() {
        guard connectionEventTask == nil else {
            return
        }

        connectionEventTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            for await event in client.connectionEvents() {
                await handle(event)
            }
        }
    }

    private func handle(_ event: CodexConnectionEvent) async {
        switch event {
        case .connected:
            break
        case .disconnected(let endpoint, _):
            guard shouldMaintainConnection,
                  preferredEndpoint?.id == endpoint.id,
                  phase != .connecting else {
                return
            }

            notificationTask?.cancel()
            notificationTask = nil
            phase = .connecting
            statusMessage = "Connection lost. Reconnecting..."
            scheduleReconnectIfNeeded()
        }
    }

    private func scheduleReconnectIfNeeded() {
        guard shouldMaintainConnection,
              preferredEndpoint != nil,
              reconnectTask == nil else {
            return
        }

        reconnectTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            while !Task.isCancelled,
                  shouldMaintainConnection,
                  let endpoint = preferredEndpoint,
                  !phase.isConnected {
                try? await clock.sleep(for: .seconds(2))
                guard !Task.isCancelled,
                      shouldMaintainConnection,
                      !phase.isConnected else {
                    break
                }
                await reconnect(to: endpoint)
            }

            reconnectTask = nil
        }
    }

    private func reconnect(to endpoint: CodexServerEndpoint) async {
        guard shouldMaintainConnection else {
            return
        }

        phase = .connecting
        statusMessage = "Reconnecting..."

        do {
            try await client.connect(endpoint: endpoint)
            phase = .connected(endpoint)
            statusMessage = nil
            startListeningForServerEvents()
            await refreshServerState()
        } catch {
            phase = .connecting
            statusMessage = "Connection lost. Reconnecting..."
            scheduleReconnectIfNeeded()
        }
    }

    private func handle(_ notification: CodexServerNotification) async {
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
            await refreshSelectedThread()
            await refreshThreadsOnly()
        case "turn/completed", "thread/name/updated", "thread/tokenUsage/updated":
            await refreshSelectedThread()
            await refreshThreadsOnly()
        case "thread/started", "thread/archived", "thread/unarchived":
            await refreshThreadsOnly()
        case "error":
            statusMessage = notification.params?.objectValue?["error"]?.objectValue?["message"]?.stringValue
                ?? "Codex server reported an error."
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

private extension String {
    var removingCodexMobilePrefix: String {
        let prefix = "codexmobile-"
        guard lowercased().hasPrefix(prefix) else {
            return self
        }
        return String(dropFirst(prefix.count))
    }
}
