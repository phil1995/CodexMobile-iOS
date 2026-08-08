import CodexConnectionKit
import SwiftUI

struct ThreadConversationView: View {
    @Bindable var model: CodexMobileViewModel
    @Bindable var conversation: CodexConversationSessionViewModel

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            MessageList(
                messages: conversation.messages,
                activity: conversation.activity,
                canRetryFailedMessages: !conversation.isSending && !conversation.isTurnActive,
                retryFailedMessage: { messageID in
                    Task { await model.retryFailedMessage(messageID) }
                }
            )
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ConversationNavigationToolbar(
                title: chatTitle,
                subtitle: projectTitle
            )
        }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 8) {
                if model.isReconnecting {
                    ReconnectingToast()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if let statusMessage = conversation.statusMessage {
                    ConversationErrorToast(message: statusMessage)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                ComposerBar(model: model, conversation: conversation) {
                    await model.sendComposerMessage()
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .animation(.snappy(duration: 0.22), value: model.isReconnecting)
        }
    }

    private var chatTitle: String? {
        guard let preview = conversation.selectedThread?.preview, !preview.isEmpty else {
            return nil
        }

        return preview
    }

    private var projectTitle: String? {
        if let cwd = conversation.selectedThread?.cwd, !cwd.isEmpty {
            return ProjectPresentation.displayName(for: cwd)
        }

        if let cwd = conversation.selectedProjectCWD, !cwd.isEmpty {
            return ProjectPresentation.displayName(for: cwd)
        }

        return nil
    }
}

private struct ConversationNavigationToolbar: ToolbarContent {
    let title: String?
    let subtitle: String?

    var body: some ToolbarContent {
        if let title, !title.isEmpty {
            ToolbarItem(placement: .title) {
                Text(verbatim: title)
                    .lineLimit(1)
            }
        }

        if let subtitle, !subtitle.isEmpty {
            ToolbarItem(placement: .subtitle) {
                Text(verbatim: subtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct ReconnectingToast: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)

            Text("Reconnecting to Codex")
                .font(.callout.weight(.medium))
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct ConversationErrorToast: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)

            Text(message)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Conversation error: \(message)")
    }
}

private struct MessageList: View {
    let messages: [CodexMessage]
    let activity: CodexThreadActivity
    let canRetryFailedMessages: Bool
    let retryFailedMessage: (String) -> Void

    private let activityIndicatorID = "thread-activity-indicator"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(messages) { message in
                        MessageBubble(
                            message: message,
                            isRetryEnabled: canRetryFailedMessages,
                            retry: message.deliveryState == .failed ? {
                                retryFailedMessage(message.id)
                            } : nil
                        )
                            .id(message.id)
                    }

                    if activity.isActive {
                        ThreadActivityIndicator(activity: activity)
                            .id(activityIndicatorID)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal)
                .padding(.top, 14)
                .padding(.bottom, 112)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                guard let id = messages.last?.id else {
                    return
                }
                proxy.scrollTo(id, anchor: .bottom)
            }
            .onChange(of: messages.last?.id) { _, id in
                guard let id else {
                    return
                }
                scroll(proxy, to: id)
            }
            .onChange(of: activity) { _, activity in
                guard activity.isActive else {
                    return
                }
                scroll(proxy, to: activityIndicatorID)
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: String) {
        withAnimation(.snappy(duration: 0.25)) {
            proxy.scrollTo(id, anchor: .bottom)
        }
    }
}

private struct ThreadActivityIndicator: View {
    let activity: CodexThreadActivity

    var body: some View {
        HStack {
            Spacer(minLength: 48)

            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.mini)

                Text(activity.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.tertiarySystemFill), in: Capsule())
            .glassEffect(.regular, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(activity.title)

            Spacer(minLength: 48)
        }
    }
}

private struct ComposerBar: View {
    @Bindable var model: CodexMobileViewModel
    @Bindable var conversation: CodexConversationSessionViewModel
    let sendMessage: @MainActor () async -> Void

    var body: some View {
        VStack(spacing: 6) {
            if !conversation.queuedComposerMessages.isEmpty {
                GlassPanel {
                    QueuedComposerMessagesView(
                        messages: conversation.queuedComposerMessages,
                        isTurnActive: conversation.isTurnActive,
                        onSteer: { message in
                            Task { await model.steerQueuedMessage(message) }
                        },
                        onDelete: { message in
                            model.deleteQueuedMessage(message)
                        }
                    )
                }
            }

            GlassPanel {
                VStack(spacing: 10) {
                    TextField("Message", text: $conversation.composerText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .frame(minHeight: 28, alignment: .center)
                        .submitLabel(.send)
                        .onSubmit {
                            Task { await sendMessage() }
                        }

                    HStack(alignment: .center, spacing: 10) {
                        ModelReasoningMenu(model: model)

                        Spacer(minLength: 0)

                        Button {
                            Task { await sendMessage() }
                        } label: {
                            Image(systemName: sendButtonSystemName)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(sendButtonIsDisabled)
                        .accessibilityLabel(sendButtonAccessibilityLabel)
                    }
                }
            }
        }
    }

    private var sendButtonSystemName: String {
        if conversation.isSending {
            return "hourglass"
        }

        return "arrow.up"
    }

    private var sendButtonIsDisabled: Bool {
        conversation.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || conversation.isSending
    }

    private var sendButtonAccessibilityLabel: String {
        if conversation.isSending {
            return "Sending message"
        }

        guard conversation.isTurnActive else {
            return "Send message"
        }

        return "Queue message"
    }
}

private struct QueuedComposerMessagesView: View {
    let messages: [QueuedComposerMessage]
    let isTurnActive: Bool
    let onSteer: (QueuedComposerMessage) -> Void
    let onDelete: (QueuedComposerMessage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text("Queued Next")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                Text("\(messages.count)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            ForEach(messages) { message in
                HStack(alignment: .center, spacing: 8) {
                    Text(message.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if isTurnActive {
                        Button {
                            onSteer(message)
                        } label: {
                            Image(systemName: "arrow.turn.down.right")
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Steer queued message")
                    }

                    Button {
                        onDelete(message)
                    } label: {
                        Image(systemName: "trash")
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete queued message")
                }
            }
        }
    }
}

private struct ModelReasoningMenu: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        Menu {
            Section("Model") {
                if model.models.isEmpty {
                    Button("No Models") {}
                        .disabled(true)
                } else {
                    Menu {
                        Picker("Model", selection: modelSelection) {
                            ForEach(model.models) { item in
                                Text(item.displayName)
                                    .tag(item.id)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text(selectedModelTitle)
                    }
                }
            }

            Section("Reasoning") {
                Picker("Reasoning", selection: reasoningSelection) {
                    ForEach(model.reasoningOptions) { effort in
                        Text(effort.displayName)
                            .tag(effort.rawValue)
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Text(selectionTitle)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private var selectionTitle: String {
        "\(selectedModelTitle) / \(model.selectedReasoning.displayName)"
    }

    private var selectedModelTitle: String {
        model.selectedModel?.displayName ?? "Model"
    }

    private var modelSelection: Binding<String> {
        Binding {
            model.selectedModel?.id ?? ""
        } set: { modelID in
            guard let selectedModel = model.models.first(where: { $0.id == modelID }) else {
                return
            }

            Task { await model.selectModel(selectedModel) }
        }
    }

    private var reasoningSelection: Binding<String> {
        Binding {
            model.selectedReasoning.rawValue
        } set: { rawValue in
            guard let effort = CodexReasoningEffort(rawValue: rawValue) else {
                return
            }

            Task { await model.selectReasoning(effort) }
        }
    }
}

@MainActor
private enum ThreadConversationPreviewData {
    static func loadedModel() -> CodexMobileViewModel {
        model(
            thread: previewThread(activeTurnID: nil),
            messages: [
                CodexMessage(
                    id: "preview-user-1",
                    role: .user,
                    text: "ThreadConversationView should have proper previews"
                ),
                CodexMessage(
                    id: "preview-reasoning-1",
                    role: .reasoning,
                    text: """
                    I will add previews that exercise the navigation title, message list, composer, and active turn states while keeping the preview client inert.
                    """,
                    status: "completed"
                ),
                CodexMessage(
                    id: "preview-assistant-1",
                    role: .assistant,
                    text: """
                    Added a conversation preview with representative user, reasoning, assistant, and tool output bubbles. The toolbar title comes from the selected thread and the subtitle from the project path.
                    """
                ),
                CodexMessage(
                    id: "preview-tool-1",
                    role: .tool,
                    title: "Command",
                    text: """
                    rg -n "#Preview" CodexMobile/Views

                    ```
                    CodexMobile/Views/ThreadConversationView.swift:534:#Preview("Conversation")
                    ```
                    """,
                    status: "completed"
                )
            ],
            composerText: "Add a compact preview for queued messages too"
        )
    }

    static func activeTurnModel() -> CodexMobileViewModel {
        let model = model(
            thread: previewThread(activeTurnID: "preview-active-turn"),
            messages: [
                CodexMessage(
                    id: "preview-user-2",
                    role: .user,
                    text: "Can you make sure streaming states render correctly?"
                ),
                CodexMessage(
                    id: "preview-reasoning-2",
                    role: .reasoning,
                    text: "Checking the active turn UI, queued composer actions, and bottom activity indicator.",
                    status: "running"
                ),
                CodexMessage(
                    id: "preview-tool-2",
                    role: .tool,
                    title: "Build",
                    text: "Compiling changed SwiftUI previews",
                    status: "running"
                )
            ],
            composerText: "Queue this as the follow-up"
        )
        model.conversation.activeTurnID = "preview-active-turn"
        model.conversation.queuedComposerMessages = [
            QueuedComposerMessage(
                id: "queued-preview-1",
                text: "Also add an empty thread preview for the composer-only layout."
            ),
            QueuedComposerMessage(
                id: "queued-preview-2",
                text: "Check that the toolbar subtitle truncates cleanly on narrow devices."
            )
        ]
        return model
    }

    static func newChatModel() -> CodexMobileViewModel {
        let conversation = CodexConversationSessionViewModel(client: .preview)
        conversation.selectedProjectCWD = "/Users/john/Developer/ExampleApp/iOS/ExampleMobile"
        conversation.composerText = "Start by summarizing the app architecture"

        let model = CodexMobileViewModel(
            discovery: .preview,
            endpointCache: .preview,
            client: .preview,
            conversation: conversation
        )
        model.phase = .connected(previewEndpoint)
        model.selectedReasoning = .medium
        return model
    }

    private static func model(
        thread: CodexThread,
        messages: [CodexMessage],
        composerText: String
    ) -> CodexMobileViewModel {
        let conversation = CodexConversationSessionViewModel(client: .preview)
        conversation.prepareExistingChat(thread)
        conversation.messages = messages
        conversation.composerText = composerText

        let model = CodexMobileViewModel(
            discovery: .preview,
            endpointCache: .preview,
            client: .preview,
            conversation: conversation
        )
        model.phase = .connected(previewEndpoint)
        model.threads = [thread]
        model.projects = CodexProject.projects(from: [thread])
        model.selectedReasoning = .medium
        return model
    }

    private static func previewThread(activeTurnID: String?) -> CodexThread {
        CodexThread(
            id: "preview-thread",
            preview: "Add previews to ThreadConversationView",
            cwd: "/Users/john/Developer/ExampleApp/iOS/ExampleMobile",
            modelProvider: "openai",
            source: "preview",
            activeTurnID: activeTurnID,
            createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
            updatedAt: Date(timeIntervalSinceReferenceDate: 800_003_600),
            turns: []
        )
    }

    private static var previewEndpoint: CodexServerEndpoint {
        CodexServerEndpoint(
            name: "John Doe's MacBook Pro",
            host: "john-doe-macbook-pro.local",
            port: 8765
        )
    }
}

private struct ThreadConversationPreviewContainer: View {
    let model: CodexMobileViewModel

    var body: some View {
        NavigationStack {
            ThreadConversationView(model: model, conversation: model.conversation)
        }
    }
}

private extension CodexServiceDiscoveryClient {
    static var preview: Self {
        var client = Self()
        client.discover = { _ in [] }
        client.discoverFirst = { _ in nil }
        client.stop = {}
        return client
    }
}

private extension CodexEndpointCacheClient {
    static var preview: Self {
        var client = Self()
        client.load = { nil }
        client.save = { _ in }
        client.clear = {}
        return client
    }
}

private extension CodexServerClient {
    static var preview: Self {
        var client = Self()
        client.connect = { _, _ in }
        client.disconnect = {}
        client.listModels = { _ in [] }
        client.readConfig = { _ in
            CodexConfigSnapshot(
                model: nil,
                modelProvider: nil,
                reasoningEffort: .medium
            )
        }
        client.setDefaults = { _, _ in }
        client.listThreads = { _ in [] }
        client.listProjects = { [] }
        client.readThread = { _ in
            throw ThreadConversationPreviewError()
        }
        client.archiveThread = { _ in }
        client.deleteThread = { _ in }
        client.resumeThread = { _, _, _ in
            throw ThreadConversationPreviewError()
        }
        client.startThread = { _, _, _ in
            throw ThreadConversationPreviewError()
        }
        client.startTurn = { _, _, _, _, _ in
            CodexTurn(id: "preview-turn", status: "completed", items: [])
        }
        client.steerTurn = { _, expectedTurnID, _ in expectedTurnID }
        return client
    }
}

private struct ThreadConversationPreviewError: Error {}

#Preview("Conversation") {
    ThreadConversationPreviewContainer(
        model: ThreadConversationPreviewData.loadedModel()
    )
}

#Preview("Conversation Active Turn") {
    ThreadConversationPreviewContainer(
        model: ThreadConversationPreviewData.activeTurnModel()
    )
}

#Preview("New Chat") {
    ThreadConversationPreviewContainer(
        model: ThreadConversationPreviewData.newChatModel()
    )
}
