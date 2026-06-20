import CodexConnectionKit
import Dependencies
@testable import CodexMobile
import XCTest

private struct CapturedTurnRequest: Equatable, Sendable {
    let threadID: String
    let text: String
    let cwd: String?
    let model: String?
    let reasoningEffort: CodexReasoningEffort?
}

private actor TurnRequestRecorder {
    private var request: CapturedTurnRequest?

    func record(_ request: CapturedTurnRequest) {
        self.request = request
    }

    func recordedRequest() -> CapturedTurnRequest? {
        request
    }
}

private actor ConnectionRecorder {
    private var endpoints: [CodexServerEndpoint] = []

    func record(_ endpoint: CodexServerEndpoint) {
        endpoints.append(endpoint)
    }

    func connectionCount() -> Int {
        endpoints.count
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
        let model = withDependencies {
            $0.codexServiceDiscovery.discover = { _ in
                [endpoint]
            }
        } operation: {
            CodexMobileViewModel()
        }

        await model.scan()

        XCTAssertEqual(model.endpoints, [endpoint])
        XCTAssertEqual(model.phase, .idle)
    }

    func testForegroundReconnectsWhenPreviouslyConnected() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let recorder = ConnectionRecorder()
        let model = withDependencies {
            $0.codexServerClient.connect = { endpoint in
                await recorder.record(endpoint)
            }
            $0.codexServerClient.listThreads = { _ in [] }
            $0.codexServerClient.listProjects = { [] }
            $0.codexServerClient.listModels = { _ in [] }
            $0.codexServerClient.readConfig = { _ in
                CodexConfigSnapshot(model: nil, modelProvider: nil, reasoningEffort: nil)
            }
        } operation: {
            CodexMobileViewModel()
        }

        await model.connect(to: endpoint)
        model.phase = .failed("Connection lost")

        await model.reconnectIfNeededAfterForeground()

        XCTAssertEqual(await recorder.connectionCount(), 2)
        XCTAssertEqual(model.phase, .connected(endpoint))
    }

    func testSendComposerMessageUsesInjectedClientAndUUID() async {
        let endpoint = CodexServerEndpoint(name: "Desktop", host: "desktop.local", port: 8765)
        let fixedUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let recorder = TurnRequestRecorder()
        let model = withDependencies {
            $0.uuid = .constant(fixedUUID)
            $0.codexServerClient.startTurn = { threadID, text, cwd, model, reasoningEffort in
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
        } operation: {
            CodexMobileViewModel()
        }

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
}
