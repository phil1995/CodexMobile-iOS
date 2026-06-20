import CodexConnectionKit
import Foundation

@main
struct CodexConnectionCLI {
    static func main() async {
        CodexLog.configure()

        let discovery = CodexServiceDiscovery()
        let endpoints = await discovery.discover(timeout: 4)
        guard let endpoint = endpoints.first else {
            print("No codexmobile Bonjour services found.")
            Foundation.exit(1)
        }

        let client = CodexClient()
        do {
            try await client.connect(to: endpoint)
            let threads = try await client.listThreads()
            let models = try await client.listModels()
            print("Connected to \(endpoint.host):\(endpoint.port)")
            print("Threads: \(threads.count)")
            print("Models: \(models.count)")
            await client.disconnect()
        } catch {
            print("Failed: \(error.localizedDescription)")
            Foundation.exit(1)
        }
    }
}
