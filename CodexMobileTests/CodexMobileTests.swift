//
//  CodexMobileTests.swift
//  CodexMobileTests
//
//  Created by Philipp Schmid on 21.02.26.
//

import Testing
@testable import CodexMobile

@MainActor
struct CodexMobileTests {

    @Test
    func keepsOptimisticUserTurnVisibleDuringAssistantStreaming() {
        let serverTurns = [
            ConversationTurn(id: "server-user-1", role: "user", text: "Earlier", timestamp: "t0")
        ]
        let optimisticTurn = PendingLocalUserTurn(
            turn: ConversationTurn(id: "local-user-1", role: "user", text: "New message", timestamp: "t1"),
            baselineMatchCount: 0
        )
        let existingTurns = serverTurns + [optimisticTurn.turn]
        let incomingTurns = serverTurns + [
            ConversationTurn(id: "assistant-draft-1", role: "assistant", text: "Reply", timestamp: "t2")
        ]

        let result = CodexMobileViewModel.mergedConversation(
            existingTurns: existingTurns,
            incomingTurns: incomingTurns,
            pendingTurns: [optimisticTurn]
        )

        #expect(
            result.turns.map(\.id) == ["server-user-1", "local-user-1", "assistant-draft-1"]
        )
        #expect(result.unresolvedPendingTurns == [optimisticTurn])
    }

    @Test
    func keepsOptimisticUserTurnAheadOfNewAssistantDrafts() {
        let existingTurns = [
            ConversationTurn(id: "server-user-1", role: "user", text: "Earlier", timestamp: "t0"),
            ConversationTurn(id: "local-user-1", role: "user", text: "Newest", timestamp: "t1")
        ]
        let optimisticTurn = PendingLocalUserTurn(
            turn: existingTurns[1],
            baselineMatchCount: 0
        )
        let incomingTurns = [
            ConversationTurn(id: "server-user-1", role: "user", text: "Earlier", timestamp: "t0"),
            ConversationTurn(id: "assistant-draft-1", role: "assistant", text: "Reply", timestamp: "t2")
        ]

        let result = CodexMobileViewModel.mergedConversation(
            existingTurns: existingTurns,
            incomingTurns: incomingTurns,
            pendingTurns: [optimisticTurn]
        )

        #expect(
            result.turns.map(\.id) == ["server-user-1", "local-user-1", "assistant-draft-1"]
        )
    }

    @Test
    func dropsOptimisticUserTurnAfterServerEchoesIt() {
        let optimisticTurn = PendingLocalUserTurn(
            turn: ConversationTurn(id: "local-user-1", role: "user", text: "Repeatable", timestamp: "t1"),
            baselineMatchCount: 1
        )
        let existingTurns = [
            ConversationTurn(id: "server-user-old", role: "user", text: "Repeatable", timestamp: "t0"),
            optimisticTurn.turn
        ]
        let incomingTurns = [
            ConversationTurn(id: "server-user-old", role: "user", text: "Repeatable", timestamp: "t0"),
            ConversationTurn(id: "server-user-new", role: "user", text: "Repeatable", timestamp: "t2"),
            ConversationTurn(id: "assistant-final", role: "assistant", text: "Done", timestamp: "t3")
        ]

        let result = CodexMobileViewModel.mergedConversation(
            existingTurns: existingTurns,
            incomingTurns: incomingTurns,
            pendingTurns: [optimisticTurn]
        )

        #expect(result.turns.map(\.id) == ["server-user-old", "server-user-new", "assistant-final"])
        #expect(result.unresolvedPendingTurns.isEmpty)
    }

}
