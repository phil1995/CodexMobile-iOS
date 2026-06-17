import CodexConnectionKit
import SwiftUI

struct DashboardView: View {
    @Bindable var model: CodexMobileViewModel
    let showConversation: @MainActor () -> Void

    init(
        model: CodexMobileViewModel,
        showConversation: @escaping @MainActor () -> Void = {}
    ) {
        self.model = model
        self.showConversation = showConversation
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ServerControls(model: model)

                SidebarSection(title: "Chats") {
                    Button {
                        Task { @MainActor in
                            await model.startNewChat()
                            showConversation()
                        }
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.glass)

                    ForEach(model.visibleThreads) { thread in
                        ThreadRow(
                            thread: thread,
                            isSelected: model.selectedThreadID == thread.id
                        ) {
                            Task { @MainActor in
                                await model.selectThread(thread)
                                showConversation()
                            }
                        }
                    }
                }

                SidebarSection(title: "Projects") {
                    ProjectRow(
                        title: "All Projects",
                        subtitle: "\(model.threads.count) chats",
                        isSelected: model.selectedProjectCWD == nil
                    ) {
                        Task { await model.selectProject(nil) }
                    }

                    ForEach(model.projects) { project in
                        ProjectRow(
                            title: ProjectPresentation.displayName(for: project.cwd),
                            subtitle: "\(project.threadCount) chats",
                            isSelected: model.selectedProjectCWD == project.cwd
                        ) {
                            Task { await model.selectProject(project.cwd) }
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 14)
        }
        .background(Color(.systemGroupedBackground))
        .refreshable {
            await model.refreshServerState()
        }
    }
}

private struct SidebarSection<Content: View>: View {
    let title: LocalizedStringKey
    let content: Content

    init(title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ServerControls: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                StatusPill(phase: model.phase, isRefreshing: model.isRefreshing)

                if let statusMessage = model.statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                HStack(spacing: 10) {
                    Button {
                        Task {
                            if model.phase.isConnected {
                                model.disconnect()
                            } else {
                                await model.scanAndConnect()
                            }
                        }
                    } label: {
                        Label(model.phase.isConnected ? "Disconnect" : "Connect", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .buttonStyle(.glassProminent)

                    Button {
                        Task { await model.refreshServerState() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.glass)
                    .disabled(!model.phase.isConnected)
                }
            }
        }
    }
}

private struct ProjectRow: View {
    let title: String
    let subtitle: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "folder.fill" : "folder")
                    .foregroundStyle(isSelected ? .blue : .secondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

private struct ThreadRow: View {
    let thread: CodexThread
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.preview)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .lineLimit(2)

                    Spacer()

                    if let updatedAt = thread.updatedAt {
                        Text(updatedAt, format: .dateTime.month().day())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(ProjectPresentation.displayName(for: thread.cwd))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}
