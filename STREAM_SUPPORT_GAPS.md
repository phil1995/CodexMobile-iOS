# Message/Thread Stream Support Gaps

This file tracks what is still missing to reach parity with the Reference message/thread stream behavior.

## 1. Outbound RPC Coverage (high priority)

Add typed client wrappers in `CodexConnectionKit` for:

- `thread/start`
- `thread/fork`
- `thread/archive`
- `thread/compact/start`
- `thread/name/set`
- `turn/interrupt`
- `review/start`
- `respond_to_server_request` equivalent (JSON-RPC response with request id + result)

## 2. Server Request Handling (high priority)

We currently parse `item/tool/requestUserInput` notifications, but still need full request lifecycle support:

- Track inbound server requests (approval + request-user-input) in app state.
- Provide typed response APIs for:
  - approval accept/decline
  - request-user-input answers payload
- Ensure request IDs are preserved across int/string forms end-to-end.

## 3. Live Subscription Lifecycle (high priority)

Implement explicit live thread subscription support comparable to reference behavior:

- Client commands:
  - `thread_live_subscribe`
  - `thread_live_unsubscribe`
- Event handling:
  - `thread/live_attached`
  - `thread/live_detached`
  - `thread/live_heartbeat` (if emitted by backend)
- Recovery logic:
  - reconnect/resubscribe on disconnect/focus changes
  - fallback to polling when detached

## 4. Thread/Turn State Machine in iOS App Layer

Current iOS flow is request-driven and lightweight. We still need a reducer-like state model to match Reference semantics:

- processing/idle/notLoaded state per thread
- active turn id tracking per thread beyond the selected conversation
- pending interrupt queue behavior
- per-thread unread/activity timestamps
- plan state lifecycle (set/update/clear on turn completion)

## 5. Thinking/Streaming UX States (add explicitly)

Yes, this is a separate gap and should be tracked directly.

We still need explicit UI/view-model states for:

- assistant "thinking" / reasoning-in-progress state
- transition from thinking -> streaming output -> completed
- per-item progress states for:
  - command execution
  - file change output
  - plan generation
- rendering behavior for reasoning streams:
  - `item/reasoning/summaryTextDelta`
  - `item/reasoning/summaryPartAdded`
  - `item/reasoning/textDelta`
- clean handling when reasoning exists but no final assistant text yet

## 6. Event Coverage and Normalization Hardening

Already improved, but still worth tightening:

- Confirm all supported method parsers handle both camelCase and snake_case payloads.
- Validate global (non-thread) events do not get incorrectly filtered by thread scope.
- Ensure all delta parsers accept both direct string and nested `{ text: ... }` forms consistently.

## 7. UI Integration Work

Expose new stream events in `CodexMobile` UI state and views:

- render thread status changes and turn lifecycle transitions
- surface turn errors/retry signals
- optionally show token usage updates
- support request-user-input prompts in conversation UI
- support approval prompts and decisions in UI

## 8. Tests Needed

Add/extend tests for `CodexConnectionKit` and app integration:

- parser tests for every supported method
- mixed casing (camel/snake) payload fixtures
- turn completion matching with nested/different turn id shapes
- request-user-input ID decoding from top-level JSON-RPC notification id
- stream reconnection and live attach/detach behavior

## 9. Cleanup / Consolidation

There are still two stream paths in the app codebase:

- modern `NetworkConnection` path (in package/client)
- legacy `URLSessionWebSocketTask` path (`ItemEventStreamService.swift`)

Remaining task:

- consolidate to one shared stream implementation (`CodexConnectionKit`) and remove/retire legacy path.
