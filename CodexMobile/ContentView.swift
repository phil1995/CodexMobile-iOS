import Foundation
import SwiftUI

struct ContentView: View {
    @Bindable var model: CodexMobileViewModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar

    var body: some View {
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $preferredCompactColumn
        ) {
            DashboardView(model: model, showConversation: showConversation)
                .navigationTitle("Codex")
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            ThreadConversationView(model: model, showSidebar: showSidebar)
        }
        .navigationSplitViewStyle(.balanced)
        .task {
            guard !isRunningPreview else {
                return
            }
            await model.bootstrap()
        }
    }

    private var isRunningPreview: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    private func showSidebar() {
        columnVisibility = .all
        preferredCompactColumn = .sidebar
    }

    private func showConversation() {
        columnVisibility = .all
        preferredCompactColumn = .detail
    }
}

#Preview {
    ContentView(model: CodexMobileViewModel())
}
