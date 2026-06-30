import CodexConnectionKit
import SwiftUI

struct ThreadConversationView: View {
    @Bindable var model: CodexMobileViewModel
    @Bindable var conversation: CodexConversationViewModel

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            MessageList(
                messages: conversation.messages,
                activity: conversation.activity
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

private struct MessageList: View {
    let messages: [CodexMessage]
    let activity: CodexThreadActivity

    private let activityIndicatorID = "thread-activity-indicator"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(messages) { message in
                        MessageBubble(message: message)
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
    @Bindable var conversation: CodexConversationViewModel
    let sendMessage: @MainActor () async -> Void

    var body: some View {
        GlassPanel {
            VStack(spacing: 10) {
                if !conversation.queuedComposerMessages.isEmpty {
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

    private var sendButtonSystemName: String {
        if conversation.isSending {
            return "hourglass"
        }

        guard conversation.isTurnActive else {
            return "arrow.up"
        }

        return "text.badge.plus"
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
