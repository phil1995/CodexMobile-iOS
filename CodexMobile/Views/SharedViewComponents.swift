import CodexConnectionKit
import SwiftUI

struct GlassPanel<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(14)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct StatusPill: View {
    let phase: CodexMobileViewModel.ConnectionPhase
    let isRefreshing: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)

            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(1)

            if isRefreshing {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
    }

    private var title: String {
        switch phase {
        case .idle:
            "Offline"
        case .scanning:
            "Scanning"
        case .connecting:
            "Connecting"
        case .connected(let endpoint):
            endpoint.name
        case .failed:
            "Offline"
        }
    }

    private var color: Color {
        switch phase {
        case .connected:
            .green
        case .scanning, .connecting:
            .yellow
        case .failed:
            .red
        case .idle:
            .secondary
        }
    }
}

struct MessageBubble: View {
    let message: CodexMessage
    let isRetryEnabled: Bool
    let retry: (() -> Void)?

    init(
        message: CodexMessage,
        isRetryEnabled: Bool = true,
        retry: (() -> Void)? = nil
    ) {
        self.message = message
        self.isRetryEnabled = isRetryEnabled
        self.retry = retry
    }

    var body: some View {
        HStack {
            if message.role == .user {
                Spacer(minLength: 48)
            }

            if message.role == .reasoning {
                ReasoningMessageBubble(message: message)
                    .frame(maxWidth: 680, alignment: .leading)
            } else {
                StandardMessageBubble(
                    message: message,
                    isRetryEnabled: isRetryEnabled,
                    retry: retry
                )
                    .frame(maxWidth: 680, alignment: message.role == .user ? .trailing : .leading)
            }

            if message.role != .user {
                Spacer(minLength: 48)
            }
        }
    }
}

private struct StandardMessageBubble: View {
    let message: CodexMessage
    let isRetryEnabled: Bool
    let retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = message.title {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            MarkdownMessageText(
                message.text,
                fillsAvailableWidth: message.role != .user
            )
                .font(.body)
                .textSelection(.enabled)
                .frame(
                    maxWidth: message.role == .user ? nil : .infinity,
                    alignment: .leading
                )

            if let deliveryState = message.deliveryState {
                MessageDeliveryStatus(
                    state: deliveryState,
                    isSteering: message.status == "steering",
                    isRetryEnabled: isRetryEnabled,
                    retry: retry
                )
            } else if let status = message.status, status != "completed" {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .foregroundStyle(foreground)
        .background(background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var foreground: Color {
        message.role == .user ? .white : .primary
    }

    private var background: Color {
        switch message.role {
        case .user:
            message.deliveryState == .failed ? .red : .blue
        case .tool:
            Color(.tertiarySystemFill)
        case .assistant, .system:
            .clear
        case .reasoning:
            .clear
        }
    }
}

private struct MessageDeliveryStatus: View {
    let state: CodexMessageDeliveryState
    let isSteering: Bool
    let isRetryEnabled: Bool
    let retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            switch state {
            case .pending:
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)

                if isSteering {
                    Text("Steering")
                } else {
                    Text("Sending")
                }
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")

                Text("Not Sent")

                if let retry {
                    Button("Retry", action: retry)
                        .buttonStyle(.borderless)
                        .fontWeight(.semibold)
                        .disabled(!isRetryEnabled)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.9))
    }
}

private struct ReasoningMessageBubble: View {
    let message: CodexMessage
    @State private var isExpanded: Bool

    init(message: CodexMessage) {
        self.message = message
        _isExpanded = State(initialValue: !message.isCollapsedByDefault)
    }

    var body: some View {
        DisclosureGroup(isExpanded: expansion) {
            if !message.text.isEmpty {
                MarkdownMessageText(message.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            }
        } label: {
            ReasoningMessageHeader(isStreaming: message.isStreaming)
        }
        .tint(.secondary)
        .padding(12)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onChange(of: message.isCollapsedByDefault) { _, isCollapsedByDefault in
            isExpanded = !isCollapsedByDefault
        }
    }

    private var expansion: Binding<Bool> {
        Binding(
            get: {
                message.isStreaming || isExpanded
            },
            set: { newValue in
                isExpanded = newValue
            }
        )
    }
}

private struct ReasoningMessageHeader: View {
    let isStreaming: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isStreaming {
                ProgressView()
                    .controlSize(.mini)
            }

            Text("Thinking")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)
        }
    }
}

extension CodexReasoningEffort {
    var displayName: String {
        switch self {
        case .none:
            "None"
        case .minimal:
            "Minimal"
        case .low:
            "Low"
        case .medium:
            "Medium"
        case .high:
            "High"
        case .xhigh:
            "Extra High"
        }
    }
}
