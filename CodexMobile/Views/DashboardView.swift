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
                    processingThreadIDs: processingThreadIDs,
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

    private var processingThreadIDs: Set<String> {
        var ids = Set(model.threads.compactMap { thread in
            thread.currentActiveTurnID == nil ? nil : thread.id
        })

        if model.conversation.activity.isActive,
           let selectedThreadID = model.selectedThreadID {
            ids.insert(selectedThreadID)
        }

        return ids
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
    let processingThreadIDs: Set<String>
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
                            isProcessing: processingThreadIDs.contains(thread.id),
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
    let isProcessing: Bool
    let isSelected: Bool
    let action: () -> Void
    let archive: () -> Void
    let delete: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.preview)
                        .font(.callout)
                        .lineLimit(2)
                        .overlay(alignment: .leading) {
                            if isSelected {
                                Circle()
                                    .fill(.blue)
                                    .frame(width: 8.5, height: 8.5)
                                    .offset(x: -20.25)
                                    .accessibilityHidden(true)
                            }
                        }

                    Spacer()

                    if let updatedAt = thread.updatedAt {
                        Text(
                            updatedAt,
                            format: .relative(
                                presentation: .numeric,
                                unitsStyle: .abbreviated
                            )
                        )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .opacity(isProcessing ? 0 : 1)
                            .overlay {
                                if isProcessing {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .accessibilityLabel("Processing")
                                }
                            }
                    } else if isProcessing {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityLabel("Processing")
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

@MainActor
private enum DashboardPreviewData {
    static func populatedModel() -> CodexMobileViewModel {
        let endpoint = CodexServerEndpoint(
            name: "John Doe's MacBook Pro",
            host: "john-doe-macbook-pro.local",
            port: 8765
        )
        let threads = [
            thread(
                id: "ios-dashboard",
                preview: "Add previews to the dashboard and cover empty/loading states",
                cwd: "/Users/john/Developer/ExampleApp/iOS/ExampleMobile",
                updatedAt: Date(timeIntervalSinceReferenceDate: 800_000_000)
            ),
            thread(
                id: "connection-fast-path",
                preview: "Cache the bridge endpoint for faster app launch reconnects",
                cwd: "/Users/john/Developer/ExampleApp/iOS/ExampleMobile",
                updatedAt: Date(timeIntervalSinceReferenceDate: 799_996_400)
            ),
            thread(
                id: "turn-steering",
                preview: "Queue composer messages while a turn is still running",
                cwd: "/Users/john/Developer/ExampleApp/iOS/ExampleMobile",
                updatedAt: Date(timeIntervalSinceReferenceDate: 799_910_000),
                activeTurnID: "preview-active-turn"
            ),
            thread(
                id: "api-schemas",
                preview: "Compare generated schemas with the current RPC payloads",
                cwd: "/Users/john/Developer/ExampleApp/iOS/ExampleMobile",
                updatedAt: Date(timeIntervalSinceReferenceDate: 799_820_000)
            ),
            thread(
                id: "desktop-bridge",
                preview: "Investigate reconnect behavior after the Mac wakes from sleep",
                cwd: "/Users/john/Projects/SampleBridge/macOS/DesktopBridge",
                updatedAt: Date(timeIntervalSinceReferenceDate: 799_730_000)
            ),
            thread(
                id: "menu-bar",
                preview: "Polish the status menu controls for the bridge helper",
                cwd: "/Users/john/Projects/SampleBridge/macOS/DesktopBridge",
                updatedAt: Date(timeIntervalSinceReferenceDate: 799_640_000)
            )
        ]
        let projects = CodexProject.projects(from: threads)
        let model = CodexMobileViewModel(
            discovery: .preview,
            endpointCache: .preview,
            client: .preview(threads: threads, projects: projects)
        )
        model.phase = .connected(endpoint)
        model.endpoints = [endpoint]
        model.projects = projects
        model.threads = threads
        model.selectedThreadID = "connection-fast-path"
        return model
    }

    static func emptyModel() -> CodexMobileViewModel {
        let model = CodexMobileViewModel(
            discovery: .preview,
            endpointCache: .preview,
            client: .preview(threads: [], projects: [])
        )
        model.phase = .connected(
            CodexServerEndpoint(
                name: "John Doe's MacBook Pro",
                host: "john-doe-macbook-pro.local",
                port: 8765
            )
        )
        return model
    }

    static func loadingModel() -> CodexMobileViewModel {
        let model = emptyModel()
        model.isRefreshing = true
        return model
    }

    static func previewThread(
        id: String,
        preview: String,
        cwd: String,
        updatedAt: Date,
        activeTurnID: String? = nil
    ) -> CodexThread {
        thread(
            id: id,
            preview: preview,
            cwd: cwd,
            updatedAt: updatedAt,
            activeTurnID: activeTurnID
        )
    }

    private static func thread(
        id: String,
        preview: String,
        cwd: String,
        updatedAt: Date,
        activeTurnID: String? = nil
    ) -> CodexThread {
        CodexThread(
            id: id,
            preview: preview,
            cwd: cwd,
            modelProvider: "openai",
            source: "preview",
            activeTurnID: activeTurnID,
            createdAt: updatedAt.addingTimeInterval(-3_600),
            updatedAt: updatedAt,
            turns: []
        )
    }

}

private extension CodexServiceDiscoveryClient {
    static var preview: Self {
        var client = Self()
        client.discover = { _ in [] }
        client.discoverFirst = { _ in nil }
        client.stop = {}
        return client
    }
}

private extension CodexEndpointCacheClient {
    static var preview: Self {
        var client = Self()
        client.load = { nil }
        client.save = { _ in }
        client.clear = {}
        return client
    }
}

private extension CodexServerClient {
    static func preview(
        threads: [CodexThread],
        projects: [CodexProject]
    ) -> Self {
        var client = Self()
        client.connect = { _, _ in }
        client.disconnect = {}
        client.listModels = { _ in [] }
        client.readConfig = { _ in
            CodexConfigSnapshot(
                model: nil,
                modelProvider: nil,
                reasoningEffort: nil
            )
        }
        client.setDefaults = { _, _ in }
        client.listThreads = { cwd in
            guard let cwd else {
                return threads
            }
            return threads.filter { $0.cwd == cwd }
        }
        client.listProjects = { projects }
        client.readThread = { threadID in
            guard let thread = threads.first(where: { $0.id == threadID }) ?? threads.first else {
                throw DashboardPreviewError()
            }
            return thread
        }
        client.archiveThread = { _ in }
        client.deleteThread = { _ in }
        client.resumeThread = { _, _, _ in
            throw DashboardPreviewError()
        }
        client.startThread = { _, _, _ in
            throw DashboardPreviewError()
        }
        client.startTurn = { _, _, _, _, _ in
            CodexTurn(id: "preview-turn", status: "completed", items: [])
        }
        client.steerTurn = { _, expectedTurnID, _ in expectedTurnID }
        return client
    }
}

private struct DashboardPreviewError: Error {}

#Preview("Dashboard") {
    NavigationStack {
        DashboardView(model: DashboardPreviewData.populatedModel())
    }
}

#Preview("Dashboard Empty") {
    NavigationStack {
        DashboardView(model: DashboardPreviewData.emptyModel())
    }
}

#Preview("Dashboard Loading") {
    NavigationStack {
        DashboardView(model: DashboardPreviewData.loadingModel())
    }
}

#Preview("Thread Rows") {
    VStack(alignment: .leading, spacing: 12) {
        ThreadRow(
            thread: DashboardPreviewData.previewThread(
                id: "selected-row",
                preview: "Selected row keeps the title aligned while showing a leading blue marker",
                cwd: "/Users/john/Developer/ExampleApp/iOS/ExampleMobile",
                updatedAt: Date.now.addingTimeInterval(-40 * 60)
            ),
            isProcessing: false,
            isSelected: true
        ) {} archive: {} delete: {}

        ThreadRow(
            thread: DashboardPreviewData.previewThread(
                id: "plain-row",
                preview: "Plain row has the same title alignment and no leading marker",
                cwd: "/Users/john/Developer/ExampleApp/iOS/ExampleMobile",
                updatedAt: Date.now.addingTimeInterval(-2 * 24 * 60 * 60)
            ),
            isProcessing: true,
            isSelected: false
        ) {} archive: {} delete: {}
    }
    .padding(24)
    .frame(width: 390)
    .background(Color(.systemGroupedBackground))
}
