import SwiftUI

struct ContentView: View {
    @State private var viewModel = CodexMobileViewModel()
    @State private var draftMessage = ""
    @State private var showConnectionDetails = false

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.05, green: 0.11, blue: 0.20), Color(red: 0.11, green: 0.31, blue: 0.29)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        sessionCard
                        projectsCard
                        threadsCard
                        conversationCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 20)
                }
            }
            .navigationTitle("Codex Chat")
            .toolbarTitleDisplayMode(.inline)
        }
        .sheet(isPresented: $showConnectionDetails) {
            connectionSheet
        }
        .task {
            viewModel.startDiscovery()
        }
    }

    private var sessionCard: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Mac Session")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                        Text(viewModel.selectedServiceLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    statusBadge
                }

                if viewModel.services.isEmpty {
                    Text("No codexmobile services found yet.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Connected Mac", selection: Binding<DiscoveredService.ID?>(
                        get: { viewModel.selectedServiceID },
                        set: { viewModel.selectedServiceID = $0 }
                    )) {
                        ForEach(viewModel.services) { service in
                            Text("\(service.name) (\(service.host):\(service.port))")
                                .tag(Optional(service.id))
                        }
                    }
                    .pickerStyle(.menu)
                }

                HStack(spacing: 10) {
                    Button("Discover") {
                        viewModel.startDiscovery()
                    }
                    .buttonStyle(.bordered)

                    Button("Connect") {
                        Task { await viewModel.connectAndListThreads() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.12, green: 0.62, blue: 0.47))
                    Button("Connection") {
                        showConnectionDetails = true
                    }
                    .buttonStyle(.bordered)
                }

                if viewModel.usageSnapshot == nil {
                    statusLine(label: "Usage", status: viewModel.usageStatus)
                }

                if let limits = viewModel.rateLimitsSnapshot {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rate limits")
                            .font(.caption.weight(.semibold))
                        rateLimitSummary(title: "5h", window: limits.fiveHour)
                        rateLimitSummary(title: "Weekly", window: limits.weekly)
                    }
                } else {
                    statusLine(label: "Rate limits", status: viewModel.rateLimitsStatus)
                }
            }
        }
    }

    private var projectsCard: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Projects")
                    .font(.headline)

                if viewModel.projects.isEmpty {
                    Text("Connect to load project folders (CWDs).")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(viewModel.projects) { project in
                                projectChip(
                                    title: projectDisplayName(for: project.cwd),
                                    count: project.threadCount,
                                    isSelected: viewModel.selectedProjectCWD == project.cwd
                                ) {
                                    viewModel.selectProject(project.cwd)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var threadsCard: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Threads")
                    .font(.headline)

                if viewModel.filteredThreads.isEmpty {
                    Text("No threads in this project.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.filteredThreads) { thread in
                        Button {
                            viewModel.selectThread(thread.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(displayTitle(for: thread))
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text(thread.cwd ?? "Unknown CWD")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(thread.id.prefix(6))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .background(
                                isThreadSelected(thread)
                                ? AnyShapeStyle(Color(red: 0.10, green: 0.55, blue: 0.43).opacity(0.25))
                                : AnyShapeStyle(.ultraThinMaterial),
                                in: RoundedRectangle(cornerRadius: 12)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var conversationCard: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Text("Conversation")
                    .font(.headline)

                if let thread = viewModel.selectedThread {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayTitle(for: thread))
                                .font(.subheadline.weight(.semibold))
                            Text(thread.cwd ?? "Unknown CWD")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(thread.id)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        messageBubble(
                            "Connected to this thread. Full message sync and send actions are the next integration step."
                        )
                        if let updatedAt = thread.updatedAt {
                            messageBubble("Last updated: \(updatedAt)")
                        }
                    }

                    HStack(spacing: 10) {
                        TextField("Message \(displayTitle(for: thread))", text: $draftMessage)
                            .textFieldStyle(.roundedBorder)

                        Button("Send") {
                            draftMessage = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    Text("Select a thread to start chatting.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var connectionSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    statPill(
                        title: "REST",
                        value: viewModel.restStatus,
                        isLoading: isLoadingStatus(viewModel.restStatus)
                    )
                    statPill(
                        title: "Usage",
                        value: viewModel.usageStatus,
                        isLoading: isLoadingStatus(viewModel.usageStatus)
                    )
                    statPill(
                        title: "Rate limits",
                        value: viewModel.rateLimitsStatus,
                        isLoading: isLoadingStatus(viewModel.rateLimitsStatus)
                    )
                    statPill(
                        title: "thread/list",
                        value: viewModel.threadListStatus,
                        isLoading: isLoadingStatus(viewModel.threadListStatus)
                    )
                    if let endpoint = viewModel.connectedEndpoint {
                        Text("WS endpoint: \(endpoint)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if let endpoint = viewModel.restConnectedEndpoint {
                        Text("REST endpoint: \(endpoint)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    if !viewModel.restAttempts.isEmpty {
                        Text("REST Attempts")
                            .font(.headline)
                        ForEach(viewModel.restAttempts, id: \.self) { attempt in
                            Text("\(attempt.host):\(attempt.port)\(attempt.path): \(attempt.status)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let usage = viewModel.usageSnapshot {
                        Text("Usage")
                            .font(.headline)
                        Text("Sessions: \(usage.sessionCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !usage.updatedAt.isEmpty {
                            Text("Updated: \(usage.updatedAt)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(Array(usage.sessions.enumerated()), id: \.offset) { _, session in
                            let threadID = session.threadID ?? "unknown"
                            let total = session.totalTokens.map(String.init) ?? "n/a"
                            Text("\(threadID): total=\(total) in=\(session.inputTokens ?? 0) out=\(session.outputTokens ?? 0)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let limits = viewModel.rateLimitsSnapshot {
                        Text("Rate Limits")
                            .font(.headline)
                        rateLimitSummary(title: "5h", window: limits.fiveHour)
                        rateLimitSummary(title: "Weekly", window: limits.weekly)
                        Text(limits.rawJSON)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    if !viewModel.hostAttempts.isEmpty {
                        Text("WS Attempts")
                            .font(.headline)
                        ForEach(viewModel.hostAttempts, id: \.self) { attempt in
                            Text("\(attempt.host):\(attempt.port): \(attempt.status)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !viewModel.diagnostics.isEmpty {
                        Text("Diagnostics")
                            .font(.headline)
                        ForEach(Array(viewModel.diagnostics.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("Connection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        showConnectionDetails = false
                    }
                }
            }
        }
    }

    private var statusBadge: some View {
        let color: Color = {
            switch viewModel.connectionState {
            case .connected:
                return .green
            case .connecting:
                return .yellow
            case .failed:
                return .red
            case .idle:
                return .gray
            }
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(viewModel.connectionState.label)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.thinMaterial, in: Capsule())
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func statPill(title: String, value: String, isLoading: Bool = false) -> some View {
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

    private func displayTitle(for thread: SessionThread) -> String {
        guard let preview = thread.preview?.trimmingCharacters(in: .whitespacesAndNewlines), !preview.isEmpty else {
            return "Untitled"
        }
        return preview
    }

    private func isThreadSelected(_ thread: SessionThread) -> Bool {
        viewModel.selectedThread?.id == thread.id
    }

    private func projectChip(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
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

    private func messageBubble(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func statusLine(label: String, status: String) -> some View {
        HStack(spacing: 8) {
            Text("\(label):")
                .font(.caption)
                .foregroundStyle(.secondary)
            if isLoadingStatus(status) {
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

    private func rateLimitSummary(title: String, window: RESTRateLimitWindow?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(formatRateLimit(window))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let fraction = rateLimitFraction(window) {
                ProgressView(value: fraction)
                    .tint(rateLimitTint(fraction: fraction))
            } else {
                ProgressView(value: 0)
                    .tint(.gray.opacity(0.35))
            }

            if let resetText = resetDescription(window?.resetAt) {
                Text(resetText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func rateLimitFraction(_ window: RESTRateLimitWindow?) -> Double? {
        guard let window,
              let used = window.used,
              let limit = window.limit,
              limit > 0 else {
            return nil
        }
        let fraction = Double(used) / Double(limit)
        return min(max(fraction, 0), 1)
    }

    private func rateLimitTint(fraction: Double) -> Color {
        if fraction < 0.6 {
            return .green
        }
        if fraction < 0.85 {
            return .yellow
        }
        return .red
    }

    private func isLoadingStatus(_ value: String) -> Bool {
        value.localizedCaseInsensitiveContains("running")
            || value.localizedCaseInsensitiveContains("loading")
            || value.localizedCaseInsensitiveContains("fetching")
    }

    private func resetDescription(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("in ") {
            return "Resets \(raw)"
        }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsedDate = parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        guard let parsedDate else {
            return "Resets \(raw)"
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "Resets \(formatter.localizedString(for: parsedDate, relativeTo: Date()))"
    }

    private func projectDisplayName(for cwd: String) -> String {
        if cwd == "Unknown CWD" {
            return "Unknown Project"
        }

        let base = projectBaseName(from: cwd)
        let duplicates = viewModel.projects.filter { projectBaseName(from: $0.cwd) == base }
        guard duplicates.count > 1 else {
            return base
        }

        let parent = URL(fileURLWithPath: cwd).deletingLastPathComponent().lastPathComponent
        if parent.isEmpty {
            return base
        }
        return "\(base) (\(parent))"
    }

    private func projectBaseName(from cwd: String) -> String {
        guard cwd != "Unknown CWD" else {
            return "Unknown Project"
        }
        let path = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            return "Unknown Project"
        }
        let base = URL(fileURLWithPath: path).lastPathComponent
        return base.isEmpty ? path : base
    }

    private func formatRateLimit(_ window: RESTRateLimitWindow?) -> String {
        guard let window else {
            return "n/a"
        }
        if let used = window.used, let limit = window.limit, limit == 100 {
            return "\(used)% used"
        }
        let used = window.used.map(String.init) ?? "?"
        let limit = window.limit.map(String.init) ?? "?"
        return "\(used)/\(limit)"
    }
}

#Preview {
    ContentView()
}
