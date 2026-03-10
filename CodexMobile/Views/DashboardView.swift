import SwiftUI

// MARK: - Dashboard

struct DashboardView: View {
    @Bindable var viewModel: CodexMobileViewModel
    @Binding var showConnectionDetails: Bool

    var body: some View {
        ZStack {
            CodexBackgroundGradient()

            ScrollView {
                VStack(spacing: 16) {
                    SessionCardView(
                        viewModel: viewModel,
                        showConnectionDetails: $showConnectionDetails
                    )
                    ProjectsCardView(viewModel: viewModel)
                    ThreadsCardView(viewModel: viewModel)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
        }
    }
}

// MARK: - Dashboard Cards

struct SessionCardView: View {
    @Bindable var viewModel: CodexMobileViewModel
    @Binding var showConnectionDetails: Bool

    var body: some View {
        GlassCard {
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
                    ConnectionStatusBadgeView(state: viewModel.connectionState)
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
                    StatusLineView(label: "Usage", status: viewModel.usageStatus)
                }

                if let limits = viewModel.rateLimitsSnapshot {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rate limits")
                            .font(.caption.weight(.semibold))
                        RateLimitSummaryView(title: "5h", window: limits.fiveHour)
                        RateLimitSummaryView(title: "Weekly", window: limits.weekly)
                    }
                } else {
                    StatusLineView(label: "Rate limits", status: viewModel.rateLimitsStatus)
                }
            }
        }
    }
}

struct ProjectsCardView: View {
    @Bindable var viewModel: CodexMobileViewModel

    var body: some View {
        GlassCard {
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
                                ProjectChipView(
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

    private func projectDisplayName(for cwd: String) -> String {
        if cwd == "Unknown CWD" {
            return "Unknown Project"
        }

        let base = ContentViewFormatting.projectBaseName(from: cwd)
        let duplicates = viewModel.projects.filter {
            ContentViewFormatting.projectBaseName(from: $0.cwd) == base
        }
        guard duplicates.count > 1 else {
            return base
        }

        let parent = URL(fileURLWithPath: cwd).deletingLastPathComponent().lastPathComponent
        if parent.isEmpty {
            return base
        }
        return "\(base) (\(parent))"
    }
}

struct ThreadsCardView: View {
    @Bindable var viewModel: CodexMobileViewModel

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Threads")
                    .font(.headline)

                if viewModel.filteredThreads.isEmpty {
                    Text("No threads in this project.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.filteredThreads) { thread in
                        NavigationLink {
                            ThreadConversationView(
                                viewModel: viewModel,
                                thread: thread,
                                title: ContentViewFormatting.displayTitle(for: thread)
                            )
                            .onAppear {
                                viewModel.selectThread(thread.id)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ContentViewFormatting.displayTitle(for: thread))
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
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
