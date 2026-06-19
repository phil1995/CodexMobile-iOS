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
                .toolbar {
                    ConnectedNavigationToolbar(subtitle: model.connectedComputerName)
                }
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            ThreadConversationView(model: model)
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

    private func showConversation() {
        columnVisibility = .all
        preferredCompactColumn = .detail
    }
}
private struct ConnectedNavigationToolbar: ToolbarContent {
    let subtitle: String

    var body: some ToolbarContent {
        ToolbarItem(placement: .title) {
            Text(verbatim: "CodexMobile")
        }

        ToolbarItem(placement: .subtitle) {
            Text(verbatim: subtitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}


#Preview {
    ContentView(model: CodexMobileViewModel())
}
