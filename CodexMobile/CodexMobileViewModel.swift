import CodexConnectionKit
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

typealias ConversationTurn = CodexConversationTurn
typealias ConversationStreamItem = CodexConversationTimelineStreamItem
typealias ConversationListItem = CodexConversationTimelineItem
typealias ThreadLivePresentationState = CodexThreadLivePresentationState
typealias ThreadPresentationState = CodexThreadPresentationState

struct PendingLocalUserTurn: Hashable, Sendable {
    let turn: ConversationTurn
    let baselineMatchCount: Int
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
    private(set) var threadTimelines: [String: CodexConversationTimelineState] = [:]
    private(set) var threadConversationStatus: [String: String] = [:]
    private(set) var sendingThreadIDs: Set<String> = []
    private(set) var resumedThreadID: String?
    private(set) var connectedEndpoint: String?
    private(set) var hostAttempts: [ThreadListCheckAttempt] = []
    private(set) var diagnostics: [String] = []

    @ObservationIgnored private let browser = NetServiceBrowser()
    @ObservationIgnored private var netServices: [NetService] = []
    @ObservationIgnored private var autoConnectTask: Task<Void, Never>?
    @ObservationIgnored private let itemEventStreamService = ItemEventStreamService()
    @ObservationIgnored private var debugItemStreamTask: Task<Void, Never>?
    @ObservationIgnored private var pendingLocalUserTurns: [String: [PendingLocalUserTurn]] = [:]

    override init() {
        super.init()
        browser.delegate = self
    }

    deinit {
        autoConnectTask?.cancel()
        debugItemStreamTask?.cancel()
        Task {
            await itemEventStreamService.stop()
        }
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
            "thread/read",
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
        debugItemStreamTask?.cancel()
        Task {
            await itemEventStreamService.stop()
        }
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
        threadTimelines = [:]
        threadConversationStatus = [:]
        sendingThreadIDs = []
        pendingLocalUserTurns = [:]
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

    func conversationTurns(for threadID: String) -> [ConversationTurn] {
        threadTimelines[threadID]?.messages ?? []
    }

    func conversationItems(for threadID: String) -> [ConversationListItem] {
        threadTimelines[threadID]?.items ?? []
    }

    func conversationStatus(for threadID: String) -> String {
        threadConversationStatus[threadID] ?? "Not loaded"
    }

    func livePresentationState(for threadID: String) -> ThreadLivePresentationState {
        threadTimelines[threadID]?.livePresentation ?? ThreadLivePresentationState()
    }

    func isSendingMessage(for threadID: String) -> Bool {
        sendingThreadIDs.contains(threadID)
    }

    func appendLocalUserMessage(_ text: String, for threadID: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }

        var turns = threadTimelines[threadID]?.messages ?? []
        let localTurn = ConversationTurn(
            id: "\(threadID)-local-\(UUID().uuidString)",
            role: "user",
            text: trimmed,
            timestamp: ISO8601DateFormatter().string(from: Date())
        )
        let baselineMatchCount = turns.filter {
            Self.isUserTurn($0) && $0.text == trimmed
        }.count

        turns.append(localTurn)
        applyTimelineAction(.setMessages(turns), for: threadID)
        pendingLocalUserTurns[threadID, default: []].append(
            PendingLocalUserTurn(
                turn: localTurn,
                baselineMatchCount: baselineMatchCount
            )
        )
        appendDiagnostic("local message appended: \(threadID.prefix(6))")
    }

    func sendMessage(_ text: String, for threadID: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        guard let service = selectedService else {
            threadConversationStatus[threadID] = "No service selected"
            throw NSError(
                domain: "CodexMobile",
                code: 40,
                userInfo: [NSLocalizedDescriptionKey: "No service selected"]
            )
        }

        sendingThreadIDs.insert(threadID)
        defer {
            sendingThreadIDs.remove(threadID)
        }

        appendLocalUserMessage(trimmed, for: threadID)
        threadConversationStatus[threadID] = "Sending"
        applyTimelineAction(.turnStarted, for: threadID)
        debugItemStreamTask?.cancel()
        await itemEventStreamService.stop()

        let hosts = wsHostCandidates(for: service)
        let ports = wsPortCandidates(for: service)
        var lastError: Error?

        for wsPort in ports {
            do {
                try await CodexThreadListChecker.sendMessage(
                    hosts: hosts,
                    port: wsPort,
                    threadID: threadID,
                    message: trimmed,
                    timeout: 45
                ) { @Sendable [weak self] turns in
                    await MainActor.run {
                        guard let self else { return }
                        self.mergeIncomingConversation(turns, for: threadID)
                        self.threadConversationStatus[threadID] = "Streaming"
                    }
                } onThreadEvent: { @Sendable [weak self] event in
                    await MainActor.run {
                        guard let self else { return }
                        self.handleThreadStreamEvent(event, for: threadID)
                    }
                }

                threadConversationStatus[threadID] = "Updated"
                applyTimelineAction(.turnCompleted, for: threadID)
                appendDiagnostic("message send ok: \(threadID.prefix(6))")
                return
            } catch {
                lastError = error
            }
        }

        let error = lastError ?? NSError(
            domain: "CodexMobile",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "All WS ports failed while sending message"]
        )
        removePendingLocalUserMessages(for: threadID)
        applyTimelineAction(.turnErrored, for: threadID)
        threadConversationStatus[threadID] = "Failed (\(error.localizedDescription))"
        throw error
    }

    func loadConversation(for threadID: String, forceReload: Bool = false) async {
        if !forceReload, let cached = threadTimelines[threadID]?.messages, !cached.isEmpty {
            return
        }
        guard let service = selectedService else {
            threadConversationStatus[threadID] = "No service selected"
            return
        }

        threadConversationStatus[threadID] = "Loading"
        let hosts = wsHostCandidates(for: service)
        let ports = wsPortCandidates(for: service)
        var lastError: Error?

        for wsPort in ports {
            do {
                let turns = try await CodexThreadListChecker.loadConversation(
                    hosts: hosts,
                    port: wsPort,
                    threadID: threadID,
                    clientName: "CodexMobile",
                    timeout: 8
                )
                mergeIncomingConversation(turns, for: threadID)
                threadConversationStatus[threadID] = "Loaded (\(turns.count) turns)"
                appendDiagnostic("conversation load ok: \(threadID.prefix(6)) turns=\(turns.count)")
                return
            } catch {
                lastError = error
            }
        }

        let message = lastError?.localizedDescription ?? "All WS ports failed while loading conversation"
        threadConversationStatus[threadID] = "Failed (\(message))"
        appendDiagnostic("conversation load failed: \(threadID.prefix(6)) \(message)")
    }

    private func appendDiagnostic(_ line: String) {
        logger.debug("Diagnostic: \(line, privacy: .public)")
        diagnostics.append(line)
        if diagnostics.count > 8 {
            diagnostics.removeFirst(diagnostics.count - 8)
        }
    }

    private func startDebugItemStream(host: String, port: Int, threadID: String) async {
        debugItemStreamTask?.cancel()
        await itemEventStreamService.stop()
        appendDiagnostic("debug stream start: \(host):\(port)")

        let stream = await itemEventStreamService.openStream(
            urlString: host,
            port: port
        )
        debugItemStreamTask = Task { [weak self] in
            do {
                for try await event in stream {
                    await MainActor.run {
                        guard let self else { return }
                        self.appendDiagnostic(
                            "debug stream event: \(self.debugLabel(for: event, expectedThreadID: threadID))"
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.appendDiagnostic("debug stream failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func debugLabel(for event: ItemStreamEvent, expectedThreadID: String) -> String {
        switch event {
        case .itemStarted(let payload):
            return "item/started id=\(payload.itemID) thread=\(payload.threadID ?? "nil") expected=\(expectedThreadID)"
        case .itemCompleted(let payload):
            return "item/completed id=\(payload.itemID) thread=\(payload.threadID ?? "nil") expected=\(expectedThreadID)"
        case .agentMessageDelta(let payload):
            return "item/agentMessage/delta id=\(payload.itemID) chars=\(payload.delta.count) thread=\(payload.threadID ?? "nil") expected=\(expectedThreadID)"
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

            let mapped = extractMappedRateLimits(in: object)
            let weekly = mapped.weekly
            let fiveHour = mapped.fiveHour

            logger.info(
                "Parsed rate limits payload weekly=\(weekly != nil) fiveHour=\(fiveHour != nil)"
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

    private let weeklyKeyAliases: Set<String> = [
        "weekly", "week", "seven day", "7d", "168h"
    ]
    private let fiveHourKeyAliases: Set<String> = [
        "five hour", "5h", "5 hour", "fivehour", "five hr", "5hr"
    ]

    private func extractMappedRateLimits(in value: Any) -> (weekly: RESTRateLimitWindow?, fiveHour: RESTRateLimitWindow?) {
        if let dict = value as? [String: Any] {
            var weekly: RESTRateLimitWindow?
            var fiveHour: RESTRateLimitWindow?

            if let parsed = parseRateLimitWindow(from: dict),
               let kind = explicitRateLimitKind(from: dict) {
                switch kind {
                case .weekly:
                    weekly = parsed
                case .fiveHour:
                    fiveHour = parsed
                }
            }

            if weekly == nil {
                weekly = mappedWindow(in: dict, aliases: weeklyKeyAliases)
            }
            if fiveHour == nil {
                fiveHour = mappedWindow(in: dict, aliases: fiveHourKeyAliases)
            }
            if weekly != nil && fiveHour != nil {
                return (weekly, fiveHour)
            }

            for child in dict.values {
                let nested = extractMappedRateLimits(in: child)
                if weekly == nil {
                    weekly = nested.weekly
                }
                if fiveHour == nil {
                    fiveHour = nested.fiveHour
                }
                if weekly != nil && fiveHour != nil {
                    break
                }
            }
            return (weekly, fiveHour)
        }

        if let array = value as? [Any] {
            var weekly: RESTRateLimitWindow?
            var fiveHour: RESTRateLimitWindow?
            for child in array {
                let nested = extractMappedRateLimits(in: child)
                if weekly == nil {
                    weekly = nested.weekly
                }
                if fiveHour == nil {
                    fiveHour = nested.fiveHour
                }
                if weekly != nil && fiveHour != nil {
                    break
                }
            }
            return (weekly, fiveHour)
        }

        return (nil, nil)
    }

    private func mappedWindow(in dict: [String: Any], aliases: Set<String>) -> RESTRateLimitWindow? {
        for (rawKey, child) in dict {
            let key = normalizeRateLimitKey(rawKey)
            guard matchesMappedKey(key, aliases: aliases) else { continue }
            if let parsed = parseRateLimitWindowValue(child) {
                return parsed
            }
        }
        return nil
    }

    private func parseRateLimitWindowValue(_ value: Any) -> RESTRateLimitWindow? {
        if let dict = value as? [String: Any] {
            return parseRateLimitWindow(from: dict)
        }
        return nil
    }

    private func matchesMappedKey(_ key: String, aliases: Set<String>) -> Bool {
        if aliases.contains(key) {
            return true
        }
        let compact = key.replacingOccurrences(of: " ", with: "")
        for alias in aliases {
            let aliasCompact = alias.replacingOccurrences(of: " ", with: "")
            if compact == aliasCompact {
                return true
            }
        }
        return false
    }

    private func mergeIncomingConversation(_ incomingTurns: [ConversationTurn], for threadID: String) {
        let existingTurns = threadTimelines[threadID]?.messages ?? []
        let result = Self.mergedConversation(
            existingTurns: existingTurns,
            incomingTurns: incomingTurns,
            pendingTurns: pendingLocalUserTurns[threadID] ?? []
        )
        applyTimelineAction(.setMessages(result.turns), for: threadID)
        pendingLocalUserTurns[threadID] = result.unresolvedPendingTurns.isEmpty ? nil : result.unresolvedPendingTurns
    }

    private func removePendingLocalUserMessages(for threadID: String) {
        let pendingTurns = pendingLocalUserTurns.removeValue(forKey: threadID) ?? []
        guard !pendingTurns.isEmpty else {
            return
        }

        let pendingIDs = Set(pendingTurns.map(\.turn.id))
        var turns = threadTimelines[threadID]?.messages ?? []
        turns.removeAll { pendingIDs.contains($0.id) }
        applyTimelineAction(.setMessages(turns), for: threadID)
    }

    static func mergedConversation(
        existingTurns: [ConversationTurn],
        incomingTurns: [ConversationTurn],
        pendingTurns: [PendingLocalUserTurn]
    ) -> (turns: [ConversationTurn], unresolvedPendingTurns: [PendingLocalUserTurn]) {
        let unresolvedPendingTurns = pendingTurns.filter { pendingTurn in
            let matchingServerTurnCount = incomingTurns.filter {
                isUserTurn($0) && $0.text == pendingTurn.turn.text
            }.count
            return matchingServerTurnCount <= pendingTurn.baselineMatchCount
        }

        var mergedTurns = incomingTurns
        for pendingTurn in unresolvedPendingTurns {
            mergedTurns = insertTurn(
                pendingTurn.turn,
                into: mergedTurns,
                basedOn: existingTurns
            )
        }

        return (mergedTurns, unresolvedPendingTurns)
    }

    private static func insertTurn(
        _ turn: ConversationTurn,
        into turns: [ConversationTurn],
        basedOn existingTurns: [ConversationTurn]
    ) -> [ConversationTurn] {
        guard !turns.contains(where: { $0.id == turn.id }) else {
            return turns
        }

        guard let existingIndex = existingTurns.firstIndex(where: { $0.id == turn.id }) else {
            var updatedTurns = turns
            updatedTurns.append(turn)
            return updatedTurns
        }

        if existingIndex + 1 < existingTurns.count {
            for nextTurn in existingTurns[(existingIndex + 1)...] {
                if let insertionIndex = turns.firstIndex(where: { $0.id == nextTurn.id }) {
                    var updatedTurns = turns
                    updatedTurns.insert(turn, at: insertionIndex)
                    return updatedTurns
                }
            }
        }

        if existingIndex > 0 {
            for previousTurn in existingTurns[..<existingIndex].reversed() {
                if let previousIndex = turns.firstIndex(where: { $0.id == previousTurn.id }) {
                    var updatedTurns = turns
                    updatedTurns.insert(turn, at: previousIndex + 1)
                    return updatedTurns
                }
            }
        }

        var updatedTurns = turns
        updatedTurns.append(turn)
        return updatedTurns
    }

    static func isUserTurn(_ turn: ConversationTurn) -> Bool {
        turn.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().contains("user")
    }

    private func explicitRateLimitKind(from dict: [String: Any]) -> RateLimitKind? {
        let minuteKeys = [
            "windowDurationMins", "window_duration_mins",
            "windowDurationMinutes", "window_duration_minutes",
            "durationMins", "duration_mins",
            "durationMinutes", "duration_minutes",
            "periodMins", "period_mins",
            "intervalMins", "interval_mins"
        ]
        if let minutes = firstInt(in: dict, keys: minuteKeys) {
            if minutes == 300 {
                return .fiveHour
            }
            if minutes == 10_080 {
                return .weekly
            }
        }

        let labelKeys = ["name", "window", "interval", "kind", "id", "type"]
        for key in labelKeys {
            guard let rawValue = dict[key] as? String, !rawValue.isEmpty else { continue }
            let normalized = normalizeRateLimitKey(rawValue)
            if matchesMappedKey(normalized, aliases: weeklyKeyAliases) {
                return .weekly
            }
            if matchesMappedKey(normalized, aliases: fiveHourKeyAliases) {
                return .fiveHour
            }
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

        let validIDs = Set(threads.map(\.id))
        threadTimelines = threadTimelines.filter { validIDs.contains($0.key) }
        threadConversationStatus = threadConversationStatus.filter { validIDs.contains($0.key) }
        sendingThreadIDs = sendingThreadIDs.filter(validIDs.contains)
    }

    private func handleThreadStreamEvent(_ event: CodexThreadStreamEvent, for threadID: String) {
        switch event {
        case .turnStarted:
            applyTimelineAction(.turnStarted, for: threadID)
        case .turnCompleted:
            applyTimelineAction(.turnCompleted, for: threadID)
        case .turnError:
            applyTimelineAction(.turnErrored, for: threadID)
        case .agentMessageDelta(let payload):
            applyTimelineAction(.agentMessageDelta(itemID: payload.itemID, delta: payload.delta), for: threadID)
        case .reasoningSummaryTextDelta(let payload):
            applyTimelineAction(.reasoningSummaryDelta(itemID: payload.itemID, delta: payload.delta), for: threadID)
        case .reasoningSummaryBoundary(let payload):
            applyTimelineAction(.reasoningSummaryBoundary(itemID: payload.itemID), for: threadID)
        case .reasoningTextDelta(let payload):
            applyTimelineAction(.reasoningTextDelta(itemID: payload.itemID, delta: payload.delta), for: threadID)
        case .planDelta(let payload):
            applyTimelineAction(.planDelta(itemID: payload.itemID, delta: payload.delta), for: threadID)
        case .turnPlanUpdated(let payload):
            guard let turnID = payload.turnID else { return }
            applyTimelineAction(.turnPlanUpdated(turnID: turnID, explanation: payload.explanation), for: threadID)
        case .commandOutputDelta(let payload):
            applyTimelineAction(.commandOutputDelta(itemID: payload.itemID, delta: payload.delta), for: threadID)
        case .fileChangeOutputDelta(let payload):
            applyTimelineAction(.fileChangeOutputDelta(itemID: payload.itemID, delta: payload.delta), for: threadID)
        case .terminalInteraction(let payload):
            applyTimelineAction(.terminalInteraction(itemID: payload.itemID, stdin: payload.stdin), for: threadID)
        default:
            break
        }
    }

    private func applyTimelineAction(_ action: CodexConversationTimelineAction, for threadID: String) {
        var timeline = threadTimelines[threadID] ?? CodexConversationTimelineState()
        codexReduceConversationTimeline(state: &timeline, action: action)
        threadTimelines[threadID] = timeline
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
        let candidates = [service.port, 8787]
        var result: [Int] = []
        var seen = Set<Int>()
        for port in candidates where port > 0 {
            guard !seen.contains(port) else { continue }
            seen.insert(port)
            result.append(port)
        }
        return result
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
