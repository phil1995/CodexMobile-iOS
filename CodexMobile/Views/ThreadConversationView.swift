import SwiftUI
import CodexConnectionKit

// MARK: - Conversation

struct ThreadConversationView: View {
    @Bindable var viewModel: CodexMobileViewModel
    let thread: SessionThread
    let title: String

    @State private var draftMessage: String = ""

    private var conversationStatus: String {
        viewModel.conversationStatus(for: thread.id)
    }

    private var isSendingMessage: Bool {
        viewModel.isSendingMessage(for: thread.id)
    }

    private var isConversationLoading: Bool {
        conversationStatus.localizedCaseInsensitiveContains("loading")
    }

    private var items: [ConversationListItem] {
        viewModel.conversationItems(for: thread.id)
    }

    private var livePresentation: ThreadLivePresentationState {
        viewModel.livePresentationState(for: thread.id)
    }

    private var canSend: Bool {
        !isSendingMessage && !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            CodexBackgroundGradient()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ConversationStatusBannerView(
                        status: conversationStatus,
                        isLoading: isConversationLoading
                    )
                    ConversationTurnsListView(
                        items: items,
                        isLoading: isConversationLoading,
                        livePresentation: livePresentation
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
            .defaultScrollAnchor(.bottom)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isConversationLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        Task {
                            await viewModel.loadConversation(for: thread.id, forceReload: true)
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .task(id: thread.id) {
            await viewModel.loadConversation(for: thread.id)
        }
        .safeAreaBar(edge: .bottom) {
            MessageComposerView(
                draftMessage: $draftMessage,
                isSendingMessage: isSendingMessage,
                canSend: canSend,
                onSend: sendDraft
            )
        }
    }

    private func sendDraft() {
        let trimmed = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSendingMessage else {
            return
        }

        draftMessage = ""

        Task {
            do {
                try await viewModel.sendMessage(trimmed, for: thread.id)
            } catch {
                // Keep user input visible for retry when send fails.
                if draftMessage.isEmpty {
                    draftMessage = trimmed
                }
            }
        }
    }
}

struct ConversationStatusBannerView: View {
    let status: String
    let isLoading: Bool

    var body: some View {
        Group {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading conversation…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            } else if status.localizedCaseInsensitiveContains("failed") {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }
}

struct ConversationTurnsListView: View {
    let items: [ConversationListItem]
    let isLoading: Bool
    let livePresentation: ThreadLivePresentationState

    private var visibleItems: [ConversationListItem] {
        items.filter { item in
            guard case .stream(let streamItem) = item else {
                return true
            }
            return streamItem.kind != .reasoning
        }
    }

    var body: some View {
        Group {
            if visibleItems.isEmpty, !isLoading, livePresentation.state != .thinking {
                Text("No messages yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(visibleItems) { item in
                        ConversationListRow(item: item)
                    }
                    if livePresentation.state == .thinking {
                        BottomThinkingRow(label: livePresentation.reasoningLabel)
                    }
                }
            }
        }
    }
}

struct ConversationListRow: View {
    let item: ConversationListItem

    var body: some View {
        switch item {
        case .message(let turn):
            ConversationTurnBubbleView(turn: turn)
        case .stream(let streamItem):
            ConversationStreamItemCardView(item: streamItem)
        }
    }
}

struct ConversationTurnBubbleView: View {
    let turn: ConversationTurn

    private var isUser: Bool {
        turn.role.lowercased().contains("user")
    }

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            if let timestamp = turn.timestamp {
                Text(timestamp)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text(turn.text)
                .font(.subheadline)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
                .background(
                    isUser
                    ? AnyShapeStyle(Color(red: 0.10, green: 0.55, blue: 0.43).opacity(0.30))
                    : AnyShapeStyle(.ultraThinMaterial),
                    in: RoundedRectangle(cornerRadius: 14)
                )
        }
    }
}

struct BottomThinkingRow: View {
    let label: String?
    @State private var shimmerOffset: CGFloat = -220

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Thinking…")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if let label, !label.isEmpty, label != "Thinking" {
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.8)
        }
        .overlay(alignment: .leading) {
            LinearGradient(
                colors: [.clear, .white.opacity(0.34), .clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .frame(width: 120)
            .offset(x: shimmerOffset)
            .blendMode(.plusLighter)
            .clipShape(Capsule())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            shimmerOffset = -220
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                shimmerOffset = 260
            }
        }
    }
}

struct ConversationStreamItemCardView: View {
    let item: ConversationStreamItem

    private var iconName: String {
        switch item.kind {
        case .reasoning:
            return "brain.head.profile"
        case .plan:
            return "list.bullet.clipboard"
        case .command:
            return "terminal"
        case .fileChange:
            return "doc.text"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(item.title)
                    .font(.caption.weight(.semibold))
                if let detail = item.detail, !detail.isEmpty {
                    Spacer()
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if !item.text.isEmpty {
                Text(item.text)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct MessageComposerView: View {
    @Binding var draftMessage: String
    let isSendingMessage: Bool
    let canSend: Bool
    let onSend: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            TextField("Message", text: $draftMessage, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .autocorrectionDisabled(true)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.clear, in: RoundedRectangle(cornerRadius: 14))
                .onSubmit(onSend)
                .submitLabel(.send)
                .disabled(isSendingMessage)

            Button(action: onSend) {
                Group {
                    if isSendingMessage {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 16, weight: .semibold))
                    }
                }
                .foregroundStyle(canSend ? .white : .secondary)
                .frame(width: 38, height: 38)
                .background(
                    canSend
                    ? Color(red: 0.10, green: 0.55, blue: 0.43)
                    : Color.secondary.opacity(0.22),
                    in: Circle()
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.28), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.12), radius: 16, x: 0, y: 6)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.clear)
    }
}
