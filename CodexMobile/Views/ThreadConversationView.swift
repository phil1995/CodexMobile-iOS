import CodexConnectionKit
import SwiftUI

struct ThreadConversationView: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if model.messages.isEmpty {
                    EmptyChatView(model: model)
                } else {
                    MessageList(messages: model.messages)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ConversationNavigationToolbar(
                title: chatTitle,
                subtitle: projectTitle
            )
        }
        .safeAreaInset(edge: .bottom) {
            ComposerBar(model: model)
                .padding(.horizontal)
                .padding(.bottom, 8)
        }
    }

    private var chatTitle: String {
        model.selectedThread?.preview ?? "No Chat"
    }

    private var projectTitle: String {
        if let cwd = model.selectedThread?.cwd, !cwd.isEmpty {
            return ProjectPresentation.displayName(for: cwd)
        }

        if let cwd = model.selectedProjectCWD, !cwd.isEmpty {
            return ProjectPresentation.displayName(for: cwd)
        }

        return "No Project"
    }
}

private struct ConversationNavigationToolbar: ToolbarContent {
    let title: String
    let subtitle: String

    var body: some ToolbarContent {
        ToolbarItem(placement: .title) {
            Text(title)
                .lineLimit(1)
        }

        ToolbarItem(placement: .subtitle) {
            Text(subtitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

private struct EmptyChatView: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        VStack(spacing: 18) {
            Spacer()

            Image(systemName: model.phase.isConnected ? "text.bubble" : "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(.secondary)

            Text(model.phase.isConnected ? "No Chat" : "Offline")
                .font(.title2.weight(.semibold))

            Button {
                Task {
                    if model.phase.isConnected {
                        await model.startNewChat()
                    } else {
                        await model.scanAndConnect()
                    }
                }
            } label: {
                Label(model.phase.isConnected ? "New Chat" : "Connect", systemImage: model.phase.isConnected ? "square.and.pencil" : "antenna.radiowaves.left.and.right")
            }
            .buttonStyle(.glassProminent)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message", text: $model.composerText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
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
