# Conversation Session Lifecycle

## Purpose

Conversation UI state is owned by a `CodexConversationSessionViewModel` instance whose lifetime
matches one selected thread or one new-chat draft. `CodexMobileViewModel` continues to own
application-wide state such as the connection, project overview, available models, and the current
session reference.

```text
CodexMobileViewModel
├── connection and discovery state
├── projects, threads, models, and defaults
└── conversation: CodexConversationSessionViewModel
    ├── selected thread or draft project
    ├── timeline and active turn
    ├── composer and queued messages
    └── navigation-scoped asynchronous work
```

## Selection lifecycle

Selecting a thread performs these steps synchronously:

1. Construct a new `CodexConversationSessionViewModel`.
2. Seed it with the thread snapshot already available in the overview.
3. Cancel navigation-scoped work owned by the previous session.
4. Install the new session as the only session visible to SwiftUI.
5. Start the new session's authoritative `thread/read` and `thread/resume` work.

The detail view therefore changes immediately using the overview snapshot, while authoritative data
loads without sharing mutable timeline state with the previously selected conversation.

## Cancellation model

Cancellation is intentionally layered:

- **Explicit cancellation on replacement** is the primary mechanism. It runs immediately even when
  an RPC or caller temporarily retains the old session.
- **`deinit` cancellation** is the ownership safety net. The session-owned task captures the session
  weakly, so the task does not prevent the session from being released.
- **Cancellation checks after suspension points** prevent a response that was already in flight from
  being applied after its task was cancelled.
- **Identity checks in root callbacks** ensure model and reasoning configuration is applied only when
  the callback belongs to the currently installed session.

The transport currently uses checked continuations and has no wire-level request cancellation.
Cancelling a session task may therefore leave the corresponding RPC executing on the server until it
responds or times out. This does not compromise UI correctness: the cancelled task discards the late
result and the old session cannot mutate the newly selected session. Adding request cancellation to
`CodexClient` remains a separate transport improvement.

## Benefits

### Correct navigation

A response for thread A can mutate only thread A's retired session. It cannot replace thread B's
timeline, title, composer, queued messages, or active-turn state after the user selects B.

### Safer turn handling

Turn-start and steering results remain attached to the session that initiated them. Switching threads
does not make an old turn ID become the active turn of the newly visible conversation.

### Clear ownership

The root model owns cross-conversation state; the session model owns one conversation. This removes
the need for a single mutable object to repeatedly change identity from thread A to thread B to a new
draft.

### Predictable SwiftUI observation

Replacing the observable session reference gives SwiftUI a clear identity boundary. Views observe
only the current session and no longer receive invalidations caused by late mutations to an old
conversation. The detail view is also keyed by the session object's identity, so view-local state
such as disclosure expansion cannot leak between two conversations whose message IDs happen to
overlap.

### Deterministic cleanup

Navigation-scoped work is cancelled at the moment a new session is installed, rather than depending
on an eventual response or an incidental view disappearance.

### Focused testing

The lifecycle can be tested without UI automation: hold a thread read, replace the session, deliver
the stale response, and verify that the current session remains unchanged. Deinitialization can also
be tested independently by observing cancellation of the session-owned task.

## Invariants

- Every selected thread or new-chat draft has a distinct session instance.
- Only the current session is passed to `ThreadConversationView`.
- The detail view's structural identity changes when the session object changes.
- A session never applies a loaded thread whose ID differs from its selected thread ID.
- Root-level callbacks verify that the originating session is still current.
- Replacing a session explicitly cancels the previous session before publishing the replacement.
- Session-owned tasks must not strongly capture their owning session for the task's entire lifetime.
