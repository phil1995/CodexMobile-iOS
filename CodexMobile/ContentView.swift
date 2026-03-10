import SwiftUI

// MARK: - Root View

struct ContentView: View {
    @State private var viewModel = CodexMobileViewModel()
    @State private var showConnectionDetails = false

    var body: some View {
        NavigationStack {
            DashboardView(
                viewModel: viewModel,
                showConnectionDetails: $showConnectionDetails
            )
            .navigationTitle("Codex Chat")
            .toolbarTitleDisplayMode(.inline)
        }
        .sheet(isPresented: $showConnectionDetails) {
            ConnectionDetailsSheetView(
                viewModel: viewModel,
                isPresented: $showConnectionDetails
            )
        }
        .task {
            viewModel.startDiscovery()
        }
    }
}

#Preview {
    ContentView()
}
