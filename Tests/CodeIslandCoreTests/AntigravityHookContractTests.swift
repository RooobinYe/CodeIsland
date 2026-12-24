import XCTest
@testable import CodeIslandCore

/// #339 — Antigravity's PreToolUse gate fails closed and ignores `allow`, so the
/// island answers every Antigravity PreToolUse with `ask` and never holds it.
final class AntigravityHookContractTests: XCTestCase {
    func testAntigravityPreToolUseDefersToNativePermissionWithADocumentedDecision() throws {
        let stdout = try XCTUnwrap(
            AntigravityHookContract.hookStdout(source: "google-antigravity", eventName: "PreToolUse")
        )
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        )
        // Exactly one field, camelCase, from the documented vocabulary
        // (allow | deny | ask | force_ask | deny_unless_prior_grant).
        XCTAssertEqual(object.count, 1)
        XCTAssertEqual(object["decision"] as? String, "ask")
    }

    func testAliasesOfAgyGetTheSameAnswer() {
        for source in ["agy", "antigravity-cli", "Google-Antigravity"] {
            XCTAssertEqual(
                AntigravityHookContract.hookStdout(source: source, eventName: "PreToolUse"),
                #"{"decision":"ask"}"#,
                source
            )
        }
    }

    /// Gemini CLI has no PreToolUse — only agy reading `--source gemini` hooks
    /// sends one — so it gets the Antigravity answer. Gemini CLI's own
    /// BeforeTool approval keeps its blocking island card.
    func testGeminiTaggedPreToolUseIsAgyButBeforeToolIsNot() {
        XCTAssertTrue(AntigravityHookContract.isAntigravityPreToolUse(source: "gemini", eventName: "PreToolUse"))
        XCTAssertFalse(AntigravityHookContract.isAntigravityPreToolUse(source: "gemini", eventName: "BeforeTool"))
    }

    func testOtherEventsAndAgentsOweNoDecision() {
        for event in ["PostToolUse", "Stop", "PreInvocation", "PostInvocation"] {
            XCTAssertNil(AntigravityHookContract.hookStdout(source: "google-antigravity", eventName: event), event)
        }
        // The Claude-Code fork that happens to be called "antigravity" is not Google's.
        XCTAssertNil(AntigravityHookContract.hookStdout(source: "antigravity", eventName: "PreToolUse"))
        XCTAssertNil(AntigravityHookContract.hookStdout(source: "claude", eventName: "PreToolUse"))
        XCTAssertNil(AntigravityHookContract.hookStdout(source: nil, eventName: "PreToolUse"))
        XCTAssertNil(AntigravityHookContract.hookStdout(source: "google-antigravity", eventName: nil))
    }

    func testPendingBackgroundTaskStopDetection() throws {
        func makeEvent(_ dict: [String: Any]) throws -> HookEvent {
            try XCTUnwrap(HookEvent(from: JSONSerialization.data(withJSONObject: dict)))
        }

        // Non-daemon background task still running: fullyIdle == false.
        XCTAssertTrue(AntigravityHookContract.isPendingBackgroundTaskStop(try makeEvent([
            "hookEventName": "Stop",
            "conversationId": "agy-bg-1",
            "fullyIdle": false,
            "terminationReason": "NO_TOOL_CALL",
            "error": "",
        ])))

        // Fully idle (including daemon-only sessions) settles normally.
        XCTAssertFalse(AntigravityHookContract.isPendingBackgroundTaskStop(try makeEvent([
            "hookEventName": "Stop",
            "conversationId": "agy-bg-1",
            "fullyIdle": true,
            "terminationReason": "NO_TOOL_CALL",
        ])))

        // Omitted fullyIdle (other CLIs) settles normally.
        XCTAssertFalse(AntigravityHookContract.isPendingBackgroundTaskStop(try makeEvent([
            "hook_event_name": "Stop",
            "session_id": "claude-1",
        ])))

        // Non-Stop events never match.
        XCTAssertFalse(AntigravityHookContract.isPendingBackgroundTaskStop(try makeEvent([
            "hookEventName": "PreInvocation",
            "conversationId": "agy-bg-1",
            "fullyIdle": false,
        ])))

        // Interruptions, cancellations, and errors must not stay stuck in thinking.
        XCTAssertFalse(AntigravityHookContract.isPendingBackgroundTaskStop(try makeEvent([
            "hookEventName": "Stop",
            "conversationId": "agy-bg-1",
            "fullyIdle": false,
            "stop_reason": "interrupted",
        ])))
        XCTAssertFalse(AntigravityHookContract.isPendingBackgroundTaskStop(try makeEvent([
            "hookEventName": "Stop",
            "conversationId": "agy-bg-1",
            "fullyIdle": false,
            "terminationReason": "cancelled",
        ])))
        XCTAssertFalse(AntigravityHookContract.isPendingBackgroundTaskStop(try makeEvent([
            "hookEventName": "Stop",
            "conversationId": "agy-bg-1",
            "fullyIdle": false,
            "error": "rate limit exceeded",
        ])))
        XCTAssertFalse(AntigravityHookContract.isPendingBackgroundTaskStop(try makeEvent([
            "hook_event_name": "StopFailure",
            "session_id": "grok-1",
            "fullyIdle": false,
        ])))
    }
}
