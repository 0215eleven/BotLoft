import XCTest
@testable import BotLoft

final class HarkDirectTests: XCTestCase {

    // MARK: - SSE Parser Tests

    func testSseParserHandlesChunkBoundariesCRLFAndMultilineData() throws {
        var parser = HarkSseParser()

        // Split mid-line, mid-CRLF, and across multi-line data blocks.
        let chunks = [
            "event: mes",
            "sage\r",
            "\ndata: {\"type\":\"snap",
            "shot\"}\r\n\r\n",
            "data: line1\n",
            "data: line2\n\n"
        ]

        var frames: [HarkSseFrame] = []
        for chunk in chunks {
            frames.append(contentsOf: try parser.feed(chunk))
        }
        frames.append(contentsOf: try parser.flush())

        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0], HarkSseFrame(event: "message", data: "{\"type\":\"snapshot\"}"))
        XCTAssertEqual(frames[1], HarkSseFrame(event: "message", data: "line1\nline2"))
    }

    func testSseParserIgnoresCommentKeepalivesSoHeartbeatsEmitNoFrames() throws {
        var parser = HarkSseParser()

        let keepaliveStream = ": keepalive\n\n: beat 1\r\n: beat 2\r\n\r\n"
        let keepaliveFrames = try parser.feed(keepaliveStream)
        XCTAssertTrue(keepaliveFrames.isEmpty, "SSE comments/heartbeats must not emit frames or reset idle timer")

        let dataFrames = try parser.feed(": keepalive\ndata: {\"type\":\"patches\",\"data\":[]}\n\n")
        XCTAssertEqual(dataFrames, [HarkSseFrame(event: "message", data: "{\"type\":\"patches\",\"data\":[]}")])
    }

    func testSyncStateReturnsFalseForHeartbeatAndNoOpFrames() {
        let state = HarkConversationSyncState()

        XCTAssertFalse(state.applyFrame("{\"type\":\"heartbeat\"}"))
        XCTAssertFalse(state.applyFrame("not-json"))
        XCTAssertFalse(state.applyFrame("{\"type\":\"patches\",\"data\":[]}"))
        XCTAssertEqual(state.historyRevision, 0)
    }

    // MARK: - Send Ack & Reply ID Matching Tests (d5eaa50 regressions)

    func testSendAckPrefersServerAssignedResponseAndUserMessageIds() {
        let json: [String: Any] = [
            "messageId": "srv_user_42",
            "responseMessageId": "srv_assistant_99"
        ]
        let ack = HarkSendAck.parse(
            responseJSON: json,
            clientIdempotencyKey: "client_idem_1",
            clientResponseMessageId: "client_uuid_1"
        )
        XCTAssertEqual(ack.userMessageId, "srv_user_42")
        XCTAssertEqual(ack.responseMessageId, "srv_assistant_99")
        XCTAssertTrue(ack.serverAssignedResponseId)

        let snakeJson: [String: Any] = [
            "message_id": "srv_user_43",
            "assistantMessageId": "srv_assistant_100"
        ]
        let ack2 = HarkSendAck.parse(
            responseJSON: snakeJson,
            clientIdempotencyKey: "client_idem_2",
            clientResponseMessageId: "client_uuid_2"
        )
        XCTAssertEqual(ack2.userMessageId, "srv_user_43")
        XCTAssertEqual(ack2.responseMessageId, "srv_assistant_100")
        XCTAssertTrue(ack2.serverAssignedResponseId)

        let fallbackAck = HarkSendAck.parse(
            responseJSON: [:],
            clientIdempotencyKey: "client_idem_3",
            clientResponseMessageId: "client_uuid_3"
        )
        XCTAssertNil(fallbackAck.userMessageId)
        XCTAssertEqual(fallbackAck.responseMessageId, "client_uuid_3")
        XCTAssertFalse(fallbackAck.serverAssignedResponseId)
    }

    func testReplyMatcherMatchesServerAssignedIdViaTriggeredByMessageId() {
        let state = HarkConversationSyncState()

        let snapshot = """
        {
          "type": "snapshot",
          "shape": "records",
          "data": {
            "log": [{"id": "old_u"}, {"id": "old_a"}],
            "messages": {
              "old_u": {"role": "user", "content": "hi"},
              "old_a": {"role": "assistant", "content": "hello", "jobStatus": "completed"}
            }
          }
        }
        """
        XCTAssertTrue(state.applyFrame(snapshot))

        // Client generated UUID "client_uuid", but server assigned "srv_reply_77" linked to "srv_user_55".
        var matcher = HarkReplyMatcher(
            responseMessageId: "client_uuid",
            userMessageId: "srv_user_55",
            afterMessageIds: ["old_u", "old_a", "srv_user_55"],
            hasAfterBaseline: true
        )

        let addUserAndReply = """
        {
          "type": "patches",
          "data": [
            {
              "op": "entry_add",
              "entry": "message",
              "id": "srv_user_55",
              "value": {"role": "user", "content": "check weather"}
            },
            {
              "op": "entry_add",
              "entry": "message",
              "id": "srv_reply_77",
              "value": {
                "role": "assistant",
                "content": "Checking...",
                "isStreaming": true,
                "triggeredByMessageId": "srv_user_55"
              }
            }
          ]
        }
        """
        XCTAssertTrue(state.applyFrame(addUserAndReply))
        XCTAssertEqual(matcher.resolveTargetId(in: state), "srv_reply_77")
        XCTAssertNil(HarkConversationSyncState.replyOutcome(for: state.messages["srv_reply_77"]!))

        let finishPatch = """
        {
          "type": "patches",
          "data": [
            {
              "op": "message_update",
              "id": "srv_reply_77",
              "fields": {
                "content": "It is sunny and 24°C.",
                "jobStatus": "completed"
              }
            }
          ]
        }
        """
        XCTAssertTrue(state.applyFrame(finishPatch))
        XCTAssertEqual(matcher.resolveTargetId(in: state), "srv_reply_77")
        XCTAssertEqual(state.messages["srv_reply_77"]?.content, "It is sunny and 24°C.")
        XCTAssertEqual(HarkConversationSyncState.replyOutcome(for: state.messages["srv_reply_77"]!), .completed)
    }

    func testReplyMatcherFallsBackToOrderAfterUserMessageAndIgnoresOtherTriggeredReplies() {
        let state = HarkConversationSyncState()

        let snapshot = """
        {
          "type": "snapshot",
          "shape": "records",
          "data": {
            "log": [{"id": "prev_a"}, {"id": "u_other"}, {"id": "a_other"}, {"id": "u_mine"}],
            "messages": {
              "prev_a": {"role": "assistant", "content": "old reply", "jobStatus": "completed"},
              "u_other": {"role": "user", "content": "other prompt"},
              "a_other": {"role": "assistant", "content": "other reply", "triggeredByMessageId": "u_other", "jobStatus": "completed"},
              "u_mine": {"role": "user", "content": "my prompt"}
            }
          }
        }
        """
        XCTAssertTrue(state.applyFrame(snapshot))

        var matcher = HarkReplyMatcher(
            responseMessageId: "client_uuid_unused",
            userMessageId: "u_mine",
            afterMessageIds: ["prev_a", "u_other", "a_other", "u_mine"],
            hasAfterBaseline: true
        )

        // Before my reply arrives, must NOT match `a_other` or `prev_a`.
        XCTAssertEqual(matcher.resolveTargetId(in: state), "client_uuid_unused")

        let replyPatch = """
        {
          "type": "patches",
          "data": [
            {
              "op": "message_add",
              "id": "srv_reply_new",
              "value": {"role": "assistant", "content": "Here is your answer", "isStreaming": false}
            }
          ]
        }
        """
        XCTAssertTrue(state.applyFrame(replyPatch))
        XCTAssertEqual(matcher.resolveTargetId(in: state), "srv_reply_new")
        XCTAssertEqual(HarkConversationSyncState.replyOutcome(for: state.messages["srv_reply_new"]!), .completed)
    }

    // MARK: - Auth Cookie Classification Tests

    func testSessionCookieClassificationAndHeaderFormatting() {
        XCTAssertTrue(HarkDirectAuth.looksLikeSessionCookie("__Secure-hark.session_token"))
        XCTAssertTrue(HarkDirectAuth.looksLikeSessionCookie("__Secure-better-auth.session_token"))
        XCTAssertTrue(HarkDirectAuth.looksLikeSessionCookie("better-auth.session_token"))
        XCTAssertFalse(HarkDirectAuth.looksLikeSessionCookie("__Secure-hark.state"))
        XCTAssertFalse(HarkDirectAuth.looksLikeSessionCookie("__Secure-hark.region_flow"))
        XCTAssertFalse(HarkDirectAuth.looksLikeSessionCookie("theme"))

        XCTAssertTrue(HarkDirectAuth.isHarkCookieDomain("app.hark.com"))
        XCTAssertTrue(HarkDirectAuth.isHarkCookieDomain(".hark.com"))
        XCTAssertFalse(HarkDirectAuth.isHarkCookieDomain("evil-hark.com"))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let creds = HarkDirectCredentials(cookies: [
            HarkDirectCookie(name: "__Secure-hark.session_token", value: "tok_live", domain: "app.hark.com", expiresAt: now.timeIntervalSince1970 + 3600),
            HarkDirectCookie(name: "expired_cookie", value: "old", domain: "app.hark.com", expiresAt: now.timeIntervalSince1970 - 10)
        ])
        XCTAssertTrue(creds.hasSessionCookie)
        XCTAssertEqual(creds.cookieHeaderValue(at: now), "__Secure-hark.session_token=tok_live")
    }
}
