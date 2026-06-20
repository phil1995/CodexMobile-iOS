import CodexConnectionKit
import SwiftUI

struct ThreadConversationView: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            MessageList(messages: model.messages)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ConversationNavigationToolbar(
                title: chatTitle,
                subtitle: projectTitle
            )
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if model.isReconnecting {
                    ReconnectingToast()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                ComposerBar(model: model)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .animation(.snappy(duration: 0.22), value: model.isReconnecting)
        }
    }

    private var chatTitle: String? {
        guard let preview = model.selectedThread?.preview, !preview.isEmpty else {
            return nil
        }

        return preview
    }

    private var projectTitle: String? {
        if let cwd = model.selectedThread?.cwd, !cwd.isEmpty {
            return ProjectPresentation.displayName(for: cwd)
        }

        if let cwd = model.selectedProjectCWD, !cwd.isEmpty {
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

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(messages) { message in
                        MessageBubble(message: message)
                            .id(message.id)
                    }
                }
                .padding(.horizontal)
                .padding(.top, 14)
                .padding(.bottom, 112)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.id) { _, id in
                guard let id else {
                    return
                }
                withAnimation(.snappy(duration: 0.25)) {
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        }
    }
}

private struct ComposerBar: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        GlassPanel {
            HStack(alignment: .center, spacing: 10) {
                TextField("Message", text: $model.composerText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .frame(minHeight: 28, alignment: .center)
                    .submitLabel(.send)
                    .onSubmit {
                        Task { await model.sendComposerMessage() }
                    }

                ModelReasoningMenu(model: model)

                Button {
                    Task { await model.sendComposerMessage() }
                } label: {
                    Image(systemName: model.isSending ? "hourglass" : "arrow.up")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.glassProminent)
                .disabled(model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isSending)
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
                    ForEach(model.models) { item in
                        Button(item.displayName) {
                            Task { await model.selectModel(item) }
                        }
                    }
                }
            }

            Section("Reasoning") {
                ForEach(model.reasoningOptions) { effort in
                    Button(effort.displayName) {
                        Task { await model.selectReasoning(effort) }
                    }
                }
            }
        } label: {
            Text(selectionTitle)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 82, maxWidth: 150)
        }
        .buttonStyle(.glass)
    }

    private var selectionTitle: String {
        "\(model.selectedModel?.displayName ?? "Model") / \(model.selectedReasoning.displayName)"
    }
}
