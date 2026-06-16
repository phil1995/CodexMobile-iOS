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

    var body: some View {
        HStack {
            if message.role == .user {
                Spacer(minLength: 48)
            }

            VStack(alignment: .leading, spacing: 6) {
                if let title = message.title {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Text(message.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let status = message.status, status != "completed" {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .foregroundStyle(foreground)
            .background(background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: 680, alignment: message.role == .user ? .trailing : .leading)

            if message.role != .user {
                Spacer(minLength: 48)
            }
        }
    }

    private var foreground: Color {
        message.role == .user ? .white : .primary
    }

    private var background: Color {
        switch message.role {
        case .user:
            .blue
        case .tool:
            Color(.tertiarySystemFill)
        case .reasoning:
            Color(.secondarySystemFill)
        case .assistant, .system:
            .clear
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
            "X High"
        }
    }
}
