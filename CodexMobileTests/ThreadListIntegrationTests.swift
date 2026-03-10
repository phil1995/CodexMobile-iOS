import Foundation
import Testing
@testable import CodexMobile

private struct BonjourDiscoveredService {
    let name: String
    let host: String
    let port: Int
}

private final class BonjourServiceProbe: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var resolved: [BonjourDiscoveredService] = []

    func discover(type: String, domain: String, timeout: TimeInterval) -> [BonjourDiscoveredService] {
        browser.delegate = self
        browser.searchForServices(ofType: type, inDomain: domain)

        let stopDate = Date().addingTimeInterval(timeout)
        while Date() < stopDate {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }

        browser.stop()
        return resolved
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 2)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName, sender.port > 0 else {
            return
        }

        let cleanedHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if resolved.contains(where: { $0.host == cleanedHost && $0.port == sender.port }) {
            return
        }

        resolved.append(
            BonjourDiscoveredService(
                name: sender.name,
                host: cleanedHost,
                port: sender.port
            )
        )
    }
}

@MainActor
struct ThreadListIntegrationTests {
    @Test
    func listsThreadsFromRunningServer() async throws {
        
        for try await event in await ItemEventStreamService().openStream(urlString: "127.0.0.1", port: 8787) {
            print("event: \(event)")
        }
        
        return
        let env = ProcessInfo.processInfo.environment
        let timeout = Double(env["CODEX_TEST_BONJOUR_TIMEOUT"] ?? "") ?? 4.0
        let serviceType = env["CODEX_TEST_BONJOUR_TYPE"] ?? "_codexmobile._tcp."
        let domain = env["CODEX_TEST_BONJOUR_DOMAIN"] ?? "local."

        let probe = BonjourServiceProbe()
        let discovered = probe.discover(type: serviceType, domain: domain, timeout: timeout)

        let endpoints: [BonjourDiscoveredService] = {
            if !discovered.isEmpty {
                return discovered
            }

            guard
                let manualHost = env["CODEX_TEST_WS_HOST"],
                let manualPort = Int(env["CODEX_TEST_WS_PORT"] ?? ""),
                manualPort > 0
            else {
                return []
            }

            return [BonjourDiscoveredService(name: "manual", host: manualHost, port: manualPort)]
        }()

        if endpoints.isEmpty {
            assertionFailure("No Bonjour services found for \(serviceType). Set CODEX_TEST_WS_HOST/CODEX_TEST_WS_PORT for a manual endpoint.")
        }

        var failures: [String] = []
        for endpoint in endpoints {
            do {
                let result = try await CodexThreadListChecker.run(
                    hosts: [endpoint.host],
                    port: endpoint.port,
                    clientName: "CodexMobileTests",
                    resumeFirstThread: false,
                    timeout: 6
                )

                #expect(result.connectedHost == endpoint.host)
                #expect(result.port == endpoint.port)
                for thread in result.threads {
                    #expect(!thread.id.isEmpty)
                }
                return
            } catch {
                failures.append("\(endpoint.name) \(endpoint.host):\(endpoint.port) -> \(error.localizedDescription)")
            }
        }

        throw NSError(
            domain: "ThreadListIntegrationTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "No discovered endpoint succeeded. Attempts: \(failures.joined(separator: "; "))"]
        )
    }
}
