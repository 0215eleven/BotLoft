import XCTest
@testable import BotLoft

final class DotDirectTests: XCTestCase {

    // MARK: - Cookie Domain Filtering & JWT Decoding

    func testCookieDomainFilteringOnlyCapturesChatGPTAndOpenAI() {
        XCTAssertTrue(DotDirectAuth.isDotCookieDomain("chatgpt.com"))
        XCTAssertTrue(DotDirectAuth.isDotCookieDomain(".chatgpt.com"))
        XCTAssertTrue(DotDirectAuth.isDotCookieDomain("auth.openai.com"))
        XCTAssertTrue(DotDirectAuth.isDotCookieDomain(".openai.com"))

        XCTAssertFalse(DotDirectAuth.isDotCookieDomain("evilchatgpt.com"))
        XCTAssertFalse(DotDirectAuth.isDotCookieDomain("openai.com.evil.org"))
        XCTAssertFalse(DotDirectAuth.isDotCookieDomain("google.com"))
        XCTAssertFalse(DotDirectAuth.isDotCookieDomain(""))

        let future = Date().addingTimeInterval(3600)
        let past = Date().addingTimeInterval(-60)
        let httpCookies: [HTTPCookie] = [
            HTTPCookie(properties: [
                .domain: ".chatgpt.com", .path: "/", .name: "__Secure-next-auth.session-token", .value: "tok1", .expires: future
            ])!,
            HTTPCookie(properties: [
                .domain: ".openai.com", .path: "/", .name: "oai-did", .value: "did1", .expires: future
            ])!,
            HTTPCookie(properties: [
                .domain: ".chatgpt.com", .path: "/", .name: "expired_tok", .value: "old", .expires: past
            ])!,
            HTTPCookie(properties: [
                .domain: "tracker.example.com", .path: "/", .name: "trk", .value: "no", .expires: future
            ])!
        ]

        let captured = DotDirectAuth.extractCookies(from: httpCookies)
        XCTAssertEqual(captured.map(\.name), ["__Secure-next-auth.session-token", "oai-did"])
    }

    func testDecodeChatGptJWTExtractsAccountPlanAndExpiry() throws {
        let payload: [String: Any] = [
            "exp": 1_900_000_000,
            "https://api.openai.com/auth": [
                "chatgpt_account_id": "acc-123",
                "chatgpt_user_id": "user-456",
                "chatgpt_plan_type": "pro"
            ],
            "https://api.openai.com/profile": [
                "email": "alice@example.com",
                "name": "Alice"
            ]
        ]
        let headerB64 = Data("{\"alg\":\"RS256\"}".utf8).base64EncodedString()
        let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [])
        let payloadB64 = payloadData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let jwt = "\(headerB64).\(payloadB64).sig"

        let decoded = DotDirectAuth.decodeChatGptJWT(jwt)
        XCTAssertEqual(decoded.chatgptAccountId, "acc-123")
        XCTAssertEqual(decoded.chatgptUserId, "user-456")
        XCTAssertEqual(decoded.planType, "pro")
        XCTAssertEqual(decoded.email, "alice@example.com")
        XCTAssertEqual(decoded.displayName, "Alice")
        XCTAssertEqual(decoded.expiresAtMs, 1_900_000_000_000)
    }

    // MARK: - Model Discovery (`model/list`) & Turn Params Encoding

    func testParseModelsAndBuildTurnStartParamsWithModel() {
        let raw: [String: Any] = [
            "data": [
                ["id": "gpt-6-astra", "displayName": "GPT-6 Astra", "isDefault": true] as [String: Any],
                ["id": "o3-pro", "display_name": "o3 Pro", "description": "Deep reasoning"] as [String: Any],
                ["id": "gpt-6-astra", "displayName": "Duplicate"] as [String: Any]
            ] as [Any]
        ]
        let models = DotDirectProtocol.parseModels(from: raw)
        XCTAssertEqual(models.count, 2)
        XCTAssertEqual(models[0].id, "gpt-6-astra")
        XCTAssertEqual(models[0].displayName, "GPT-6 Astra")
        XCTAssertTrue(models[0].isDefault)
        XCTAssertEqual(models[1].id, "o3-pro")
        XCTAssertEqual(models[1].displayName, "o3 Pro")

        let params = DotDirectProtocol.buildTurnStartParams(
            threadId: "thr_abc",
            text: "Hello Dot",
            model: "o3-pro",
            effort: "high"
        )
        XCTAssertEqual(params["threadId"] as? String, "thr_abc")
        XCTAssertEqual(params["model"] as? String, "o3-pro")
        XCTAssertEqual(params["effort"] as? String, "high")
        let input = params["input"] as? [[String: Any]]
        XCTAssertEqual(input?.first?["text"] as? String, "Hello Dot")
    }

    // MARK: - Calpico Room SSE & Two Consecutive Messages Matching

    func testCalpicoSSEAndTwoConsecutiveRoomSendsMatchReplies() {
        let sseLine = #"data: {"type":"calpico-message-add","payload":{"room_id":"room_1","message":{"id":"msg_b1","room_id":"room_1","sender":{"type":"bot","id":"tbo_1"},"content":{"text":"First Dot reply"},"created_at":"2026-12-19T10:00:05.000Z"}}}"#
        let parsedObj = DotDirectProtocol.parseSSELine(sseLine)
        XCTAssertNotNil(parsedObj)
        let ev = DotDirectProtocol.normalizeCalpicoEvent(parsedObj!, roomId: "room_1")
        if case .message(let m1) = ev {
            XCTAssertEqual(m1.id, "msg_b1")
            XCTAssertEqual(m1.role, "bot")
            XCTAssertEqual(m1.text, "First Dot reply")
        } else {
            XCTFail("Expected calpico message event")
        }

        // Turn 1: match first reply
        let turn1SentMs: Double = 1_700_000_000_000
        let msgU1 = DotDirectRoomMessage(id: "msg_u1", roomId: "room_1", role: "user", text: "Hi 1", createdAtMs: turn1SentMs)
        let msgB1 = DotDirectRoomMessage(id: "msg_b1", roomId: "room_1", role: "bot", text: "Reply 1", createdAtMs: turn1SentMs + 2000)
        let matched1 = DotDirectProtocol.matchNewRoomReplies(
            messages: [msgU1, msgB1],
            beforeIds: Set<String>(),
            sentId: "msg_u1",
            sentCreatedAtMs: turn1SentMs
        )
        XCTAssertEqual(matched1.map(\.id), ["msg_b1"])

        // Turn 2: beforeIds includes turn 1 messages; second reply still matches cleanly
        let turn2SentMs: Double = turn1SentMs + 10_000
        let msgU2 = DotDirectRoomMessage(id: "msg_u2", roomId: "room_1", role: "user", text: "Hi 2", createdAtMs: turn2SentMs)
        let msgB2 = DotDirectRoomMessage(id: "msg_b2", roomId: "room_1", role: "bot", text: "Reply 2", createdAtMs: turn2SentMs + 2000)
        let matched2 = DotDirectProtocol.matchNewRoomReplies(
            messages: [msgU1, msgB1, msgU2, msgB2],
            beforeIds: Set(["msg_u1", "msg_b1"]),
            sentId: "msg_u2",
            sentCreatedAtMs: turn2SentMs
        )
        XCTAssertEqual(matched2.map(\.id), ["msg_b2"])
    }

    // MARK: - Native App-Server Stream Accumulator (Two Consecutive Turns)

    func testNativeStreamAccumulatorHandlesReasoningToolsAndConsecutiveTurns() {
        let acc1 = DotNativeStreamAccumulator(threadId: "thr_1")
        _ = acc1.push(method: "turn/started", params: ["threadId": "thr_1", "turn": ["id": "turn_1"]])
        _ = acc1.push(method: "item/started", params: ["threadId": "thr_1", "item": ["type": "reasoning", "id": "rsn_1"]])
        _ = acc1.push(method: "item/reasoning/delta", params: ["threadId": "thr_1", "delta": "Checking facts"])
        _ = acc1.push(method: "item/started", params: ["threadId": "thr_1", "item": ["type": "agentMessage", "id": "m1"]])
        _ = acc1.push(method: "item/agentMessage/delta", params: ["threadId": "thr_1", "delta": "Hello "])
        _ = acc1.push(method: "item/agentMessage/delta", params: ["threadId": "thr_1", "delta": "world"])
        let end1 = acc1.push(method: "turn/completed", params: ["threadId": "thr_1", "turn": ["id": "turn_1", "status": "completed"]])

        if case .update(let snap1) = end1 {
            XCTAssertTrue(snap1.done)
            XCTAssertEqual(snap1.messageId, "dot_m1")
            XCTAssertEqual(snap1.text, "Hello world")
            XCTAssertEqual(snap1.thought, "Checking facts")
            XCTAssertEqual(snap1.tools.first?.name, "Thinking")
            XCTAssertEqual(snap1.tools.first?.status, "completed")
        } else {
            XCTFail("Expected completed turn 1 update")
        }

        // Turn 2 on same threadId receives second reply independently
        let acc2 = DotNativeStreamAccumulator(threadId: "thr_1")
        _ = acc2.push(method: "turn/started", params: ["threadId": "thr_1", "turn": ["id": "turn_2"]])
        _ = acc2.push(method: "item/started", params: ["threadId": "thr_1", "item": ["type": "agentMessage", "id": "m2"]])
        _ = acc2.push(method: "item/agentMessage/delta", params: ["threadId": "thr_1", "delta": "Second answer"])
        let end2 = acc2.push(method: "turn/completed", params: ["threadId": "thr_1", "turn": ["id": "turn_2", "status": "completed"]])
        if case .update(let snap2) = end2 {
            XCTAssertTrue(snap2.done)
            XCTAssertEqual(snap2.messageId, "dot_m2")
            XCTAssertEqual(snap2.text, "Second answer")
        } else {
            XCTFail("Expected completed turn 2 update")
        }
    }
}
