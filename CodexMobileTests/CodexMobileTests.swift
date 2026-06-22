import CodexConnectionKit
import Foundation
@testable import CodexMobile
import XCTest

private struct CapturedTurnRequest: Equatable, Sendable {
    let threadID: String
    let text: String
    let cwd: String?
    let model: String?
    let reasoningEffort: CodexReasoningEffort?
}

private struct CapturedSteerRequest: Equatable, Sendable {
    let threadID: String
    let expectedTurnID: String
    let text: String
}

private struct CapturedConnectionAttempt: Equatable, Sendable {
    let endpoint: CodexServerEndpoint
    let handshakeTimeout: TimeInterval?
}

private actor TurnRequestRecorder {
    private var requests: [CapturedTurnRequest] = []

    func record(_ request: CapturedTurnRequest) {
        requests.append(request)
    }

    func recordedRequest() -> CapturedTurnRequest? {
        requests.last
    }

    func requestCount() -> Int {
        requests.count
    }
}

private actor SteerRequestRecorder {
    private var request: CapturedSteerRequest?

    func record(_ request: CapturedSteerRequest) {
        self.request = request
    }

    func recordedRequest() -> CapturedSteerRequest? {
        request
    }
}

private actor ThreadMutationRecorder {
    private var archivedThreadIDs: [String] = []
    private var deletedThreadIDs: [String] = []

    func recordArchive(threadID: String) {
        archivedThreadIDs.append(threadID)
    }

    func recordDelete(threadID: String) {
        deletedThreadIDs.append(threadID)
    }

    func archived() -> [String] {
        archivedThreadIDs
    }

    func deleted() -> [String] {
        deletedThreadIDs
    }
}

private actor ConnectionRecorder {
    private var attempts: [CapturedConnectionAttempt] = []

    func record(_ endpoint: CodexServerEndpoint, handshakeTimeout: TimeInterval?) {
        attempts.append(CapturedConnectionAttempt(endpoint: endpoint, handshakeTimeout: handshakeTimeout))
    }

    func connectionCount() -> Int {
        attempts.count
    }

    func recordedAttempts() -> [CapturedConnectionAttempt] {
        attempts
    }
}

private final class EndpointCacheBox: @unchecked Sendable {
    private let lock = NSLock()
    private var endpoint: CodexServerEndpoint?
    private var savedEndpoints: [CodexServerEndpoint] = []

    init(endpoint: CodexServerEndpoint? = nil) {
        self.endpoint = endpoint
    }

    func client() -> CodexEndpointCacheClient {
        var cache = CodexEndpointCacheClient()
        cache.load = { [weak self] in
            self?.load()
        }
        cache.save = { [weak self] endpoint in
            self?.save(endpoint)
        }
        cache.clear = { [weak self] in
            self?.clear()
        }
        return cache
    }

    func saved() -> [CodexServerEndpoint] {
        lock.lock()
        defer { lock.unlock() }
        return savedEndpoints
    }

    private func load() -> CodexServerEndpoint? {
        lock.lock()
        defer { lock.unlock() }
        return endpoint
    }

    private func save(_ endpoint: CodexServerEndpoint) {
        lock.lock()
        self.endpoint = endpoint
        savedEndpoints.append(endpoint)
        lock.unlock()
    }

    private func clear() {
        lock.lock()
        endpoint = nil
        lock.unlock()
    }
}

private struct TestError: LocalizedError, Sendable {
    var errorDescription: String? {
        "Test failure"
    }
}

@MainActor
final class CodexMobileTests: XCTestCase {
    func testProjectDisplayNameUsesLastPathComponent() {
        XCTAssertEqual(
            ProjectPresentation.displayName(for: "/Users/phil/Developer/MobileCodex"),
            "MobileCodex"
        )
    }

    func testProjectParentPathKeepsRootReadable() {
        XCTAssertEqual(
            ProjectPresentation.parentPath(for: "/Users/phil/Developer/MobileCodex"),
            "/Users/phil/Developer"
        )
    }

    func testCompletedReasoningMessagesAreThinkingAndCollapsedByDefault() throws {
        let message = try XCTUnwrap(CodexConversationTimeline.message(
            from: .object([
                "id": .string("reasoning-1"),
                "type": .string("reasoning"),
                "summary": .array([.string("Checked the current chat state.")])
            ]),
            turnID: "turn-1"
        ))

        XCTAssertEqual(message.title, "Thinking")
        XCTAssertEqual(message.role, .reasoning)
        XCTAssertTrue(message.isCollapsedByDefault)
    }

    func testRunningReasoningMessagesStayExpandedByDefault() throws {
        let message = try XCTUnwrap(CodexConversationTimeline.message(
            from: .object([
                "id": .string("reasoning-1"),
                "type": .string("reasoning"),
                "summary": .array([.string("Checking the current chat state.")]),
                "status": .string("running")
            ]),
            turnID: "turn-1"
        ))

        XCTAssertEqual(message.title, "Thinking")
        XCTAssertTrue(message.isStreaming)
        XCTAssertFalse(message.isCollapsedByDefault)
    }

    func testScanUsesInjectedServiceDiscovery() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        var discovery = CodexServiceDiscoveryClient()
        discovery.discover = { _ in
            [endpoint]
        }
        let model = CodexMobileViewModel(discovery: discovery)

        await model.scan()

        XCTAssertEqual(model.endpoints, [endpoint])
        XCTAssertEqual(model.phase, .idle)
    }

    func testScanAndConnectUsesCachedEndpointFastPath() async {
        let cachedEndpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let cache = EndpointCacheBox(endpoint: cachedEndpoint)
        let recorder = ConnectionRecorder()
        var discovery = CodexServiceDiscoveryClient()
        discovery.discoverFirst = { _ in nil }
        discovery.stop = {}
        let model = CodexMobileViewModel(
            discovery: discovery,
            endpointCache: cache.client(),
            client: successfulClient(recording: recorder)
        )

        await model.scanAndConnect()

        XCTAssertEqual(model.endpoints, [cachedEndpoint])
        XCTAssertEqual(model.phase, .connected(cachedEndpoint))
        XCTAssertEqual(
            await recorder.recordedAttempts(),
            [CapturedConnectionAttempt(endpoint: cachedEndpoint, handshakeTimeout: 2)]
        )
        XCTAssertEqual(cache.saved(), [cachedEndpoint])
    }

    func testScanAndConnectFallsBackToFirstDiscoveredEndpointWhenCachedEndpointFails() async {
        let staleEndpoint = CodexServerEndpoint(name: "Old Desktop", host: "old-desktop.local", port: 8765)
        let discoveredEndpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let cache = EndpointCacheBox(endpoint: staleEndpoint)
        let recorder = ConnectionRecorder()
        var discovery = CodexServiceDiscoveryClient()
        discovery.discoverFirst = { _ in discoveredEndpoint }
        discovery.stop = {}
        var client = successfulClient(recording: recorder)
        client.connect = { endpoint, handshakeTimeout in
            await recorder.record(endpoint, handshakeTimeout: handshakeTimeout)
            if endpoint == staleEndpoint {
                throw TestError()
            }
        }
        let model = CodexMobileViewModel(
            discovery: discovery,
            endpointCache: cache.client(),
            client: client
        )

        await model.scanAndConnect()

        XCTAssertEqual(model.endpoints, [discoveredEndpoint])
        XCTAssertEqual(model.phase, .connected(discoveredEndpoint))
        XCTAssertEqual(
            await recorder.recordedAttempts(),
            [
                CapturedConnectionAttempt(endpoint: staleEndpoint, handshakeTimeout: 2),
                CapturedConnectionAttempt(endpoint: discoveredEndpoint, handshakeTimeout: nil)
            ]
        )
        XCTAssertEqual(cache.saved(), [discoveredEndpoint])
    }

    func testForegroundReconnectsWhenPreviouslyConnected() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let recorder = ConnectionRecorder()
        var client = CodexServerClient()
        client.notifications = {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
        client.connectionEvents = {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
        client.connect = { endpoint, handshakeTimeout in
            await recorder.record(endpoint, handshakeTimeout: handshakeTimeout)
        }
        client.listThreads = { _ in [] }
        client.listProjects = { [] }
        client.listModels = { _ in [] }
        client.readConfig = { _ in
            CodexConfigSnapshot(model: nil, modelProvider: nil, reasoningEffort: nil)
        }
        let model = CodexMobileViewModel(endpointCache: EndpointCacheBox().client(), client: client)

        await model.connect(to: endpoint)
        model.phase = .failed("Connection lost")

        await model.reconnectIfNeededAfterForeground()

        let connectionCount = await recorder.connectionCount()
        XCTAssertEqual(connectionCount, 2)
        XCTAssertEqual(model.phase, .connected(endpoint))
    }

    func testSendComposerMessageUsesInjectedClientAndUUID() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let fixedUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let recorder = TurnRequestRecorder()
        var client = CodexServerClient()
        client.startTurn = { threadID, text, cwd, model, reasoningEffort in
            await recorder.record(
                CapturedTurnRequest(
                    threadID: threadID,
                    text: text,
                    cwd: cwd,
                    model: model,
                    reasoningEffort: reasoningEffort
                )
            )
            throw TestError()
        }
        let model = CodexMobileViewModel(client: client, uuid: { fixedUUID })

        model.phase = CodexMobileViewModel.ConnectionPhase.connected(endpoint)
        model.selectedThreadID = "thread-1"
        model.selectedProjectCWD = "/tmp/project"
        model.selectedReasoning = CodexReasoningEffort.high
        model.composerText = "  Hello  "

        await model.sendComposerMessage()

        let recordedRequest = await recorder.recordedRequest()
        XCTAssertEqual(
            recordedRequest,
            CapturedTurnRequest(
                threadID: "thread-1",
                text: "Hello",
                cwd: "/tmp/project",
                model: nil,
                reasoningEffort: CodexReasoningEffort.high
            )
        )
        XCTAssertEqual(
            model.messages,
            [
                CodexMessage(
                    id: "local-\(fixedUUID.uuidString)",
                    role: .user,
                    text: "Hello"
                )
            ]
        )
        XCTAssertEqual(model.composerText, "")
        XCTAssertEqual(model.statusMessage, "Test failure")
        XCTAssertFalse(model.isSending)
    }

    func testSendComposerMessageQueuesDuringActiveTurnWhenQueueModeSelected() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let fixedUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let recorder = TurnRequestRecorder()
        var client = CodexServerClient()
        client.startTurn = { threadID, text, cwd, model, reasoningEffort in
            await recorder.record(
                CapturedTurnRequest(
                    threadID: threadID,
                    text: text,
                    cwd: cwd,
                    model: model,
                    reasoningEffort: reasoningEffort
                )
            )
            return CodexTurn(id: "turn-queued", status: "inProgress", items: [])
        }
        let model = CodexMobileViewModel(client: client, uuid: { fixedUUID })

        model.phase = CodexMobileViewModel.ConnectionPhase.connected(endpoint)
        model.selectedThreadID = "thread-1"
        model.conversation.activeTurnID = "turn-active"
        model.conversation.composerSendMode = .queue
        model.composerText = "  Follow up  "

        await model.sendComposerMessage()

        let requestCount = await recorder.requestCount()
        XCTAssertEqual(requestCount, 0)
        XCTAssertEqual(model.composerText, "")
        XCTAssertEqual(
            model.conversation.queuedComposerMessages,
            [
                QueuedComposerMessage(
                    id: "queued-\(fixedUUID.uuidString)",
                    text: "Follow up"
                )
            ]
        )
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertFalse(model.isSending)
    }

    func testSendComposerMessageSteersDuringActiveTurnWhenSteerModeSelected() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let fixedUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let recorder = SteerRequestRecorder()
        var client = CodexServerClient()
        client.steerTurn = { threadID, expectedTurnID, text in
            await recorder.record(
                CapturedSteerRequest(
                    threadID: threadID,
                    expectedTurnID: expectedTurnID,
                    text: text
                )
            )
            return expectedTurnID
        }
        let model = CodexMobileViewModel(client: client, uuid: { fixedUUID })

        model.phase = CodexMobileViewModel.ConnectionPhase.connected(endpoint)
        model.selectedThreadID = "thread-1"
        model.conversation.activeTurnID = "turn-active"
        model.conversation.composerSendMode = .steer
        model.composerText = "  Adjust course  "

        await model.sendComposerMessage()

        let recordedRequest = await recorder.recordedRequest()
        XCTAssertEqual(
            recordedRequest,
            CapturedSteerRequest(
                threadID: "thread-1",
                expectedTurnID: "turn-active",
                text: "Adjust course"
            )
        )
        XCTAssertEqual(model.composerText, "")
        XCTAssertEqual(model.conversation.activeTurnID, "turn-active")
        XCTAssertEqual(model.conversation.queuedComposerMessages, [])
        XCTAssertEqual(
            model.messages,
            [
                CodexMessage(
                    id: "local-\(fixedUUID.uuidString)",
                    role: .user,
                    text: "Adjust course",
                    status: "steering"
                )
            ]
        )
        XCTAssertFalse(model.isSending)
    }

    func testArchiveThreadUsesClientAndClearsSelectedThread() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let thread = makeThread(id: "thread-archive", cwd: "/tmp/project")
        let recorder = ThreadMutationRecorder()
        var client = CodexServerClient()
        client.archiveThread = { threadID in
            await recorder.recordArchive(threadID: threadID)
        }
        client.listThreads = { _ in [] }
        client.listProjects = { [] }
        let model = CodexMobileViewModel(client: client)

        model.phase = CodexMobileViewModel.ConnectionPhase.connected(endpoint)
        model.threads = [thread]
        model.projects = [CodexProject(cwd: thread.cwd, threadCount: 1, updatedAt: thread.updatedAt)]
        model.selectedThreadID = thread.id
        model.selectedThread = thread
        model.messages = [CodexMessage(id: "message-1", role: .assistant, text: "Hello")]

        await model.archiveThread(thread)

        XCTAssertEqual(await recorder.archived(), [thread.id])
        XCTAssertTrue(model.threads.isEmpty)
        XCTAssertTrue(model.projects.isEmpty)
        XCTAssertNil(model.selectedThreadID)
        XCTAssertNil(model.selectedThread)
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertNil(model.statusMessage)
    }

    func testDeleteThreadUsesClientAndClearsSelectedThread() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let thread = makeThread(id: "thread-delete", cwd: "/tmp/project")
        let recorder = ThreadMutationRecorder()
        var client = CodexServerClient()
        client.deleteThread = { threadID in
            await recorder.recordDelete(threadID: threadID)
        }
        client.listThreads = { _ in [] }
        client.listProjects = { [] }
        let model = CodexMobileViewModel(client: client)

        model.phase = CodexMobileViewModel.ConnectionPhase.connected(endpoint)
        model.threads = [thread]
        model.projects = [CodexProject(cwd: thread.cwd, threadCount: 1, updatedAt: thread.updatedAt)]
        model.selectedThreadID = thread.id
        model.selectedThread = thread
        model.messages = [CodexMessage(id: "message-1", role: .assistant, text: "Hello")]

        await model.deleteThread(thread)

        XCTAssertEqual(await recorder.deleted(), [thread.id])
        XCTAssertTrue(model.threads.isEmpty)
        XCTAssertTrue(model.projects.isEmpty)
        XCTAssertNil(model.selectedThreadID)
        XCTAssertNil(model.selectedThread)
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertNil(model.statusMessage)
    }

    private func successfulClient(recording recorder: ConnectionRecorder) -> CodexServerClient {
        var client = CodexServerClient()
        client.notifications = {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
        client.connectionEvents = {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
        client.connect = { endpoint, handshakeTimeout in
            await recorder.record(endpoint, handshakeTimeout: handshakeTimeout)
        }
        client.listThreads = { _ in [] }
        client.listProjects = { [] }
        client.listModels = { _ in [] }
        client.readConfig = { _ in
            CodexConfigSnapshot(model: nil, modelProvider: nil, reasoningEffort: nil)
        }
        return client
    }

    private func makeThread(id: String, cwd: String) -> CodexThread {
        CodexThread(
            id: id,
            preview: "A useful chat",
            cwd: cwd,
            modelProvider: "openai",
            source: "test",
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2),
            turns: []
        )
    }
}
