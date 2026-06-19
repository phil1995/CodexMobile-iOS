import CodexConnectionKit
import SwiftUI

struct DashboardView: View {
    @Bindable var model: CodexMobileViewModel
    @State private var expandedProjectIDs = Set<String>()
    let showConversation: @MainActor () -> Void

    init(
        model: CodexMobileViewModel,
        showConversation: @escaping @MainActor () -> Void = {}
    ) {
        self.model = model
        self.showConversation = showConversation
    }

    var body: some View {
        List {
            if model.projects.isEmpty {
                EmptyProjectOverview()
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            ForEach(model.projects) { project in
                ProjectOverviewSection(
                    project: project,
                    threads: model.threads(for: project),
                    selectedThreadID: model.selectedThreadID,
                    isExpanded: expandedProjectIDs.contains(project.id)
                ) {
                    Task { @MainActor in
                        await model.startNewChat(in: project.cwd)
                        showConversation()
                    }
                } selectThread: { thread in
                    Task { @MainActor in
                        await model.selectThread(thread)
                        showConversation()
                    }
                } showMore: {
                    expandedProjectIDs.insert(project.id)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemGroupedBackground))
    }
}

private struct EmptyProjectOverview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No Projects")
                .font(.headline)

            Text("No chats found.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }
}

private struct ProjectOverviewSection: View {
    private let collapsedThreadLimit = 3

    let project: CodexProject
    let threads: [CodexThread]
    let selectedThreadID: String?
    let isExpanded: Bool
    let startNewChat: () -> Void
    let selectThread: (CodexThread) -> Void
    let showMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProjectSectionHeader(project: project, startNewChat: startNewChat)

            VStack(alignment: .leading, spacing: 10) {
                if threads.isEmpty {
                    EmptyProjectChatsRow()
                } else {
                    ForEach(visibleThreads) { thread in
                        ThreadRow(
                            thread: thread,
                            isSelected: selectedThreadID == thread.id
                        ) {
                            selectThread(thread)
                        }
                    }

                    if shouldShowMore {
                        ShowMoreButton(remainingCount: threads.count - collapsedThreadLimit, action: showMore)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    private var visibleThreads: [CodexThread] {
        isExpanded ? threads : Array(threads.prefix(collapsedThreadLimit))
    }

    private var shouldShowMore: Bool {
        !isExpanded && threads.count > collapsedThreadLimit
    }
}

private struct ProjectSectionHeader: View {
    let project: CodexProject
    let startNewChat: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(ProjectPresentation.displayName(for: project.cwd))
                    .font(.headline)
                    .lineLimit(1)

                Text(ProjectPresentation.parentPath(for: project.cwd))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(action: startNewChat) {
                Image(systemName: "square.and.pencil")
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("New Chat")
        }
    }
}

private struct EmptyProjectChatsRow: View {
    var body: some View {
        Text("No Chats Yet")
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.leading, 32)
            .padding(.vertical, 4)
    }
}

private struct ShowMoreButton: View {
    let remainingCount: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))

                Text("Show More")
                    .font(.caption.weight(.semibold))

                Text("+\(remainingCount)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 32)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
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

            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}
