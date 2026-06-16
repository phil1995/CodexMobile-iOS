import Foundation
import SwiftUI

struct ContentView: View {
    @Bindable var model: CodexMobileViewModel

    var body: some View {
        NavigationSplitView {
            DashboardView(model: model)
                .navigationTitle("Codex")
        } detail: {
            ThreadConversationView(model: model)
        }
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
}

#Preview {
    ContentView(model: CodexMobileViewModel())
}
