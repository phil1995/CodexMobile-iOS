import SwiftUI

// MARK: - Connection Details

struct ConnectionDetailsSheetView: View {
    @Bindable var viewModel: CodexMobileViewModel
    @Binding var isPresented: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    StatusPillView(
                        title: "REST",
                        value: viewModel.restStatus,
                        isLoading: ContentViewFormatting.isLoadingStatus(viewModel.restStatus)
                    )
                    StatusPillView(
                        title: "Usage",
                        value: viewModel.usageStatus,
                        isLoading: ContentViewFormatting.isLoadingStatus(viewModel.usageStatus)
                    )
                    StatusPillView(
                        title: "Rate limits",
                        value: viewModel.rateLimitsStatus,
                        isLoading: ContentViewFormatting.isLoadingStatus(viewModel.rateLimitsStatus)
                    )
                    StatusPillView(
                        title: "thread/list",
                        value: viewModel.threadListStatus,
                        isLoading: ContentViewFormatting.isLoadingStatus(viewModel.threadListStatus)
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
                        RateLimitSummaryView(title: "5h", window: limits.fiveHour)
                        RateLimitSummaryView(title: "Weekly", window: limits.weekly)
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
                        isPresented = false
                    }
                }
            }
        }
    }
}
