import Foundation
import SwiftUI

struct ContentView: View {
    @Bindable var model: CodexMobileViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar

    var body: some View {
        Group {
            if model.phase.isConnected {
                NavigationSplitView(
                    columnVisibility: $columnVisibility,
                    preferredCompactColumn: $preferredCompactColumn
                ) {
                    DashboardView(model: model, showConversation: showConversation)
                        .toolbar {
                            ConnectedNavigationToolbar(
                                subtitle: model.connectedComputerName,
                                phase: model.phase
                            )
                        }
                        .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
                } detail: {
                    ThreadConversationView(model: model, conversation: model.conversation)
                        .id(ObjectIdentifier(model.conversation))
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                ServerDiscoveryView(model: model)
            }
        }
        .task {
            guard !isRunningPreview else {
                return
            }
            await model.bootstrap()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard !isRunningPreview else {
                return
            }

            switch newPhase {
            case .active:
                Task {
                    await model.reconnectIfNeededAfterForeground()
                }
            case .inactive:
                model.recordPossibleLifecycleInterruption()
            case .background:
                model.prepareForBackground()
            @unknown default:
                break
            }
        }
    }

    private var isRunningPreview: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    private func showConversation() {
        columnVisibility = .all
        preferredCompactColumn = .detail
    }
}

private struct ConnectedNavigationToolbar: ToolbarContent {
    let subtitle: String
    let phase: CodexMobileViewModel.ConnectionPhase

    var body: some ToolbarContent {
        ToolbarItem(placement: .title) {
            Text(verbatim: "CodexMobile")
        }

        ToolbarItem(placement: .subtitle) {
            HStack(spacing: 5) {
                ConnectionSubtitleIndicator(phase: phase)

                Text(verbatim: subtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct ConnectionSubtitleIndicator: View {
    let phase: CodexMobileViewModel.ConnectionPhase

    @ViewBuilder
    var body: some View {
        switch phase {
        case .connected:
            Circle()
                .fill(.green)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        case .scanning, .connecting:
            ProgressView()
                .controlSize(.mini)
                .accessibilityHidden(true)
        case .idle, .failed:
            EmptyView()
        }
    }
}

private struct ServerDiscoveryView: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            VStack(spacing: 28) {
                Spacer()

                SearchingRadarView()
                    .frame(width: 188, height: 188)

                VStack(spacing: 10) {
                    Text("Searching for Codex")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)

                    Text(statusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .frame(maxWidth: 320)
                }

                Spacer()
            }
            .padding(32)
        }
        .task {
            await retryConnectionWhenNeeded()
        }
    }

    private var statusText: LocalizedStringKey {
        switch model.phase {
        case .idle:
            "Looking for the bridge on this network."
        case .scanning:
            "Checking nearby devices."
        case .connecting:
            "Opening the connection."
        case .connected:
            "Connected."
        case .failed:
            "Still looking. Keep Codex open on your Mac."
        }
    }

    private func retryConnectionWhenNeeded() async {
        while !model.phase.isConnected {
            guard model.phase.shouldRetryDiscovery else {
                try? await Task.sleep(for: .seconds(1))
                continue
            }

            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, !model.phase.isConnected else {
                return
            }
            await model.scanAndConnect()
        }
    }
}

private struct SearchingRadarView: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let seconds = timeline.date.timeIntervalSinceReferenceDate
            let sweep = Angle.degrees(seconds.truncatingRemainder(dividingBy: 2.4) / 2.4 * 360)
            let pulse = seconds.truncatingRemainder(dividingBy: 1.8) / 1.8

            ZStack {
                ForEach(0..<3) { index in
                    Circle()
                        .stroke(.blue.opacity(ringOpacity(index: index, pulse: pulse)), lineWidth: 1.4)
                        .scaleEffect(ringScale(index: index, pulse: pulse))
                }

                Circle()
                    .fill(.blue.opacity(0.14))
                    .frame(width: 62, height: 62)

                Circle()
                    .fill(.blue)
                    .frame(width: 18, height: 18)
                    .shadow(color: .blue.opacity(0.45), radius: 14)

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.blue.opacity(0.6), .blue.opacity(0.05), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 88, height: 5)
                    .offset(x: 44)
                    .rotationEffect(sweep)
            }
            .drawingGroup()
        }
    }

    private func ringScale(index: Int, pulse: TimeInterval) -> Double {
        0.45 + (Double(index) * 0.23) + (pulse * 0.18)
    }

    private func ringOpacity(index: Int, pulse: TimeInterval) -> Double {
        max(0.12, 0.42 - (Double(index) * 0.08) - (pulse * 0.22))
    }
}

private extension CodexMobileViewModel.ConnectionPhase {
    var shouldRetryDiscovery: Bool {
        if case .failed = self {
            return true
        }
        return false
    }
}

#Preview {
    ContentView(model: CodexMobileViewModel())
}
