import Darwin
import Foundation
import Observation
import OSLog

struct RESTProbeAttempt: Sendable, Hashable {
    let host: String
    let port: Int
    let path: String
    let status: String
}

struct RESTUsageSession: Decodable, Sendable, Hashable {
    let threadID: String?
    let inputTokens: Int?
    let outputTokens: Int?
    let reasoningTokens: Int?
    let totalTokens: Int?

    enum CodingKeys: String, CodingKey {
        case threadID
        case sessionID
        case inputTokens
        case outputTokens
        case reasoningTokens
        case totalTokens
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID)
            ?? container.decodeIfPresent(String.self, forKey: .sessionID)
        inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens)
        outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens)
        reasoningTokens = try container.decodeIfPresent(Int.self, forKey: .reasoningTokens)
        totalTokens = try container.decodeIfPresent(Int.self, forKey: .totalTokens)
    }
}

struct RESTUsageSnapshot: Decodable, Sendable, Hashable {
    let updatedAt: String
    let sessionCount: Int
    let sessions: [RESTUsageSession]

    enum CodingKeys: String, CodingKey {
        case updatedAt
        case sessionCount
        case sessions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        sessions = try container.decodeIfPresent([RESTUsageSession].self, forKey: .sessions) ?? []
        sessionCount = try container.decodeIfPresent(Int.self, forKey: .sessionCount) ?? sessions.count
    }
}

struct RESTRateLimitWindow: Sendable, Hashable {
    let used: Int?
    let limit: Int?
    let remaining: Int?
    let resetAt: String?
}

struct RESTRateLimitsSnapshot: Sendable, Hashable {
    let weekly: RESTRateLimitWindow?
    let fiveHour: RESTRateLimitWindow?
    let rawJSON: String
}

private struct RESTRateLimitCandidate: Hashable {
    let label: String?
    let window: RESTRateLimitWindow
    let windowSeconds: Int?
}

struct DiscoveredService: Identifiable, Hashable {
    let name: String
    let host: String
    let port: Int
    let connectionHosts: [String]

    var id: String { "\(name)-\(host)-\(port)" }

    func wsURL(for endpointHost: String) -> URL? {
        URL(string: "ws://\(Self.wsURLHostLiteral(from: endpointHost)):\(port)")
    }

    func httpBaseURL(for endpointHost: String, port: Int) -> URL? {
        URL(string: "http://\(Self.wsURLHostLiteral(from: endpointHost)):\(port)")
    }

    static func wsURLHostLiteral(from host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("[") && value.hasSuffix("]") {
            value.removeFirst()
            value.removeLast()
        }
        value = value.replacingOccurrences(of: "%", with: "%25")
        if value.contains(":") {
            return "[\(value)]"
        }
        return value
    }
}

struct SessionThread: Decodable, Identifiable, Hashable {
    let id: String
    let title: String?
    let preview: String?
    let cwd: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case preview
        case cwd
        case updatedAt = "updated_at"
    }
}

struct ProjectSummary: Identifiable, Hashable {
    let cwd: String
    let threadCount: Int

    var id: String { cwd }
}

enum ConnectionState: Equatable {
    case idle
    case connecting
    case connected
    case failed(String)

    var label: String {
        switch self {
        case .idle:
            return "Idle"
        case .connecting:
            return "Connecting"
        case .connected:
            return "Connected"
        case .failed:
            return "Failed"
        }
    }
}

@MainActor
@Observable
final class CodexMobileViewModel: NSObject {
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "CodexMobile",
        category: "CodexMobileViewModel"
    )

    private(set) var services: [DiscoveredService] = []
    var selectedServiceID: DiscoveredService.ID?
    var selectedProjectCWD: String?
    var selectedThreadID: SessionThread.ID?
    private(set) var connectionState: ConnectionState = .idle
    private(set) var restStatus: String = "Not checked"
    private(set) var restConnectedEndpoint: String?
    private(set) var restAttempts: [RESTProbeAttempt] = []
    private(set) var usageStatus: String = "Not fetched"
    private(set) var usageSnapshot: RESTUsageSnapshot?
    private(set) var rateLimitsStatus: String = "Not fetched"
    private(set) var rateLimitsSnapshot: RESTRateLimitsSnapshot?
    private(set) var threadListStatus: String = "Not checked"
    private(set) var threads: [SessionThread] = []
    private(set) var resumedThreadID: String?
    private(set) var connectedEndpoint: String?
    private(set) var hostAttempts: [ThreadListCheckAttempt] = []
    private(set) var diagnostics: [String] = []

    @ObservationIgnored private let browser = NetServiceBrowser()
    @ObservationIgnored private var netServices: [NetService] = []
    @ObservationIgnored private var autoConnectTask: Task<Void, Never>?

    override init() {
        super.init()
        browser.delegate = self
    }

    deinit {
        autoConnectTask?.cancel()
        browser.stop()
    }

    var selectedService: DiscoveredService? {
        services.first { $0.id == selectedServiceID }
    }

    var projects: [ProjectSummary] {
        let grouped = Dictionary(grouping: threads) { thread in
            let cwd = thread.cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return cwd.isEmpty ? "Unknown CWD" : cwd
        }

        return grouped
            .map { ProjectSummary(cwd: $0.key, threadCount: $0.value.count) }
            .sorted {
                $0.cwd.localizedCaseInsensitiveCompare($1.cwd) == .orderedAscending
            }
    }

    var filteredThreads: [SessionThread] {
        guard let selectedProjectCWD, !selectedProjectCWD.isEmpty else {
            return threads
        }
        return threads.filter {
            let cwd = $0.cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (cwd.isEmpty ? "Unknown CWD" : cwd) == selectedProjectCWD
        }
    }

    var selectedThread: SessionThread? {
        guard let selectedThreadID else {
            return filteredThreads.first
        }
        return filteredThreads.first(where: { $0.id == selectedThreadID }) ?? filteredThreads.first
    }

    var selectedServiceLabel: String {
        guard let service = selectedService else {
            return "No service selected"
        }
        return "\(service.name) (\(service.host):\(service.port))"
    }

    var accessMethods: [String] {
        [
            "initialize",
            "initialized",
            "thread/list",
            "thread/resume"
        ]
    }

    var candidateWSURLs: [String] {
        guard let service = selectedService else {
            return []
        }
        let hosts = wsHostCandidates(for: service)
        let ports = wsPortCandidates(for: service)
        return ports.flatMap { port in
            hosts.map { host in
                "ws://\(DiscoveredService.wsURLHostLiteral(from: host)):\(port)"
            }
        }
    }

    var candidateHTTPURLs: [String] {
        guard let service = selectedService else {
            return []
        }
        let hosts = hostCandidates(for: service)
        let ports = restPortCandidates(for: service)
        return ports.flatMap { port in
            hosts.map { host in
                "http://\(DiscoveredService.wsURLHostLiteral(from: host)):\(port)"
            }
        }
    }

    var usageTotalTokens: Int? {
        guard let snapshot = usageSnapshot else {
            return nil
        }
        let totals = snapshot.sessions.compactMap(\.totalTokens)
        guard !totals.isEmpty else {
            return nil
        }
        return totals.reduce(0, +)
    }

    func startDiscovery() {
        logger.info("Starting Bonjour discovery for service type _codexmobile._tcp.")
        autoConnectTask?.cancel()
        services = []
        selectedServiceID = nil
        netServices = []
        browser.stop()
        browser.searchForServices(ofType: "_codexmobile._tcp.", inDomain: "local.")
        restStatus = "Not checked"
        restConnectedEndpoint = nil
        restAttempts = []
        usageStatus = "Not fetched"
        usageSnapshot = nil
        rateLimitsStatus = "Not fetched"
        rateLimitsSnapshot = nil
        threadListStatus = "Not checked"
        connectedEndpoint = nil
        hostAttempts = []
        selectedProjectCWD = nil
        selectedThreadID = nil
        appendDiagnostic("Searching _codexmobile._tcp. on local.")
    }

    func refreshAll() {
        Task {
            await connectAndListThreads()
        }
    }

    func runRESTProbe() async {
        guard let service = selectedService else {
            restStatus = "No service selected"
            usageStatus = "No service selected"
            rateLimitsStatus = "No service selected"
            logger.warning("REST probe skipped: no selected service")
            return
        }

        restStatus = "Running"
        restConnectedEndpoint = nil
        restAttempts = []
        usageStatus = "Running"
        usageSnapshot = nil
        rateLimitsStatus = "Running"
        rateLimitsSnapshot = nil

        let hosts = hostCandidates(for: service)
        let hostList = hosts.joined(separator: ",")
        let ports = restPortCandidates(for: service)
        let portList = ports.map(String.init).joined(separator: ",")
        logger.info(
            "Starting REST probe service=\(service.name, privacy: .public) wsPort=\(service.port) restPorts=\(portList, privacy: .public) candidates=\(hostList, privacy: .public)"
        )

        for restPort in ports {
            for host in hosts {
                guard let baseURL = service.httpBaseURL(for: host, port: restPort) else {
                    restAttempts.append(RESTProbeAttempt(host: host, port: restPort, path: "/", status: "invalid URL"))
                    continue
                }

                do {
                    let healthURL = baseURL.appending(path: "health")
                    let healthResult = try await performGET(healthURL)
                    let healthStatus = healthResult.statusCode
                    restAttempts.append(RESTProbeAttempt(host: host, port: restPort, path: "/health", status: "HTTP \(healthStatus)"))
                    if healthStatus != 200 {
                        continue
                    }

                    let usageURL = baseURL.appending(path: "usage")
                    let usageResult = try await performGET(usageURL)
                    let usageHTTPStatus = usageResult.statusCode
                    restAttempts.append(RESTProbeAttempt(host: host, port: restPort, path: "/usage", status: "HTTP \(usageHTTPStatus)"))

                    restConnectedEndpoint = baseURL.absoluteString
                    if usageHTTPStatus == 200 {
                        if let snapshot = parseUsageSnapshot(from: usageResult.data) {
                            usageSnapshot = snapshot
                            usageStatus = "Fetched (\(snapshot.sessionCount) sessions)"
                            let totalText = usageTotalTokens.map(String.init) ?? "n/a"
                            appendDiagnostic("Usage fetched: sessions=\(snapshot.sessionCount) totalTokens=\(totalText)")
                        } else {
                            usageStatus = "Fetched (invalid payload)"
                            appendDiagnostic("Usage fetched but payload was invalid")
                        }
                        restStatus = "Passed (/health + /usage)"
                        appendDiagnostic("REST ok: \(host):\(restPort) /health=200 /usage=200")
                    } else {
                        usageStatus = "Unavailable (HTTP \(usageHTTPStatus))"
                        restStatus = "Passed (/health only)"
                        appendDiagnostic("REST partial: \(host):\(restPort) /health=200 /usage=\(usageHTTPStatus)")
                    }

                    var rateLimitsHTTPStatusDescription = "not requested"
                    do {
                        let rateLimitsURL = baseURL.appending(path: "rate-limits")
                        let rateLimitsResult = try await performGET(rateLimitsURL)
                        let rateLimitsHTTPStatus = rateLimitsResult.statusCode
                        rateLimitsHTTPStatusDescription = "\(rateLimitsHTTPStatus)"
                        restAttempts.append(RESTProbeAttempt(host: host, port: restPort, path: "/rate-limits", status: "HTTP \(rateLimitsHTTPStatus)"))

                        if rateLimitsHTTPStatus == 200 {
                            if let limits = parseRateLimitsSnapshot(from: rateLimitsResult.data) {
                                rateLimitsSnapshot = limits
                                let hasWeekly = limits.weekly != nil
                                let hasFiveHour = limits.fiveHour != nil
                                if hasWeekly || hasFiveHour {
                                    rateLimitsStatus = "Fetched"
                                } else {
                                    rateLimitsStatus = "Fetched (unrecognized shape)"
                                    let rawSnippet = limits.rawJSON
                                        .replacingOccurrences(of: "\n", with: " ")
                                        .prefix(220)
                                    appendDiagnostic("Rate limits raw: \(rawSnippet)")
                                }
                                appendDiagnostic("Rate limits fetched: weekly=\(hasWeekly) 5h=\(hasFiveHour)")
                            } else {
                                rateLimitsStatus = "Fetched (invalid payload)"
                                appendDiagnostic("Rate limits fetched but payload was invalid")
                            }
                        } else {
                            rateLimitsStatus = "Unavailable (HTTP \(rateLimitsHTTPStatus))"
                        }
                    } catch {
                        rateLimitsStatus = "Failed (\(error.localizedDescription))"
                        restAttempts.append(RESTProbeAttempt(host: host, port: restPort, path: "/rate-limits", status: "failed: \(error.localizedDescription)"))
                        appendDiagnostic("Rate limits request failed: \(error.localizedDescription)")
                        logger.error(
                            "Rate limits fetch failed host=\(host, privacy: .public) port=\(restPort) error=\(error.localizedDescription, privacy: .public)"
                        )
                    }
                    logger.info(
                        "REST probe passed host=\(host, privacy: .public) port=\(restPort) health=\(healthStatus) usage=\(usageHTTPStatus) rateLimits=\(rateLimitsHTTPStatusDescription, privacy: .public)"
                    )
                    return
                } catch {
                    restAttempts.append(RESTProbeAttempt(host: host, port: restPort, path: "/probe", status: "failed: \(error.localizedDescription)"))
                    logger.error("REST probe host failed host=\(host, privacy: .public) port=\(restPort) error=\(error.localizedDescription, privacy: .public)")
                }
            }
        }

        restStatus = "Failed"
        usageStatus = "Failed"
        rateLimitsStatus = "Failed"
        appendDiagnostic("REST failed on all hosts")
        let attemptsText = restAttempts.map { "\($0.host):\($0.port)\($0.path)=\($0.status)" }.joined(separator: ";")
        logger.error("REST probe failed for all hosts attempts=\(attemptsText, privacy: .public)")
    }

    func connectAndListThreads() async {
        guard let service = selectedService else {
            connectionState = .failed("No service selected")
            logger.error("Thread/list check failed before start: no selected service")
            return
        }

        resumedThreadID = nil
        connectedEndpoint = nil
        hostAttempts = []
        connectionState = .connecting
        threadListStatus = "Running"

        let hosts = wsHostCandidates(for: service)
        let ports = wsPortCandidates(for: service)
        let hostList = hosts.joined(separator: ",")
        let portList = ports.map(String.init).joined(separator: ",")
        logger.info(
            "Starting thread/list check service=\(service.name, privacy: .public) host=\(service.host, privacy: .public) wsPorts=\(portList, privacy: .public) candidates=\(hostList, privacy: .public)"
        )
        var aggregatedAttempts: [ThreadListCheckAttempt] = []
        var lastError: Error?

        for wsPort in ports {
            do {
                let result = try await CodexThreadListChecker.run(
                    hosts: hosts,
                    port: wsPort,
                    clientName: "CodexMobile",
                    resumeFirstThread: true
                )
                threads = result.threads
                resumedThreadID = result.resumedThreadID
                hostAttempts = aggregatedAttempts + result.attempts
                connectedEndpoint = "ws://\(DiscoveredService.wsURLHostLiteral(from: result.connectedHost)):\(result.port)"
                connectionState = .connected
                threadListStatus = "Passed"
                normalizeSelectionState()
                let cwdCount = Set(result.threads.compactMap(\.cwd).filter { !$0.isEmpty }).count
                let resumedLabel = result.resumedThreadID ?? "none"
                logger.info(
                    "Thread/list check passed endpoint=ws://\(result.connectedHost, privacy: .public):\(result.port) threads=\(result.threads.count) cwds=\(cwdCount) resumed=\(resumedLabel, privacy: .public)"
                )
                appendDiagnostic("thread/list ok: threads=\(result.threads.count), cwds=\(cwdCount)")
                appendDiagnostic("WS connected: \(result.connectedHost):\(result.port), threads \(result.threads.count)")
                return
            } catch {
                lastError = error
                if case let .allHostsFailed(attempts)? = error as? ThreadListCheckError {
                    aggregatedAttempts.append(contentsOf: attempts)
                } else {
                    aggregatedAttempts.append(contentsOf: hosts.map { host in
                        ThreadListCheckAttempt(host: host, port: wsPort, status: "failed: \(error.localizedDescription)")
                    })
                }
            }
        }

        let message = lastError?.localizedDescription ?? "All WS candidates failed"
        connectionState = .failed(message)
        hostAttempts = aggregatedAttempts
        threadListStatus = "Failed"
        logger.error(
            "Thread/list check failed service=\(service.name, privacy: .public) ports=\(portList, privacy: .public) error=\(message, privacy: .public)"
        )
        if !hostAttempts.isEmpty {
            let attemptsText = hostAttempts.map { "\($0.host):\($0.port)=\($0.status)" }.joined(separator: ";")
            logger.error("Thread/list host attempts: \(attemptsText, privacy: .public)")
        }
        appendDiagnostic("WS failed: \(message)")
    }

    func selectProject(_ cwd: String?) {
        selectedProjectCWD = cwd
        normalizeSelectionState()
    }

    func selectThread(_ threadID: String?) {
        selectedThreadID = threadID
        normalizeSelectionState()
    }

    private func appendDiagnostic(_ line: String) {
        logger.debug("Diagnostic: \(line, privacy: .public)")
        diagnostics.append(line)
        if diagnostics.count > 8 {
            diagnostics.removeFirst(diagnostics.count - 8)
        }
    }

    private struct HTTPFetchResult {
        let statusCode: Int
        let data: Data
    }

    private func performGET(_ url: URL) async throws -> HTTPFetchResult {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 3

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(
                domain: "CodexMobileRESTProbe",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Non-HTTP response for \(url.absoluteString)"]
            )
        }

        logger.debug("REST GET \(url.absoluteString, privacy: .public) -> \(http.statusCode)")
        return HTTPFetchResult(statusCode: http.statusCode, data: data)
    }

    private func parseUsageSnapshot(from data: Data) -> RESTUsageSnapshot? {
        do {
            let decoded = try JSONDecoder().decode(RESTUsageSnapshot.self, from: data)
            logger.info(
                "Parsed usage payload sessions=\(decoded.sessionCount) updatedAt=\(decoded.updatedAt, privacy: .public)"
            )
            return decoded
        } catch {
            logger.error("Failed to decode usage payload: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func parseRateLimitsSnapshot(from data: Data) -> RESTRateLimitsSnapshot? {
        do {
            let object = try JSONSerialization.jsonObject(with: data)
            let rawData = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            let rawText = String(data: rawData, encoding: .utf8)
                ?? String(data: data, encoding: .utf8)
                ?? "{}"

            let candidates = extractRateLimitCandidates(in: object)
            let weekly = selectRateLimit(candidates, kind: .weekly)
            let fiveHour = selectRateLimit(candidates, kind: .fiveHour)

            logger.info(
                "Parsed rate limits payload weekly=\(weekly != nil) fiveHour=\(fiveHour != nil) candidates=\(candidates.count)"
            )
            return RESTRateLimitsSnapshot(
                weekly: weekly,
                fiveHour: fiveHour,
                rawJSON: rawText
            )
        } catch {
            logger.error("Failed to decode rate limits payload: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private enum RateLimitKind {
        case weekly
        case fiveHour
    }

    private func extractRateLimitCandidates(in value: Any, path: [String] = []) -> [RESTRateLimitCandidate] {
        var result: [RESTRateLimitCandidate] = []

        if let dict = value as? [String: Any] {
            if let parsed = parseRateLimitWindow(from: dict) {
                let labelFromPath = path.isEmpty ? nil : path.joined(separator: " ")
                let label = normalizedLabel(from: dict) ?? labelFromPath
                let seconds = detectWindowSeconds(from: dict, fallbackLabel: label)
                result.append(
                    RESTRateLimitCandidate(
                        label: label,
                        window: parsed,
                        windowSeconds: seconds
                    )
                )
            }

            for (rawKey, child) in dict {
                let key = normalizeRateLimitKey(rawKey)
                result.append(contentsOf: extractRateLimitCandidates(in: child, path: path + [key]))
            }
        } else if let array = value as? [Any] {
            for child in array {
                result.append(contentsOf: extractRateLimitCandidates(in: child, path: path))
            }
        }

        return result
    }

    private func selectRateLimit(_ candidates: [RESTRateLimitCandidate], kind: RateLimitKind) -> RESTRateLimitWindow? {
        let scored = candidates.map { candidate in
            (candidate: candidate, score: score(candidate, kind: kind))
        }
        if let best = scored
            .filter({ $0.score > 0 })
            .sorted(by: { lhs, rhs in lhs.score > rhs.score })
            .first {
            return best.candidate.window
        }

        let targetSeconds = (kind == .fiveHour) ? 18_000 : 604_800
        let tolerance = (kind == .fiveHour) ? 2_400 : 86_400
        let byDuration = candidates
            .compactMap { candidate -> (candidate: RESTRateLimitCandidate, delta: Int)? in
                guard let seconds = candidate.windowSeconds else { return nil }
                return (candidate, abs(seconds - targetSeconds))
            }
            .filter { $0.delta <= tolerance }
            .sorted(by: { lhs, rhs in lhs.delta < rhs.delta })
            .first

        return byDuration?.candidate.window
    }

    private func score(_ candidate: RESTRateLimitCandidate, kind: RateLimitKind) -> Int {
        var score = 0
        let label = candidate.label ?? ""
        let weeklyTokens = ["weekly", "week", "7d", "7 day", "seven day", "168h", "604800"]
        let fiveHourTokens = ["5h", "5 h", "5hr", "5 hrs", "5 hour", "5hour", "5hours", "five hour", "fivehour", "18000"]
        let tokens = (kind == .weekly) ? weeklyTokens : fiveHourTokens

        if tokens.contains(where: { label.contains($0) }) {
            score += 100
        }

        if let seconds = candidate.windowSeconds {
            switch kind {
            case .fiveHour:
                score += max(0, 80 - abs(seconds - 18_000) / 60)
            case .weekly:
                score += max(0, 80 - abs(seconds - 604_800) / 3_600)
            }
        }

        if candidate.window.used != nil || candidate.window.limit != nil || candidate.window.remaining != nil {
            score += 10
        }

        return score
    }

    private func detectWindowSeconds(from dict: [String: Any], fallbackLabel: String?) -> Int? {
        let directKeys = [
            "windowSeconds", "window_seconds",
            "periodSeconds", "period_seconds",
            "intervalSeconds", "interval_seconds",
            "durationSeconds", "duration_seconds",
            "resetInSeconds", "reset_in_seconds"
        ]
        if let direct = firstInt(in: dict, keys: directKeys), direct > 0 {
            return direct
        }

        let minuteKeys = [
            "windowDurationMinutes", "window_duration_minutes",
            "durationMinutes", "duration_minutes",
            "periodMinutes", "period_minutes",
            "intervalMinutes", "interval_minutes"
        ]
        if let minutes = firstInt(in: dict, keys: minuteKeys), minutes > 0 {
            return minutes * 60
        }

        let hourKeys = [
            "windowDurationHours", "window_duration_hours",
            "durationHours", "duration_hours",
            "periodHours", "period_hours",
            "intervalHours", "interval_hours"
        ]
        if let hours = firstInt(in: dict, keys: hourKeys), hours > 0 {
            return hours * 3_600
        }

        let millisecondKeys = [
            "windowDurationMs", "window_duration_ms",
            "durationMs", "duration_ms",
            "periodMs", "period_ms",
            "intervalMs", "interval_ms"
        ]
        if let milliseconds = firstInt(in: dict, keys: millisecondKeys), milliseconds > 0 {
            return milliseconds / 1_000
        }

        let durationKeys = ["window", "period", "interval", "duration", "name", "id", "type"]
        if let raw = firstString(in: dict, keys: durationKeys),
           let seconds = parseDurationSeconds(from: raw) {
            return seconds
        }

        if let fallbackLabel,
           let seconds = parseDurationSeconds(from: fallbackLabel) {
            return seconds
        }

        return nil
    }

    private func parseDurationSeconds(from rawValue: String) -> Int? {
        let value = normalizeRateLimitKey(rawValue)
        if value.contains("weekly") || value.contains("week") {
            return 604_800
        }
        if value.contains("five hour") || value.contains("5 hour") || value.contains("5h") || value.contains("5hr") {
            return 18_000
        }

        let compact = value.replacingOccurrences(of: " ", with: "")
        if compact.hasPrefix("pt"), compact.hasSuffix("h"),
           let hours = Int(compact.dropFirst(2).dropLast()) {
            return hours * 3_600
        }
        if compact.hasPrefix("p"), compact.hasSuffix("d"),
           let days = Int(compact.dropFirst().dropLast()) {
            return days * 86_400
        }
        if compact.hasSuffix("h"), let hours = Int(compact.dropLast()) {
            return hours * 3_600
        }
        if compact.hasSuffix("d"), let days = Int(compact.dropLast()) {
            return days * 86_400
        }
        if compact.hasSuffix("s"), let seconds = Int(compact.dropLast()) {
            return seconds
        }
        return nil
    }

    private func parseRateLimitWindow(from dict: [String: Any]) -> RESTRateLimitWindow? {
        let usedValue = firstInt(
            in: dict,
            keys: [
                "used", "consumed", "current_usage", "currentUsage", "count",
                "used_tokens", "usedTokens", "consumed_tokens", "consumedTokens"
            ]
        )
        let usedPercent = firstInt(
            in: dict,
            keys: ["usedPercent", "used_percent", "usagePercent", "usage_percent", "percentUsed", "percent_used"]
        )
        let used = usedValue ?? usedPercent

        let limitValue = firstInt(
            in: dict,
            keys: [
                "limit", "max", "quota", "capacity", "allowance",
                "total", "total_tokens", "totalTokens", "max_tokens", "maxTokens"
            ]
        )
        let limit = limitValue ?? (usedPercent != nil ? 100 : nil)

        let remainingValue = firstInt(
            in: dict,
            keys: [
                "remaining", "left", "available",
                "remaining_tokens", "remainingTokens", "available_tokens", "availableTokens"
            ]
        )
        let remaining = remainingValue ?? (usedPercent.map { max(0, 100 - $0) })

        let resetAtString = firstString(
            in: dict,
            keys: [
                "reset_at", "resetAt", "resets_at", "resetsAt",
                "period_end", "periodEnd", "next_reset_at", "nextResetAt"
            ]
        )
        let resetAtEpoch = firstInt(
            in: dict,
            keys: [
                "resetAt", "resetsAt", "reset_at", "resets_at",
                "nextResetAt", "next_reset_at",
                "resetTimestamp", "reset_timestamp",
                "resetUnix", "reset_unix"
            ]
        )
        let resetInSeconds = firstInt(
            in: dict,
            keys: ["reset_in_seconds", "resetInSeconds", "retry_after", "retryAfter"]
        )
        let resetAt = resetAtString
            ?? resetAtEpoch.map(epochString(from:))
            ?? resetInSeconds.map { "in \($0)s" }

        if used == nil, limit == nil, remaining == nil, resetAt == nil {
            if let usage = dict["usage"] as? [String: Any] {
                return parseRateLimitWindow(from: usage)
            }
            return nil
        }

        return RESTRateLimitWindow(
            used: used,
            limit: limit,
            remaining: remaining,
            resetAt: resetAt
        )
    }

    private func firstInt(in dict: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            if let value = dict[key] as? Int {
                return value
            }
            if let value = dict[key] as? NSNumber {
                return value.intValue
            }
            if let value = dict[key] as? String, let intValue = Int(value) {
                return intValue
            }
        }
        return nil
    }

    private func firstString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func normalizedLabel(from dict: [String: Any]) -> String? {
        let keys = ["name", "window", "interval", "kind", "id", "type"]
        for key in keys {
            if let value = dict[key] as? String, !value.isEmpty {
                return normalizeRateLimitKey(value)
            }
        }
        return nil
    }

    private func normalizeRateLimitKey(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ":", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private func epochString(from rawValue: Int) -> String {
        let seconds: TimeInterval
        if rawValue > 1_000_000_000_000 {
            seconds = TimeInterval(rawValue) / 1_000
        } else {
            seconds = TimeInterval(rawValue)
        }
        return ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
    }

    private func addResolvedService(_ service: DiscoveredService) {
        guard !services.contains(service) else {
            return
        }

        services.append(service)
        services.sort { lhs, rhs in
            lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        if selectedServiceID == nil {
            selectedServiceID = service.id
        }

        scheduleAutoConnectIfNeeded()
    }

    private func normalizeSelectionState() {
        if let selectedProjectCWD {
            if !projects.contains(where: { $0.cwd == selectedProjectCWD }) {
                self.selectedProjectCWD = projects.first?.cwd
            }
        } else if !projects.isEmpty {
            selectedProjectCWD = projects.first?.cwd
        }

        if let selectedThreadID,
           !filteredThreads.contains(where: { $0.id == selectedThreadID }) {
            self.selectedThreadID = filteredThreads.first?.id
        }

        if selectedThreadID == nil {
            selectedThreadID = filteredThreads.first?.id
        }
    }

    private func hostCandidates(for service: DiscoveredService) -> [String] {
        if isRunningInSimulator {
            return ["127.0.0.1"]
        }

        var hosts: [String] = []

        hosts.append(contentsOf: service.connectionHosts)
        hosts.append(service.host)
        return deduplicated(hosts)
    }

    private func wsHostCandidates(for service: DiscoveredService) -> [String] {
        if isRunningInSimulator {
            return ["127.0.0.1"]
        }

        var hosts: [String] = []
        hosts.append(contentsOf: service.connectionHosts)
        hosts.append(service.host)

        let deduped = deduplicated(hosts)
        let routable = deduped.filter { !isLikelyScopedLinkLocalIPv6($0) }
        let linkLocal = deduped.filter { isLikelyScopedLinkLocalIPv6($0) }
        return routable + linkLocal
    }

    private func wsPortCandidates(for service: DiscoveredService) -> [Int] {
        service.port > 0 ? [service.port] : []
    }

    private func restPortCandidates(for service: DiscoveredService) -> [Int] {
        let candidates = [8799, service.port]
        var result: [Int] = []
        var seen = Set<Int>()
        for port in candidates where port > 0 {
            guard !seen.contains(port) else { continue }
            seen.insert(port)
            result.append(port)
        }
        return result
    }

    private var isRunningInSimulator: Bool {
        ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] != nil
    }

    private func deduplicated(_ hosts: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        for rawHost in hosts {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else { continue }
            let key = host.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(host)
        }

        return result
    }

    private func isLikelyScopedLinkLocalIPv6(_ host: String) -> Bool {
        host.contains(":") && host.contains("%")
    }

    private func scheduleAutoConnectIfNeeded() {
        autoConnectTask?.cancel()

        if services.count > 1 {
            appendDiagnostic("Multiple services detected. Select a Mac to connect.")
            return
        }

        guard services.count == 1 else {
            return
        }

        guard case .idle = connectionState else {
            return
        }

        let serviceID = services[0].id
        autoConnectTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(700))
            } catch {
                return
            }

            guard let self else { return }
            guard !Task.isCancelled else { return }
            guard self.services.count == 1, self.selectedServiceID == serviceID else { return }
            guard case .idle = self.connectionState else { return }

            self.appendDiagnostic("Auto-connecting to discovered service")
            await self.runRESTProbe()
            await self.connectAndListThreads()
        }
    }

    private static func endpointHosts(from service: NetService) -> [String] {
        var hosts: [String] = []

        if let hostName = service.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !hostName.isEmpty {
            hosts.append(hostName)
        }

        for addressData in service.addresses ?? [] {
            if let ip = ipAddress(from: addressData) {
                hosts.append(ip)
            }
        }

        var seen = Set<String>()
        var result: [String] = []
        for host in hosts {
            let key = host.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(host)
        }
        return result
    }

    private static func ipAddress(from addressData: Data) -> String? {
        addressData.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return nil }
            let sockaddrPtr = base.assumingMemoryBound(to: sockaddr.self)
            let family = Int32(sockaddrPtr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else {
                return nil
            }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                sockaddrPtr,
                socklen_t(addressData.count),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )

            guard result == 0 else { return nil }
            return String(cString: hostBuffer)
        }
    }
}

extension CodexMobileViewModel: NetServiceBrowserDelegate, NetServiceDelegate {
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        logger.debug(
            "Bonjour discovered service name=\(service.name, privacy: .public) moreComing=\(moreComing)"
        )
        netServices.append(service)
        service.delegate = self
        service.resolve(withTimeout: 3)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String : NSNumber]) {
        logger.error("Bonjour search failed details=\(String(describing: errorDict), privacy: .public)")
        appendDiagnostic("Bonjour search failed: \(errorDict)")
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName, sender.port > 0 else {
            let hostName = sender.hostName ?? "nil"
            logger.warning(
                "Bonjour resolve ignored service=\(sender.name, privacy: .public) hostName=\(hostName, privacy: .public) port=\(sender.port)"
            )
            return
        }

        let cleanedHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let endpointHosts = Self.endpointHosts(from: sender)
        let service = DiscoveredService(
            name: sender.name,
            host: cleanedHost,
            port: sender.port,
            connectionHosts: endpointHosts
        )
        addResolvedService(service)
        let endpointHostList = endpointHosts.joined(separator: ",")
        logger.info(
            "Bonjour resolved service=\(service.name, privacy: .public) endpoint=\(service.host, privacy: .public):\(service.port) hosts=\(endpointHostList, privacy: .public)"
        )
        appendDiagnostic("Found \(service.name) at \(service.host):\(service.port) hosts=\(endpointHosts.joined(separator: ","))")
    }
}
