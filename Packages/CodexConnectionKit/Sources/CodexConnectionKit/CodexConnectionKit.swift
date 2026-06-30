import Foundation

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .number(Double(value))
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            if value.rounded() == value,
               value >= Double(Int.min),
               value <= Double(Int.max) {
                try container.encode(Int(value))
            } else {
                try container.encode(value)
            }
        case .bool(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self {
            return value
        }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self {
            return value
        }
        return nil
    }

    public var stringValue: String? {
        if case .string(let value) = self {
            return value
        }
        return nil
    }

    public var intValue: Int? {
        if case .number(let value) = self {
            return Int(value)
        }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self {
            return value
        }
        return nil
    }

    public func decoded<T: Decodable>(as type: T.Type = T.self) throws -> T {
        let data = try JSONEncoder().encode(self)
        return try JSONDecoder.codex.decode(T.self, from: data)
    }
}

/// A Bonjour-resolved bridge endpoint.
///
/// `host` is expected to be the resolved hostname, usually a `.local` name, rather than a numeric IP.
/// Persisting the hostname lets the next app launch try a direct connection while still allowing mDNS
/// to resolve the Mac's current network address after DHCP or Wi-Fi changes.
public struct CodexServerEndpoint: Codable, Identifiable, Hashable, Sendable {
    public var id: String { "\(host):\(port)" }
    public let name: String
    public let host: String
    public let port: Int

    public init(name: String, host: String, port: Int) {
        self.name = name
        self.host = host
        self.port = port
    }

    public var webSocketURL: URL? {
        URL(string: "ws://\(host):\(port)")
    }
}

public enum CodexConnectionEvent: Equatable, Sendable {
    case connected(CodexServerEndpoint)
    case disconnected(CodexServerEndpoint, reason: String?)
}

public final class CodexServiceDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate, @unchecked Sendable {
    private let browser = NetServiceBrowser()
    private let lock = NSLock()
    private var services: [NetService] = []
    private var endpoints: [CodexServerEndpoint] = []
    private var continuation: CheckedContinuation<[CodexServerEndpoint], Never>?
    private var finishOnFirstResolvedEndpoint = false

    public override init() {
        super.init()
        browser.delegate = self
    }

    public func discover(timeout: TimeInterval = 4) async -> [CodexServerEndpoint] {
        CodexLog.info("[discovery] Starting Bonjour search for _codexmobile._tcp. timeout=\(timeout)s")
        return await startDiscovery(timeout: timeout, finishOnFirstResolvedEndpoint: false)
    }

    /// Returns as soon as the first Bonjour service resolves.
    ///
    /// Auto-connect only needs one reachable bridge, so this avoids waiting for the full discovery
    /// window used by manual scans that want the complete endpoint list.
    public func discoverFirst(timeout: TimeInterval = 4) async -> CodexServerEndpoint? {
        CodexLog.info("[discovery] Starting first endpoint Bonjour search for _codexmobile._tcp. timeout=\(timeout)s")
        return await startDiscovery(timeout: timeout, finishOnFirstResolvedEndpoint: true).first
    }

    public func stop() {
        completeDiscovery(reason: "Stopped")
    }

    private func startDiscovery(
        timeout: TimeInterval,
        finishOnFirstResolvedEndpoint: Bool
    ) async -> [CodexServerEndpoint] {
        stop()
        resetDiscoveryState(finishOnFirstResolvedEndpoint: finishOnFirstResolvedEndpoint)

        return await withCheckedContinuation { continuation in
            setContinuation(continuation)

            browser.searchForServices(ofType: "_codexmobile._tcp.", inDomain: "local.")

            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.finish()
            }
        }
    }

    public nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        CodexLog.debug("[discovery] Found service name=\(service.name) moreComing=\(moreComing)")
        lock.lock()
        services.append(service)
        lock.unlock()

        service.delegate = self
        service.resolve(withTimeout: 3)
    }

    public nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender.port > 0 else {
            return
        }

        let host = (sender.hostName ?? sender.name)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let endpoint = CodexServerEndpoint(name: sender.name, host: host, port: sender.port)

        lock.lock()
        let alreadyResolved = endpoints.contains { $0.id == endpoint.id }
        if !alreadyResolved {
            endpoints.append(endpoint)
        }
        let shouldFinish = finishOnFirstResolvedEndpoint && !alreadyResolved
        lock.unlock()

        guard !alreadyResolved else {
            return
        }
        CodexLog.info("[discovery] Resolved service endpoint=\(endpoint.logDescription)")
        if shouldFinish {
            finish()
        }
    }

    public nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        CodexLog.warning("[discovery] Failed to resolve service name=\(sender.name) error=\(errorDict)")
    }

    public nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didNotSearch errorDict: [String: NSNumber]
    ) {
        CodexLog.error("[discovery] Bonjour search failed error=\(errorDict)")
    }

    private func resetDiscoveryState(finishOnFirstResolvedEndpoint: Bool) {
        lock.lock()
        services = []
        endpoints = []
        self.finishOnFirstResolvedEndpoint = finishOnFirstResolvedEndpoint
        lock.unlock()
    }

    private func setContinuation(_ continuation: CheckedContinuation<[CodexServerEndpoint], Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    private func finish() {
        completeDiscovery(reason: "Finished")
    }

    private func completeDiscovery(reason: String) {
        browser.stop()

        lock.lock()
        guard let continuation else {
            services.forEach { $0.stop() }
            services = []
            finishOnFirstResolvedEndpoint = false
            lock.unlock()
            return
        }

        let resolvedEndpoints = endpoints.sorted { $0.name < $1.name }
        self.continuation = nil
        services.forEach { $0.stop() }
        services = []
        finishOnFirstResolvedEndpoint = false
        lock.unlock()

        CodexLog.info("[discovery] \(reason) Bonjour search endpoints=\(resolvedEndpoints.count)")
        continuation.resume(returning: resolvedEndpoints)
    }
}

public extension CodexServerEndpoint {
    var logDescription: String {
        "\(name) \(host):\(port)"
    }
}

public enum CodexReasoningEffort: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case none
    case minimal
    case low
    case medium
    case high
    case xhigh

    public var id: String { rawValue }
}

public struct CodexReasoningOption: Codable, Equatable, Sendable {
    public let reasoningEffort: CodexReasoningEffort
    public let description: String
}

public struct CodexModel: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let model: String
    public let displayName: String
    public let description: String
    public let hidden: Bool
    public let isDefault: Bool
    public let defaultReasoningEffort: CodexReasoningEffort
    public let supportedReasoningEfforts: [CodexReasoningOption]

    public var requestValue: String {
        model.isEmpty ? id : model
    }
}

public struct CodexConfigSnapshot: Codable, Equatable, Sendable {
    public let model: String?
    public let modelProvider: String?
    public let reasoningEffort: CodexReasoningEffort?

    enum RootKeys: String, CodingKey {
        case config
    }

    enum ConfigKeys: String, CodingKey {
        case model
        case modelProvider = "model_provider"
        case reasoningEffort = "model_reasoning_effort"
    }

    public init(model: String?, modelProvider: String?, reasoningEffort: CodexReasoningEffort?) {
        self.model = model
        self.modelProvider = modelProvider
        self.reasoningEffort = reasoningEffort
    }

    public init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        let config = try root.nestedContainer(keyedBy: ConfigKeys.self, forKey: .config)
        self.model = try config.decodeIfPresent(String.self, forKey: .model)
        self.modelProvider = try config.decodeIfPresent(String.self, forKey: .modelProvider)
        self.reasoningEffort = try config.decodeIfPresent(CodexReasoningEffort.self, forKey: .reasoningEffort)
    }
}

public struct CodexThread: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let preview: String
    public let cwd: String
    public let modelProvider: String
    public let source: String
    public let activeTurnID: String?
    public let createdAt: Date?
    public let updatedAt: Date?
    public let turns: [CodexTurn]

    enum CodingKeys: String, CodingKey {
        case id
        case preview
        case title
        case cwd
        case modelProvider
        case source
        case activeTurnID = "activeTurnId"
        case activeTurnIDSnake = "active_turn_id"
        case createdAt
        case createdAtSnake = "created_at"
        case updatedAt
        case updatedAtSnake = "updated_at"
        case turns
    }

    public init(
        id: String,
        preview: String,
        cwd: String,
        modelProvider: String,
        source: String,
        activeTurnID: String? = nil,
        createdAt: Date?,
        updatedAt: Date?,
        turns: [CodexTurn]
    ) {
        self.id = id
        self.preview = preview
        self.cwd = cwd
        self.modelProvider = modelProvider
        self.source = source
        self.activeTurnID = Self.normalizedID(activeTurnID)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.turns = turns
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.preview = try container.decodeIfPresent(String.self, forKey: .preview)
            ?? container.decodeIfPresent(String.self, forKey: .title)
            ?? "Untitled"
        self.cwd = try container.decodeIfPresent(String.self, forKey: .cwd) ?? "Unknown CWD"
        self.modelProvider = try container.decodeIfPresent(String.self, forKey: .modelProvider) ?? "unknown"
        self.source = (try? container.decodeIfPresent(String.self, forKey: .source)) ?? "unknown"
        let activeTurnID = try container.decodeIfPresent(String.self, forKey: .activeTurnID)
        let activeTurnIDSnake = try container.decodeIfPresent(String.self, forKey: .activeTurnIDSnake)
        self.activeTurnID = Self.normalizedID(activeTurnID ?? activeTurnIDSnake)
        self.createdAt = try Self.decodeDate(from: container, primary: .createdAt, fallback: .createdAtSnake)
        self.updatedAt = try Self.decodeDate(from: container, primary: .updatedAt, fallback: .updatedAtSnake)
        self.turns = try container.decodeIfPresent([CodexTurn].self, forKey: .turns) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(preview, forKey: .preview)
        try container.encode(cwd, forKey: .cwd)
        try container.encode(modelProvider, forKey: .modelProvider)
        try container.encode(source, forKey: .source)
        try container.encodeIfPresent(activeTurnID, forKey: .activeTurnID)
        try container.encodeIfPresent(createdAt?.timeIntervalSince1970, forKey: .createdAt)
        try container.encodeIfPresent(updatedAt?.timeIntervalSince1970, forKey: .updatedAt)
        try container.encode(turns, forKey: .turns)
    }

    public var currentActiveTurnID: String? {
        if let activeTurnID {
            return activeTurnID
        }

        return turns.last(where: \.isActive)?.id
    }

    private static func decodeDate(
        from container: KeyedDecodingContainer<CodingKeys>,
        primary: CodingKeys,
        fallback: CodingKeys
    ) throws -> Date? {
        if let value = try? container.decodeIfPresent(Int.self, forKey: primary) {
            return Date(timeIntervalSince1970: TimeInterval(value))
        }
        if let value = try? container.decodeIfPresent(Double.self, forKey: primary) {
            return Date(timeIntervalSince1970: value)
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: primary) {
            return parseDate(value)
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: fallback) {
            return parseDate(value)
        }
        return nil
    }

    private static func parseDate(_ value: String) -> Date? {
        let iso8601DateFormatter = ISO8601DateFormatter()
        iso8601DateFormatter.formatOptions = [.withInternetDateTime]
        if let date = iso8601DateFormatter.date(from: value) {
            return date
        }

        let fractionalISO8601DateFormatter = ISO8601DateFormatter()
        fractionalISO8601DateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractionalISO8601DateFormatter.date(from: value)
    }

    private static func normalizedID(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }

        return value
    }
}

public struct CodexTurn: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let status: String
    public let items: [JSONValue]

    enum CodingKeys: String, CodingKey {
        case id
        case status
        case items
    }

    public init(id: String, status: String, items: [JSONValue]) {
        self.id = id
        self.status = status
        self.items = items
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        self.items = try container.decodeIfPresent([JSONValue].self, forKey: .items) ?? []
    }

    public var isActive: Bool {
        let normalized = status
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "")

        return normalized == "running" || normalized == "inprogress"
    }
}

public struct CodexSessionConfiguration: Codable, Equatable, Sendable {
    public let thread: CodexThread
    public let cwd: String
    public let model: String
    public let modelProvider: String
    public let reasoningEffort: CodexReasoningEffort?

    enum CodingKeys: String, CodingKey {
        case thread
        case cwd
        case model
        case modelProvider
        case reasoningEffort
    }
}

public struct CodexProject: Identifiable, Equatable, Sendable {
    public var id: String { cwd }
    public let cwd: String
    public let threadCount: Int
    public let updatedAt: Date?

    public init(cwd: String, threadCount: Int, updatedAt: Date?) {
        self.cwd = cwd
        self.threadCount = threadCount
        self.updatedAt = updatedAt
    }

    public static func projects(from threads: [CodexThread]) -> [CodexProject] {
        let grouped = Dictionary(grouping: threads) { $0.cwd }
        return grouped.map { cwd, threads in
            CodexProject(
                cwd: cwd,
                threadCount: threads.count,
                updatedAt: threads.compactMap(\.updatedAt).max()
            )
        }
        .sorted { lhs, rhs in
            switch (lhs.updatedAt, rhs.updatedAt) {
            case let (left?, right?):
                return left > right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.cwd.localizedCaseInsensitiveCompare(rhs.cwd) == .orderedAscending
            }
        }
    }
}

public struct CodexServerNotification: Equatable, Sendable {
    public let method: String
    public let params: JSONValue?

    public init(method: String, params: JSONValue?) {
        self.method = method
        self.params = params
    }
}

extension JSONDecoder {
    static let codex: JSONDecoder = {
        let decoder = JSONDecoder()
        return decoder
    }()
}
