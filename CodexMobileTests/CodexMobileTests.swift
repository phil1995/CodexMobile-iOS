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

private actor ThreadReadRecorder {
    private var threadIDs: [String] = []

    func record(_ threadID: String) {
        threadIDs.append(threadID)
    }

    func recordedThreadIDs() -> [String] {
        threadIDs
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

private actor ThreadReadGate {
    private let immediateThreads: [String: CodexThread]
    private var requestedThreadIDs = Set<String>()
    private var continuations: [String: CheckedContinuation<CodexThread, Error>] = [:]

    init(immediateThreads: [String: CodexThread] = [:]) {
        self.immediateThreads = immediateThreads
    }

    func read(_ threadID: String) async throws -> CodexThread {
        requestedThreadIDs.insert(threadID)
        if let thread = immediateThreads[threadID] {
            return thread
        }

        return try await withCheckedThrowingContinuation { continuation in
            continuations[threadID] = continuation
        }
    }

    func hasRequested(_ threadID: String) -> Bool {
        requestedThreadIDs.contains(threadID)
    }

    func resume(with thread: CodexThread) {
        continuations.removeValue(forKey: thread.id)?.resume(returning: thread)
    }
}

private actor CancellationProbe {
    private var started = false
    private var cancelled = false

    func waitUntilCancelled() async throws {
        started = true
        try await withTaskCancellationHandler {
            try await Task.sleep(for: .seconds(60))
        } onCancel: {
            Task { await self.recordCancellation() }
        }
    }

    func didStart() -> Bool {
        started
    }

    func wasCancelled() -> Bool {
        cancelled
    }

    private func recordCancellation() {
        cancelled = true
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

    func testActiveTurnWithoutStreamingMessageShowsProcessingActivity() {
        let activity = CodexConversationTimeline.activity(
            activeTurnID: "turn-active",
            messages: []
        )

        XCTAssertEqual(activity, .processing(nil))
        XCTAssertEqual(activity.title, "Processing")
        XCTAssertTrue(activity.isActive)
    }

    func testStreamingReasoningShowsThinkingActivity() {
        let activity = CodexConversationTimeline.activity(
            activeTurnID: "turn-active",
            messages: [
                CodexMessage(
                    id: "reasoning-1",
                    role: .reasoning,
                    title: "Thinking",
                    text: "Checking the current state.",
                    status: "running"
                )
            ]
        )

        XCTAssertEqual(activity, .thinking)
        XCTAssertEqual(activity.title, "Thinking")
    }

    func testStreamingReasoningShowsThinkingActivityWithoutActiveTurnID() {
        let activity = CodexConversationTimeline.activity(
            activeTurnID: nil,
            messages: [
                CodexMessage(
                    id: "reasoning-1",
                    role: .reasoning,
                    title: "Thinking",
                    text: "",
                    status: "running"
                )
            ]
        )

        XCTAssertEqual(activity, .thinking)
        XCTAssertTrue(activity.isActive)
    }

    func testCompletedActiveTurnIsIdle() {
        let activity = CodexConversationTimeline.activity(
            activeTurnID: nil,
            messages: [
                CodexMessage(
                    id: "reasoning-1",
                    role: .reasoning,
                    title: "Thinking",
                    text: "Checked the current state.",
                    status: "completed"
                )
            ]
        )

        XCTAssertEqual(activity, .idle)
        XCTAssertFalse(activity.isActive)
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

    func testSelectingAnotherThreadCancelsAndIsolatesThePreviousConversationSession() async {
        let threadA = makeThread(
            id: "thread-a",
            cwd: "/tmp/project-a",
            turns: [
                CodexTurn(
                    id: "turn-a",
                    status: "completed",
                    items: [
                        .object([
                            "id": .string("agent-a"),
                            "type": .string("agentMessage"),
                            "text": .string("Thread A")
                        ])
                    ]
                )
            ]
        )
        let threadB = makeThread(
            id: "thread-b",
            cwd: "/tmp/project-b",
            turns: [
                CodexTurn(
                    id: "turn-b",
                    status: "completed",
                    items: [
                        .object([
                            "id": .string("agent-b"),
                            "type": .string("agentMessage"),
                            "text": .string("Thread B")
                        ])
                    ]
                )
            ]
        )
        let gate = ThreadReadGate(immediateThreads: [threadB.id: threadB])
        var client = CodexServerClient()
        client.readThread = { threadID in
            try await gate.read(threadID)
        }
        client.resumeThread = { _, _, _ in
            throw TestError()
        }
        let model = CodexMobileViewModel(client: client)

        model.selectThread(threadA)
        let requestedA = await waitUntil { await gate.hasRequested(threadA.id) }
        XCTAssertTrue(requestedA)
        let sessionA = model.conversation
        XCTAssertTrue(sessionA.isLoadingThread)

        model.selectThread(threadB)

        XCTAssertTrue(model.conversation !== sessionA)
        XCTAssertFalse(sessionA.isLoadingThread)
        XCTAssertEqual(model.selectedThreadID, threadB.id)
        XCTAssertEqual(model.messages.first?.text, "Thread B")

        await gate.resume(with: threadA)
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(model.selectedThreadID, threadB.id)
        XCTAssertEqual(model.selectedThread?.id, threadB.id)
        XCTAssertEqual(model.messages.first?.text, "Thread B")
    }

    func testConversationSessionDeinitCancelsItsOwnedLoadTask() async {
        let thread = makeThread(id: "thread-cancelled", cwd: "/tmp/project")
        let probe = CancellationProbe()
        var client = CodexServerClient()
        client.readThread = { _ in
            try await probe.waitUntilCancelled()
            throw TestError()
        }

        var session: CodexConversationSessionViewModel? = CodexConversationSessionViewModel(client: client)
        weak let weakSession = session
        session?.prepareExistingChat(thread)
        session?.loadExistingChat(
            model: nil,
            refreshThreads: {},
            didLoadSession: { _ in },
            didFinish: {}
        )

        let didStart = await waitUntil { await probe.didStart() }
        XCTAssertTrue(didStart)

        session = nil

        let wasCancelled = await waitUntil { await probe.wasCancelled() }
        XCTAssertTrue(wasCancelled)
        XCTAssertNil(weakSession)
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
        let recordedAttempts = await recorder.recordedAttempts()
        XCTAssertEqual(
            recordedAttempts,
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
        let recordedAttempts = await recorder.recordedAttempts()
        XCTAssertEqual(
            recordedAttempts,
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

    func testForegroundWhileConnectedRefreshesSelectedThreadAuthoritatively() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let selectedThread = makeThread(
            id: "thread-selected",
            cwd: "/tmp/project",
            turns: [
                CodexTurn(
                    id: "turn-completed",
                    status: "completed",
                    items: [
                        .object([
                            "id": .string("agent-1"),
                            "type": .string("agentMessage"),
                            "text": .string("Finished while suspended.")
                        ])
                    ]
                )
            ]
        )
        let readRecorder = ThreadReadRecorder()
        var client = successfulClient(recording: ConnectionRecorder())
        client.listThreads = { _ in [selectedThread] }
        client.readThread = { threadID in
            await readRecorder.record(threadID)
            return selectedThread
        }
        let model = CodexMobileViewModel(
            endpointCache: EndpointCacheBox().client(),
            client: client,
            sleep: { _ in }
        )

        await model.connect(to: endpoint)
        model.selectedThreadID = selectedThread.id
        model.conversation.activeTurnID = "turn-running"
        model.messages = [
            CodexMessage(
                id: "agent-1",
                role: .assistant,
                text: "Finished wh",
                status: "running"
            )
        ]
        model.composerText = "draft that should stay"

        await model.reconnectIfNeededAfterForeground()

        let recordedThreadIDs = await readRecorder.recordedThreadIDs()
        XCTAssertEqual(recordedThreadIDs, [selectedThread.id])
        XCTAssertNil(model.conversation.activeTurnID)
        XCTAssertEqual(model.composerText, "draft that should stay")
        XCTAssertEqual(
            model.messages,
            [
                CodexMessage(
                    id: "agent-1",
                    role: .assistant,
                    text: "Finished while suspended."
                )
            ]
        )
    }

    func testSuccessfulReconnectRefreshesSelectedThread() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let thread = makeThread(id: "thread-selected", cwd: "/tmp/project")
        let readRecorder = ThreadReadRecorder()
        var client = successfulClient(recording: ConnectionRecorder())
        client.listThreads = { _ in [thread] }
        client.readThread = { threadID in
            await readRecorder.record(threadID)
            return thread
        }
        let model = CodexMobileViewModel(
            endpointCache: EndpointCacheBox().client(),
            client: client,
            sleep: { _ in }
        )

        await model.connect(to: endpoint)
        model.selectedThreadID = thread.id
        model.phase = .failed("Connection lost")

        await model.reconnectIfNeededAfterForeground()

        let recordedThreadIDs = await readRecorder.recordedThreadIDs()
        XCTAssertEqual(recordedThreadIDs, [thread.id])
        XCTAssertEqual(model.selectedThread, thread)
    }

    func testForegroundRecoveryFlushesQueuedMessageAfterActiveTurnClears() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let completedThread = makeThread(id: "thread-selected", cwd: "/tmp/project")
        let turnRecorder = TurnRequestRecorder()
        var client = successfulClient(recording: ConnectionRecorder())
        client.listThreads = { _ in [completedThread] }
        client.readThread = { _ in completedThread }
        client.startTurn = { threadID, text, cwd, model, reasoningEffort in
            await turnRecorder.record(
                CapturedTurnRequest(
                    threadID: threadID,
                    text: text,
                    cwd: cwd,
                    model: model,
                    reasoningEffort: reasoningEffort
                )
            )
            return CodexTurn(id: "turn-follow-up", status: "running", items: [])
        }
        let model = CodexMobileViewModel(
            endpointCache: EndpointCacheBox().client(),
            client: client,
            sleep: { _ in },
            uuid: { UUID(uuidString: "00000000-0000-0000-0000-000000000004")! }
        )

        await model.connect(to: endpoint)
        model.selectedThreadID = completedThread.id
        model.selectedProjectCWD = completedThread.cwd
        model.conversation.activeTurnID = "turn-running"
        model.conversation.queuedComposerMessages = [
            QueuedComposerMessage(id: "queued-1", text: "Follow up")
        ]

        await model.reconnectIfNeededAfterForeground()

        let recordedRequest = await turnRecorder.recordedRequest()
        XCTAssertEqual(
            recordedRequest,
            CapturedTurnRequest(
                threadID: completedThread.id,
                text: "Follow up",
                cwd: completedThread.cwd,
                model: nil,
                reasoningEffort: .medium
            )
        )
        XCTAssertTrue(model.conversation.queuedComposerMessages.isEmpty)
    }

    func testForegroundRecoveryUsesBackgroundedRunningThreadEvenAfterSelectionChanges() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let backgroundedThread = makeThread(id: "thread-backgrounded", cwd: "/tmp/project")
        let selectedThread = makeThread(id: "thread-selected", cwd: "/tmp/project")
        let readRecorder = ThreadReadRecorder()
        var client = successfulClient(recording: ConnectionRecorder())
        client.listThreads = { _ in [backgroundedThread, selectedThread] }
        client.readThread = { threadID in
            await readRecorder.record(threadID)
            return threadID == backgroundedThread.id ? backgroundedThread : selectedThread
        }
        let model = CodexMobileViewModel(
            endpointCache: EndpointCacheBox().client(),
            client: client,
            sleep: { _ in }
        )

        await model.connect(to: endpoint)
        model.threads = [backgroundedThread, selectedThread]
        model.selectedThreadID = backgroundedThread.id
        model.conversation.activeTurnID = "turn-running"
        model.recordPossibleLifecycleInterruption()
        model.selectedThreadID = selectedThread.id
        model.conversation.activeTurnID = nil

        await model.reconnectIfNeededAfterForeground()

        let recordedThreadIDs = await readRecorder.recordedThreadIDs()
        XCTAssertEqual(recordedThreadIDs, [backgroundedThread.id])
        XCTAssertEqual(model.selectedThreadID, selectedThread.id)
    }

    func testRefreshDerivesProjectsFromFetchedThreads() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let thread = makeThread(id: "thread-latest", cwd: "/tmp/project")
        var client = CodexServerClient()
        client.listThreads = { _ in [thread] }
        client.listProjects = { throw TestError() }
        client.listModels = { _ in [] }
        client.readConfig = { _ in
            CodexConfigSnapshot(model: nil, modelProvider: nil, reasoningEffort: nil)
        }
        let model = CodexMobileViewModel(client: client)

        model.phase = CodexMobileViewModel.ConnectionPhase.connected(endpoint)

        await model.refreshServerState()

        XCTAssertEqual(model.threads, [thread])
        XCTAssertEqual(
            model.projects,
            [
                CodexProject(
                    cwd: thread.cwd,
                    threadCount: 1,
                    updatedAt: thread.updatedAt
                )
            ]
        )
        XCTAssertNil(model.statusMessage)
    }

    func testThreadDecodesFractionalISO8601Dates() throws {
        let data = Data(
            """
            {
              "id": "thread-fractional-date",
              "preview": "A useful chat",
              "cwd": "/tmp/project",
              "modelProvider": "openai",
              "source": "vscode",
              "created_at": "2026-06-27T08:15:30.125Z",
              "updated_at": "2026-06-27T09:45:12.500Z",
              "turns": []
            }
            """.utf8
        )

        let thread = try JSONDecoder().decode(CodexThread.self, from: data)

        let createdAt = try XCTUnwrap(thread.createdAt)
        let updatedAt = try XCTUnwrap(thread.updatedAt)
        XCTAssertEqual(createdAt.timeIntervalSince1970, 1_782_548_130.125, accuracy: 0.001)
        XCTAssertEqual(updatedAt.timeIntervalSince1970, 1_782_553_512.5, accuracy: 0.001)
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
                    text: "Hello",
                    deliveryState: .failed
                )
            ]
        )
        XCTAssertEqual(model.composerText, "  Hello  ")
        XCTAssertEqual(model.statusMessage, "Test failure")
        XCTAssertFalse(model.isSending)
    }

    func testRetryFailedMessageReusesBubbleAndClearsRestoredDraft() async {
        let fixedUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000005")!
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
            if await recorder.requestCount() == 1 {
                throw TestError()
            }
            return CodexTurn(id: "turn-retry", status: "inProgress", items: [])
        }
        let conversation = CodexConversationSessionViewModel(
            client: client,
            sleep: { _ in },
            uuid: { fixedUUID }
        )
        conversation.selectedThreadID = "thread-1"
        conversation.selectedProjectCWD = "/tmp/project"
        conversation.composerText = "  Keep my draft  "

        await conversation.sendComposerMessage(
            model: nil,
            reasoningEffort: .medium,
            ensureThread: { true },
            refreshSelectedThread: {},
            refreshThreads: {}
        )

        let messageID = "local-\(fixedUUID.uuidString)"
        XCTAssertEqual(conversation.composerText, "  Keep my draft  ")
        XCTAssertEqual(conversation.messages.first?.deliveryState, .failed)

        await conversation.retryFailedMessage(
            messageID,
            model: nil,
            reasoningEffort: .medium,
            refreshSelectedThread: {},
            refreshThreads: {}
        )

        let requestCount = await recorder.requestCount()
        XCTAssertEqual(requestCount, 2)
        XCTAssertEqual(conversation.composerText, "")
        XCTAssertEqual(conversation.messages.count, 1)
        XCTAssertEqual(conversation.messages.first?.id, messageID)
        XCTAssertNil(conversation.messages.first?.deliveryState)
        XCTAssertEqual(conversation.activeTurnID, "turn-retry")
        XCTAssertNil(conversation.statusMessage)
    }

    func testSendComposerMessageQueuesDuringActiveTurn() async {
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

    func testSteerQueuedMessageSendsQueuedFollowUp() async {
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
        let queuedMessage = QueuedComposerMessage(
            id: "queued-adjust",
            text: "Adjust course"
        )
        model.conversation.queuedComposerMessages = [queuedMessage]

        await model.steerQueuedMessage(queuedMessage)

        let recordedRequest = await recorder.recordedRequest()
        XCTAssertEqual(
            recordedRequest,
            CapturedSteerRequest(
                threadID: "thread-1",
                expectedTurnID: "turn-active",
                text: "Adjust course"
            )
        )
        XCTAssertEqual(model.conversation.activeTurnID, "turn-active")
        XCTAssertEqual(model.conversation.queuedComposerMessages, [])
        XCTAssertEqual(
            model.messages,
            [
                CodexMessage(
                    id: "local-\(fixedUUID.uuidString)",
                    role: .user,
                    text: "Adjust course"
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

        let archivedThreadIDs = await recorder.archived()
        XCTAssertEqual(archivedThreadIDs, [thread.id])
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

        let deletedThreadIDs = await recorder.deleted()
        XCTAssertEqual(deletedThreadIDs, [thread.id])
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

    private func makeThread(
        id: String,
        cwd: String,
        activeTurnID: String? = nil,
        turns: [CodexTurn] = []
    ) -> CodexThread {
        CodexThread(
            id: id,
            preview: "A useful chat",
            cwd: cwd,
            modelProvider: "openai",
            source: "test",
            activeTurnID: activeTurnID,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2),
            turns: turns
        )
    }

    private func waitUntil(
        _ condition: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        for _ in 0..<200 {
            if await condition() {
                return true
            }
            await Task.yield()
        }
        return false
    }
}
