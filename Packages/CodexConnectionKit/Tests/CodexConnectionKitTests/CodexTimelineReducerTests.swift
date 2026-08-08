import CodexConnectionKit
import Testing

struct CodexTimelineReducerTests {
    @Test func `Loaded thread rebuilds messages and active turn`() {
        // Given a thread snapshot with one active turn and one user message.
        var state = CodexTimelineState()
        let thread = CodexThread(
            id: "thread-1",
            preview: "Preview",
            cwd: "/tmp/project",
            modelProvider: "openai",
            source: "test",
            activeTurnID: "turn-1",
            createdAt: nil,
            updatedAt: nil,
            turns: [
                CodexTurn(
                    id: "turn-1",
                    status: "running",
                    items: [
                        .object([
                            "id": .string("user-1"),
                            "type": .string("userMessage"),
                            "content": .array([.string("Hello")])
                        ])
                    ]
                )
            ]
        )

        // When the snapshot is loaded into the timeline reducer.
        CodexTimelineReducer.reduce(&state, event: .loadedThread(thread))

        // Then the reducer rebuilds display messages and tracks the active turn.
        #expect(state.activeTurnID == "turn-1")
        #expect(
            state.messages == [
                CodexMessage(
                    id: "user-1",
                    role: .user,
                    text: "Hello"
                )
            ]
        )
    }

    @Test func `Local messages append optimistic items`() {
        // Given an empty timeline state.
        var state = CodexTimelineState()

        // When local user and steer messages are applied optimistically.
        CodexTimelineReducer.reduce(
            &state,
            event: .localUserMessage(id: "local-1", text: "Start")
        )
        CodexTimelineReducer.reduce(
            &state,
            event: .localSteerMessage(id: "local-2", text: "Adjust")
        )

        // Then both messages are appended with the expected display roles and status.
        #expect(
            state.messages == [
                CodexMessage(
                    id: "local-1",
                    role: .user,
                    text: "Start",
                    deliveryState: .pending
                ),
                CodexMessage(
                    id: "local-2",
                    role: .user,
                    text: "Adjust",
                    status: "steering",
                    deliveryState: .pending
                )
            ]
        )
    }

    @Test func `Local message delivery can fail and retry without losing text`() {
        var state = CodexTimelineState()
        CodexTimelineReducer.reduce(
            &state,
            event: .localUserMessage(id: "local-1", text: "Keep this")
        )

        CodexTimelineReducer.reduce(
            &state,
            event: .localMessageDeliveryUpdated(id: "local-1", state: .failed)
        )
        #expect(
            state.messages == [
                CodexMessage(
                    id: "local-1",
                    role: .user,
                    text: "Keep this",
                    deliveryState: .failed
                )
            ]
        )

        CodexTimelineReducer.reduce(
            &state,
            event: .localUserMessage(id: "local-1", text: "Keep this")
        )
        #expect(state.messages.count == 1)
        #expect(state.messages.first?.deliveryState == .pending)
    }

    @Test func `Server notifications stream and complete assistant message`() {
        // Given a timeline with an active turn.
        var state = CodexTimelineState(activeTurnID: "turn-1")

        // When assistant delta notifications arrive for the selected thread.
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "itemId": .string("agent-1"),
                        "delta": .string("Hel")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "itemId": .string("agent-1"),
                        "delta": .string("lo")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        // Then the reducer accumulates a running assistant message.
        #expect(
            state.messages == [
                CodexMessage(
                    id: "agent-1",
                    role: .assistant,
                    text: "Hello",
                    status: "running"
                )
            ]
        )
        #expect(state.activity == .responding)

        // When the server sends the completed assistant item.
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/completed",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "item": .object([
                            "id": .string("agent-1"),
                            "type": .string("agentMessage"),
                            "text": .string("Hello.")
                        ])
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        // Then the streaming message is replaced with the completed item content.
        #expect(
            state.messages == [
                CodexMessage(
                    id: "agent-1",
                    role: .assistant,
                    text: "Hello.",
                    status: "completed"
                )
            ]
        )
    }

    @Test func `Reasoning part adds newline before next delta`() {
        // Given an empty timeline state.
        var state = CodexTimelineState()

        // When reasoning deltas are separated by a summary-part notification.
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/reasoning/textDelta",
                    params: .object([
                        "thread_id": .string("thread-1"),
                        "item_id": .string("reasoning-1"),
                        "delta": .string("First")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/reasoning/summaryPartAdded",
                    params: .object([
                        "thread_id": .string("thread-1"),
                        "item_id": .string("reasoning-1")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/reasoning/summaryTextDelta",
                    params: .object([
                        "thread_id": .string("thread-1"),
                        "item_id": .string("reasoning-1"),
                        "delta": .string("Second")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        // Then the reducer preserves the part boundary with a newline.
        #expect(
            state.messages == [
                CodexMessage(
                    id: "reasoning-1",
                    role: .reasoning,
                    title: "Thinking",
                    text: "First\nSecond",
                    status: "running"
                )
            ]
        )
        #expect(state.activity == .thinking)
    }

    @Test func `Plan stream is visible and completion replaces provisional text`() {
        var state = CodexTimelineState(activeTurnID: "turn-1")

        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/started",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "item": .object([
                            "id": .string("plan-1"),
                            "type": .string("plan"),
                            "text": .string("")
                        ])
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/plan/delta",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "itemId": .string("plan-1"),
                        "delta": .string("Provisional plan")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        #expect(
            state.messages == [
                CodexMessage(
                    id: "plan-1",
                    role: .assistant,
                    title: "Plan",
                    text: "Provisional plan",
                    status: "running"
                )
            ]
        )
        #expect(state.activity == .responding)

        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/completed",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "item": .object([
                            "id": .string("plan-1"),
                            "type": .string("plan"),
                            "text": .string("Authoritative plan")
                        ])
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        #expect(state.messages.first?.text == "Authoritative plan")
        #expect(state.messages.first?.status == "completed")
    }

    @Test func `Command output streams beneath its command`() {
        var state = CodexTimelineState(activeTurnID: "turn-1")

        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/started",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "item": .object([
                            "id": .string("command-1"),
                            "type": .string("commandExecution"),
                            "command": .string("pwd"),
                            "status": .string("inProgress")
                        ])
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/commandExecution/outputDelta",
                    params: .object([
                        "thread_id": .string("thread-1"),
                        "turn_id": .string("turn-1"),
                        "item_id": .string("command-1"),
                        "delta": .string("/tmp/project\n")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        #expect(
            state.messages == [
                CodexMessage(
                    id: "command-1",
                    role: .tool,
                    title: "Command",
                    text: "pwd\n\n/tmp/project\n",
                    status: "running"
                )
            ]
        )
        #expect(state.activity == .processing("Command"))
    }

    @Test func `File change output streams and completes without a refresh`() {
        var state = CodexTimelineState(activeTurnID: "turn-1")

        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/started",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "item": .object([
                            "id": .string("files-1"),
                            "type": .string("fileChange"),
                            "changes": .array([]),
                            "status": .string("inProgress")
                        ])
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/fileChange/outputDelta",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "itemId": .string("files-1"),
                        "delta": .string("Applied patch")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        #expect(state.messages.first?.title == "Files")
        #expect(state.messages.first?.text == "0 file change(s)\n\nApplied patch")
        #expect(state.messages.first?.status == "running")

        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/completed",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "item": .object([
                            "id": .string("files-1"),
                            "type": .string("fileChange"),
                            "changes": .array([
                                .object([
                                    "path": .string("Sources/App.swift")
                                ])
                            ]),
                            "status": .string("completed")
                        ])
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        #expect(state.messages.first?.text == "1 file change(s)")
        #expect(state.messages.first?.status == "completed")
    }

    @Test func `Notifications for other threads are ignored`() {
        // Given a timeline with an existing message for the selected thread.
        var state = CodexTimelineState(messages: [
            CodexMessage(id: "agent-1", role: .assistant, text: "Existing")
        ])

        // When a server notification arrives for another thread.
        CodexTimelineReducer.reduce(
            &state,
            event: .serverNotification(
                CodexServerNotification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread-2"),
                        "itemId": .string("agent-2"),
                        "delta": .string("Ignored")
                    ])
                ),
                selectedThreadID: "thread-1"
            )
        )

        // Then the selected thread timeline is unchanged.
        #expect(
            state.messages == [
                CodexMessage(id: "agent-1", role: .assistant, text: "Existing")
            ]
        )
    }
}
