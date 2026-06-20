import CodexConnectionKit
import SwiftUI

@main
struct CodexMobileApp: App {
    @State private var model = CodexMobileViewModel()

    init() {
        CodexLog.configure()
        CodexLog.info("[app] CodexMobile launched")
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
