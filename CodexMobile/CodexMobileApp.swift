import SwiftUI

@main
struct CodexMobileApp: App {
    @State private var model = CodexMobileViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
