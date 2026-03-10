import SwiftUI

// MARK: - Shared Components

struct CodexBackgroundGradient: View {
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.05, green: 0.11, blue: 0.20), Color(red: 0.11, green: 0.31, blue: 0.29)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}

struct GlassCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct StatusPillView: View {
    let title: String
    let value: String
    let isLoading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            if isLoading {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
            } else {
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct StatusLineView: View {
    let label: String
    let status: String

    var body: some View {
        HStack(spacing: 8) {
            Text("\(label):")
                .font(.caption)
                .foregroundStyle(.secondary)

            if ContentViewFormatting.isLoadingStatus(status) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct ConnectionStatusBadgeView: View {
    let state: ConnectionState

    private var color: Color {
        switch state {
        case .connected:
            return .green
        case .connecting:
            return .yellow
        case .failed:
            return .red
        case .idle:
            return .gray
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(state.label)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.thinMaterial, in: Capsule())
    }
}

struct ProjectChipView: View {
    let title: String
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .lineLimit(1)
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected
                ? AnyShapeStyle(Color(red: 0.10, green: 0.55, blue: 0.43).opacity(0.28))
                : AnyShapeStyle(.ultraThinMaterial),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }
}

struct RateLimitSummaryView: View {
    let title: String
    let window: RESTRateLimitWindow?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(ContentViewFormatting.formatRateLimit(window))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let fraction = ContentViewFormatting.rateLimitFraction(window) {
                ProgressView(value: fraction)
                    .tint(ContentViewFormatting.rateLimitTint(fraction: fraction))
            } else {
                ProgressView(value: 0)
                    .tint(.gray.opacity(0.35))
            }

            if let resetText = ContentViewFormatting.resetDescription(window?.resetAt) {
                Text(resetText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
