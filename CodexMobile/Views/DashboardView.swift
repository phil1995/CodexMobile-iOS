import CodexConnectionKit
import SwiftUI
import UIKit

struct DashboardView: View {
    @Bindable var model: CodexMobileViewModel
    @State private var expandedProjectIDs = Set<String>()
    @State private var foldedProjectIDs = Set<String>()
    @State private var isShowingSettings = false
    @State private var threadPendingDelete: CodexThread?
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
            if model.isRefreshing && model.projects.isEmpty {
                LoadingProjectOverview()
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if model.projects.isEmpty {
                EmptyProjectOverview()
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            ForEach(model.projects) { project in
                ProjectOverviewSection(
                    project: project,
                    threads: model.threads(for: project),
                    selectedThreadID: model.selectedThreadID,
                    isFolded: foldedProjectIDs.contains(project.id),
                    isExpanded: expandedProjectIDs.contains(project.id)
                ) {
                    Task { @MainActor in
                        model.prepareNewChat(in: project.cwd)
                        showConversation()
                        await model.startNewChat()
                    }
                } selectThread: { thread in
                    Task { @MainActor in
                        model.prepareThread(thread)
                        showConversation()
                        await model.selectThread(thread)
                    }
                } archiveThread: { thread in
                    Task { @MainActor in
                        await model.archiveThread(thread)
                    }
                } requestDeleteThread: { thread in
                    threadPendingDelete = thread
                } toggleFold: {
                    if foldedProjectIDs.contains(project.id) {
                        foldedProjectIDs.remove(project.id)
                    } else {
                        foldedProjectIDs.insert(project.id)
                    }
                } showMore: {
                    expandedProjectIDs.insert(project.id)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemGroupedBackground))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView()
        }
        .confirmationDialog(
            "Delete Chat?",
            isPresented: Binding(
                get: { threadPendingDelete != nil },
                set: { isPresented in
                    if !isPresented {
                        threadPendingDelete = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            if let thread = threadPendingDelete {
                Button("Delete Chat", role: .destructive) {
                    Task { @MainActor in
                        await model.deleteThread(thread)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let thread = threadPendingDelete {
                Text("This removes \"\(thread.preview)\" from the overview.")
            }
        }
    }
}

private struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var exportItem: LogExportItem?
    @State private var exportErrorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        exportLogs()
                    } label: {
                        Label("Export Logs", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text("Creates a single file with the current rolling app logs.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(item: $exportItem) { item in
                ActivityView(activityItems: [item.url])
            }
            .alert(
                "Unable to Export Logs",
                isPresented: isShowingExportError
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportErrorMessage ?? "")
            }
        }
    }

    private var isShowingExportError: Binding<Bool> {
        Binding {
            exportErrorMessage != nil
        } set: { isPresented in
            if !isPresented {
                exportErrorMessage = nil
            }
        }
    }

    private func exportLogs() {
        do {
            exportItem = try LogExportItem(url: CodexLog.makeExportFile())
        } catch {
            exportErrorMessage = error.localizedDescription
        }
    }
}

private struct LogExportItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct LoadingProjectOverview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<3, id: \.self) { index in
                LoadingProjectSection(threadCount: index == 0 ? 3 : 2)
            }
        }
        .padding(.vertical, 4)
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading projects and chats")
    }
}

private struct LoadingProjectSection: View {
    let threadCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .frame(width: 22, height: 18)

                VStack(alignment: .leading, spacing: 6) {
                    LoadingPlaceholder(width: 148, height: 16)
                    LoadingPlaceholder(width: 220, height: 11)
                }

                Spacer(minLength: 8)

                Circle()
                    .frame(width: 30, height: 30)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<threadCount, id: \.self) { index in
                    LoadingChatRow(width: index == 1 ? 196 : 260)
                }
            }
            .padding(.leading, 32)
        }
        .shimmeringPlaceholder()
    }
}

private struct LoadingChatRow: View {
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LoadingPlaceholder(width: width, height: 14)
            LoadingPlaceholder(width: width * 0.62, height: 10)
        }
        .padding(.vertical, 4)
    }
}

private struct LoadingPlaceholder: View {
    let maxWidth: CGFloat
    let height: CGFloat

    init(width: CGFloat, height: CGFloat) {
        self.maxWidth = width
        self.height = height
    }

    var body: some View {
        RoundedRectangle(cornerRadius: min(height / 2, 6), style: .continuous)
            .frame(maxWidth: maxWidth, minHeight: height, maxHeight: height)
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

private struct ShimmeringPlaceholderModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
                .foregroundStyle(Color(.tertiaryLabel))
        } else {
            TimelineView(.animation) { timeline in
                let phase = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 1.35) / 1.35
                let xOffset = -220 + (phase * 440)

                content
                    .foregroundStyle(Color(.tertiaryLabel))
                    .overlay {
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.45), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 180)
                        .offset(x: xOffset)
                        .blendMode(.plusLighter)
                    }
                    .mask(content)
            }
        }
    }
}

private extension View {
    func shimmeringPlaceholder() -> some View {
        modifier(ShimmeringPlaceholderModifier())
    }
}

private struct ProjectOverviewSection: View {
    private let collapsedThreadLimit = 3

    let project: CodexProject
    let threads: [CodexThread]
    let selectedThreadID: String?
    let isFolded: Bool
    let isExpanded: Bool
    let startNewChat: () -> Void
    let selectThread: (CodexThread) -> Void
    let archiveThread: (CodexThread) -> Void
    let requestDeleteThread: (CodexThread) -> Void
    let toggleFold: () -> Void
    let showMore: () -> Void

    var body: some View {
        Section {
            ProjectSectionHeader(
                project: project,
                isFolded: isFolded,
                startNewChat: startNewChat,
                toggleFold: toggleFold
            )
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if !isFolded {
                if threads.isEmpty {
                    EmptyProjectChatsRow()
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(visibleThreads) { thread in
                        ThreadRow(
                            thread: thread,
                            isSelected: selectedThreadID == thread.id
                        ) {
                            selectThread(thread)
                        } archive: {
                            archiveThread(thread)
                        } delete: {
                            requestDeleteThread(thread)
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }

                    if shouldShowMore {
                        ShowMoreButton(remainingCount: threads.count - collapsedThreadLimit, action: showMore)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
            }
        }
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
    let isFolded: Bool
    let startNewChat: () -> Void
    let toggleFold: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: toggleFold) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)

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
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ProjectPresentation.displayName(for: project.cwd))
            .accessibilityHint(isFolded ? Text("Shows chats") : Text("Hides chats"))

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
    let archive: () -> Void
    let delete: () -> Void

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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.leading, 32)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive, action: delete) {
                Label("Delete", systemImage: "trash")
            }

            Button(action: archive) {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(.blue)
        }
    }
}
