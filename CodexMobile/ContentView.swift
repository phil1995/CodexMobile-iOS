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
            await model.bootstrap()
        }
    }
}

#Preview {
    ContentView(model: CodexMobileViewModel())
}
