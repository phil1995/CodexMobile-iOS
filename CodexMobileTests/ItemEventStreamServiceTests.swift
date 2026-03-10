import Testing
@testable import CodexMobile

@MainActor
struct ItemEventStreamServiceTests {
    @Test
    func parsesItemStartedEvent() throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "item/started",
            "params": [
                "itemId": "item-1",
                "threadId": "thread-1"
            ]
        ]

        let event = ItemStreamEventParser.parse(payload: payload)

        #expect(event == .itemStarted(ItemLifecycleEvent(itemID: "item-1", threadID: "thread-1")))
    }

    @Test
    func parsesItemCompletedEventFromNestedItem() throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "item/completed",
            "params": [
                "conversationId": "thread-2",
                "item": ["id": "item-2"]
            ]
        ]

        let event = ItemStreamEventParser.parse(payload: payload)

        #expect(event == .itemCompleted(ItemLifecycleEvent(itemID: "item-2", threadID: "thread-2")))
    }

    @Test
    func parsesAgentMessageDeltaEvent() throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "item/agentMessage/delta",
            "params": [
                "itemId": "item-3",
                "delta": ["text": "hello"]
            ]
        ]

        let event = ItemStreamEventParser.parse(payload: payload)

        #expect(
            event == .agentMessageDelta(
                AgentMessageDeltaEvent(
                    itemID: "item-3",
                    threadID: nil,
                    delta: "hello"
                )
            )
        )
    }

    @Test
    func ignoresUnknownMethods() throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "turn/started",
            "params": [:]
        ]

        #expect(ItemStreamEventParser.parse(payload: payload) == nil)
    }
}
