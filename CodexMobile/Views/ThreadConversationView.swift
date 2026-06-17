import CodexConnectionKit
import SwiftUI

struct ThreadConversationView: View {
    @Bindable var model: CodexMobileViewModel
    let showSidebar: @MainActor () -> Void

    init(
        model: CodexMobileViewModel,
        showSidebar: @escaping @MainActor () -> Void = {}
    ) {
        self.model = model
        self.showSidebar = showSidebar
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                ConversationControlBar(model: model)
                    .padding(.horizontal)
                    .padding(.top, 8)

                if model.messages.isEmpty {
                    EmptyChatView(model: model)
                } else {
                    MessageList(messages: model.messages)
                }
            }
        }
        .navigationTitle(model.selectedThread?.preview ?? "Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showSidebar()
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Show Sidebar")
            }
        }
        .safeAreaInset(edge: .bottom) {
            ComposerBar(model: model)
                .padding(.horizontal)
                .padding(.bottom, 8)
        }
    }
}

private struct ConversationControlBar: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        GlassPanel {
            ViewThatFits {
                HStack(spacing: 10) {
                    ProjectMenu(model: model)
                    ModelMenu(model: model)
                    ReasoningMenu(model: model)
                    Spacer(minLength: 8)
                    NewChatButton(model: model)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        ProjectMenu(model: model)
                        Spacer()
                        NewChatButton(model: model)
                    }
                    HStack {
                        ModelMenu(model: model)
                        ReasoningMenu(model: model)
                    }
                }
            }
        }
    }
}

private struct ProjectMenu: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        Menu {
            Button("All Projects") {
                Task { await model.selectProject(nil) }
            }

            ForEach(model.projects) { project in
                Button(ProjectPresentation.displayName(for: project.cwd)) {
                    Task { await model.selectProject(project.cwd) }
                }
            }
        } label: {
            Label(projectTitle, systemImage: "folder")
                .lineLimit(1)
        }
        .buttonStyle(.glass)
    }

    private var projectTitle: String {
        guard let cwd = model.selectedProjectCWD else {
            return "All Projects"
        }
        return ProjectPresentation.displayName(for: cwd)
    }
}

private struct ModelMenu: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        Menu {
            ForEach(model.models) { item in
                Button(item.displayName) {
                    Task { await model.selectModel(item) }
                }
            }
        } label: {
            Label(model.selectedModel?.displayName ?? "Model", systemImage: "cpu")
                .lineLimit(1)
        }
        .buttonStyle(.glass)
        .disabled(model.models.isEmpty)
    }
}

private struct ReasoningMenu: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        Menu {
            ForEach(model.reasoningOptions) { effort in
                Button(effort.displayName) {
                    Task { await model.selectReasoning(effort) }
                }
            }
        } label: {
            Label(model.selectedReasoning.displayName, systemImage: "brain")
                .lineLimit(1)
        }
        .buttonStyle(.glass)
    }
}

private struct NewChatButton: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        Button {
            Task { await model.startNewChat() }
        } label: {
            Image(systemName: "square.and.pencil")
        }
        .buttonStyle(.glassProminent)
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
