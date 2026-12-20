import CryptoKit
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

    func testNativeStreamAccumulatorFollowsOnlyThePinnedTurn() {
        let acc = DotNativeStreamAccumulator(threadId: "thr_1")
        // Another turn was already running in the thread when ours was started.
        _ = acc.push(method: "turn/started", params: ["threadId": "thr_1", "turn": ["id": "turn_other"]])
        _ = acc.push(method: "item/agentMessage/delta", params: ["threadId": "thr_1", "turnId": "turn_other", "delta": "not ours"])
        XCTAssertEqual(acc.text, "not ours")

        acc.pinTurn("turn_mine")
        XCTAssertEqual(acc.remoteTurnId, "turn_mine")
        XCTAssertEqual(acc.text, "")

        let foreignEnd = acc.push(
            method: "turn/completed",
            params: ["threadId": "thr_1", "turn": ["id": "turn_other", "status": "completed"]]
        )
        if case .ignored = foreignEnd {} else {
            XCTFail("The other turn's completion must not end ours")
        }

        _ = acc.push(method: "item/agentMessage/delta", params: ["threadId": "thr_1", "turnId": "turn_mine", "delta": "Hi all"])
        let end = acc.push(
            method: "turn/completed",
            params: ["threadId": "thr_1", "turn": ["id": "turn_mine", "status": "completed"]]
        )
        if case .update(let snap) = end {
            XCTAssertTrue(snap.done)
            XCTAssertEqual(snap.text, "Hi all")
        } else {
            XCTFail("Expected our turn to complete")
        }
    }

    func testNativeTurnEndingWithoutTextReportsWhy() {
        let withError = DotNativeStreamAccumulator(threadId: "thr_1")
        let failed = withError.push(
            method: "turn/completed",
            params: Self.jsonObject("""
            {"threadId":"thr_1","turn":{"id":"t1","status":"interrupted","error":{"message":"Usage limit reached"}}}
            """)
        )
        if case .failed(let message) = failed {
            XCTAssertEqual(message, "Usage limit reached")
        } else {
            XCTFail("Expected the turn's own error")
        }

        let silent = DotNativeStreamAccumulator(threadId: "thr_1")
        let ended = silent.push(
            method: "turn/completed",
            params: ["threadId": "thr_1", "turn": ["id": "t2", "status": "interrupted"]]
        )
        if case .update(let snap) = ended {
            XCTAssertTrue(snap.done)
            XCTAssertEqual(snap.text, "")
        } else {
            XCTFail("Expected a finished turn without text")
        }
        XCTAssertEqual(silent.completionStatus, "interrupted")

        XCTAssertEqual(
            DotDirectError.emptyReply("interrupted").errorDescription?.contains("interrupted"),
            true
        )
        XCTAssertEqual(DotDirectError.emptyReply("completed").errorDescription?.contains("completed"), false)
        XCTAssertNotNil(DotDirectError.emptyReply(nil).errorDescription)
    }

    func testLatestNativeReplyTextReadsMessagesAfterTheLastUserMessage() {
        let thread = Self.jsonObject("""
        {"thread":{"id":"thr_1","turns":[
          {"id":"t1","items":[
            {"type":"userMessage","id":"u1","content":[{"type":"text","text":"first question"}]},
            {"type":"agentMessage","id":"a1","text":"first answer"}
          ]},
          {"id":"t2","items":[
            {"type":"userMessage","id":"u2","content":[{"type":"text","text":"hello everyone"}]},
            {"type":"reasoning","id":"r1"},
            {"type":"agentMessage","id":"a2","text":"Hello!"},
            {"type":"agentMessage","id":"a3","text":" What shall we talk about? "}
          ]}
        ]}}
        """)
        XCTAssertEqual(DotDirectProtocol.latestNativeReplyText(from: thread), "Hello!\n\nWhat shall we talk about?")

        let unanswered = Self.jsonObject("""
        {"thread":{"turns":[{"id":"t1","items":[
          {"type":"userMessage","id":"u1","content":[{"type":"text","text":"anyone?"}]}
        ]}]}}
        """)
        XCTAssertEqual(DotDirectProtocol.latestNativeReplyText(from: unanswered), "")
        XCTAssertEqual(DotDirectProtocol.latestNativeReplyText(from: Self.jsonObject("""
        {"thread":{"id":"thr_1"}}
        """)), "")
    }

    private static func jsonObject(_ text: String) -> [String: Any] {
        let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        return (parsed as? [String: Any]) ?? [:]
    }

    func testOnlyDroppedConnectionsAreRetriedBeforeATurnStarts() {
        XCTAssertTrue(DotDirectClient.isRetryableConnectionError(
            NSError(domain: NSPOSIXErrorDomain, code: 53, userInfo: nil)
        ))
        XCTAssertTrue(DotDirectClient.isRetryableConnectionError(URLError(.networkConnectionLost)))
        XCTAssertTrue(DotDirectClient.isRetryableConnectionError(DotDirectError.network("socket closed")))

        XCTAssertFalse(DotDirectClient.isRetryableConnectionError(URLError(.cancelled)))
        XCTAssertFalse(DotDirectClient.isRetryableConnectionError(CancellationError()))
        XCTAssertFalse(DotDirectClient.isRetryableConnectionError(DotDirectError.cancelled))
        XCTAssertFalse(DotDirectClient.isRetryableConnectionError(DotDirectError.unauthorized("expired")))
        XCTAssertFalse(DotDirectClient.isRetryableConnectionError(DotDirectError.httpError(400, "bad model")))
    }

    // MARK: - OpenAI Official OAuth PKCE

    func testPKCEPairAndAuthorizeURLParameters() {
        let pair = DotOAuthSession.generatePKCEPair()
        XCTAssertGreaterThanOrEqual(pair.verifier.count, 43)
        XCTAssertFalse(pair.verifier.contains("+"))
        XCTAssertFalse(pair.verifier.contains("/"))
        XCTAssertFalse(pair.verifier.contains("="))

        let expectedChallenge = DotOAuthSession.base64URLEncode(Data(SHA256.hash(data: Data(pair.verifier.utf8))))
        XCTAssertEqual(pair.challenge, expectedChallenge)

        let state = DotOAuthSession.generateOAuthState()
        XCTAssertGreaterThanOrEqual(state.count, 32)

        let redirectURI = DotOAuthSession.redirectURI(port: 1455)
        XCTAssertEqual(redirectURI, "http://localhost:1455/auth/callback")

        let url = DotOAuthSession.buildAuthorizeURL(
            redirectURI: redirectURI,
            codeChallenge: pair.challenge,
            state: state
        )
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        XCTAssertEqual(comps?.scheme, "https")
        XCTAssertEqual(comps?.host, "auth.openai.com")
        XCTAssertEqual(comps?.path, "/oauth/authorize")

        let query = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["client_id"], DotOAuthSession.clientId)
        XCTAssertEqual(query["redirect_uri"], redirectURI)
        XCTAssertEqual(query["scope"], DotOAuthSession.scope)
        XCTAssertEqual(query["code_challenge"], pair.challenge)
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["id_token_add_organizations"], "true")
        XCTAssertEqual(query["codex_cli_simplified_flow"], "true")
        XCTAssertEqual(query["originator"], "codex_cli_rs")
        XCTAssertEqual(query["state"], state)
    }

    func testLoopbackCallbackHTTPRequestParsing() {
        let okReq = "GET /auth/callback?code=ac_12345&state=st_abc HTTP/1.1\r\nHost: localhost:1455\r\n\r\n"
        switch DotOAuthSession.parseCallbackHTTPRequest(okReq) {
        case .success(let res):
            XCTAssertEqual(res.code, "ac_12345")
            XCTAssertEqual(res.state, "st_abc")
        case .failure(let err):
            XCTFail("Expected success, got \(err)")
        }

        let errReq = "GET /auth/callback?error=access_denied&error_description=User%20denied HTTP/1.1\r\nHost: localhost:1455\r\n\r\n"
        if case .failure(.providerError(let msg)) = DotOAuthSession.parseCallbackHTTPRequest(errReq) {
            XCTAssertTrue(msg.contains("User denied"))
        } else {
            XCTFail("Expected provider error")
        }

        let wrongPath = "GET /other?code=123 HTTP/1.1\r\nHost: localhost:1455\r\n\r\n"
        if case .failure(.invalidCallback) = DotOAuthSession.parseCallbackHTTPRequest(wrongPath) {
            // expected
        } else {
            XCTFail("Expected invalid callback error for unexpected path")
        }
    }

    func testManualCallbackInputParsing() throws {
        let urlInput = "http://localhost:1455/auth/callback?code=code_xyz&state=st_99"
        if case .success(.authCode(let code, let state)) = DotOAuthSession.parseManualCallbackInput(urlInput) {
            XCTAssertEqual(code, "code_xyz")
            XCTAssertEqual(state, "st_99")
        } else {
            XCTFail("Expected authCode from full callback URL")
        }

        if case .success(.authCode(let code, let state)) = DotOAuthSession.parseManualCallbackInput("?code=bare_code&state=s1") {
            XCTAssertEqual(code, "bare_code")
            XCTAssertEqual(state, "s1")
        } else {
            XCTFail("Expected authCode from query string")
        }

        let jwt = try makeTestJWT([
            "exp": 1_900_000_000,
            "email": "bob@example.com"
        ])
        if case .success(.accessToken(let token)) = DotOAuthSession.parseManualCallbackInput("Bearer \(jwt)") {
            XCTAssertEqual(token, jwt)
        } else {
            XCTFail("Expected accessToken from Bearer JWT")
        }

        if case .failure = DotOAuthSession.parseManualCallbackInput("not-a-valid-input") {
            // expected
        } else {
            XCTFail("Expected failure for invalid manual input")
        }
    }

    func testTokenEndpointResponseParsingAndRefreshFallback() throws {
        let accessJWT = try makeTestJWT([
            "exp": 1_900_000_000,
            "https://api.openai.com/auth": [
                "chatgpt_account_id": "acc-oauth-1",
                "chatgpt_plan_type": "plus"
            ]
        ])
        let idJWT = try makeTestJWT([
            "email": "CaroL@Example.com",
            "name": "Carol"
        ])
        let tokenJSON: [String: Any] = [
            "access_token": accessJWT,
            "refresh_token": "rt_initial",
            "id_token": idJWT,
            "expires_in": 3600
        ]
        let data = try JSONSerialization.data(withJSONObject: tokenJSON, options: [])
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

        let firstResult = DotOAuthSession.parseTokenEndpointResponse(statusCode: 200, body: data, now: fixedNow)
        guard case .success(let creds) = firstResult else {
            return XCTFail("Expected valid parsed OAuth credentials")
        }
        XCTAssertEqual(creds.accessToken, accessJWT)
        XCTAssertEqual(creds.refreshToken, "rt_initial")
        XCTAssertEqual(creds.idToken, idJWT)
        XCTAssertEqual(creds.authMethod, DotDirectAuth.authMethodOAuthPKCE)
        XCTAssertEqual(creds.chatgptAccountId, "acc-oauth-1")
        XCTAssertEqual(creds.planType, "plus")
        XCTAssertEqual(creds.email, "carol@example.com")
        XCTAssertEqual(creds.displayName, "Carol")
        XCTAssertEqual(creds.expiresAtMs, (1_800_000_000 + 3600) * 1000)
        XCTAssertTrue(creds.canRefreshOAuth)

        // Expired access token remains usable when refreshToken is present
        let futureDate = Date(timeIntervalSince1970: 1_800_010_000)
        XCTAssertTrue(creds.isAccessTokenExpired(at: futureDate))
        XCTAssertTrue(creds.isUsableOrRefreshable(at: futureDate))

        // Refresh response without email/refresh_token preserves previous metadata
        let refreshedData = try JSONSerialization.data(withJSONObject: ["access_token": accessJWT, "expires_in": 7200], options: [])
        guard case .success(let refreshed) = DotOAuthSession.parseTokenEndpointResponse(
            statusCode: 200,
            body: refreshedData,
            existing: creds,
            now: futureDate
        ) else {
            return XCTFail("Expected refreshed credentials")
        }
        XCTAssertEqual(refreshed.refreshToken, "rt_initial")
        XCTAssertEqual(refreshed.email, "carol@example.com")
        XCTAssertEqual(refreshed.deviceId, creds.deviceId)
    }

    // MARK: - Official Thread Safety & Stop Fix Regression Guards

    func testThreadAndTurnParamsNeverOverrideApprovalPolicyOrServiceTier() {
        let resumeParams = DotDirectProtocol.buildThreadResumeParams(threadId: "thr_official", model: "gpt-6-astra")
        XCTAssertEqual(resumeParams["threadId"] as? String, "thr_official")
        XCTAssertEqual(resumeParams["model"] as? String, "gpt-6-astra")
        XCTAssertNil(resumeParams["approvalPolicy"])
        XCTAssertNil(resumeParams["serviceTier"])

        let startParams = DotDirectProtocol.buildThreadStartParams(model: "gpt-6-astra")
        XCTAssertEqual(startParams["model"] as? String, "gpt-6-astra")
        XCTAssertNil(startParams["approvalPolicy"])
        XCTAssertNil(startParams["serviceTier"])

        let turnParams = DotDirectProtocol.buildTurnStartParams(threadId: "thr_official", text: "Hi", model: "gpt-6-astra")
        XCTAssertNil(turnParams["approvalPolicy"])
        XCTAssertNil(turnParams["serviceTier"])

        let interruptParams = DotDirectProtocol.buildTurnInterruptParams(threadId: "thr_official", turnId: "turn_42")
        XCTAssertEqual(interruptParams["threadId"] as? String, "thr_official")
        XCTAssertEqual(interruptParams["turnId"] as? String, "turn_42")
    }

    // MARK: - Profile Selection, Headers & Asset Pointer Media Resolution

    func testSelectDotProfileAndBackendHeaders() {
        let profiles = DotDirectProtocol.parseProfiles(from: [
            "items": [
                ["id": "dot_del", "display_name": "Deleted", "messaging_room_id": "r0", "status": "deleting", "is_primary": true] as [String: Any],
                ["id": "dot_a", "display_name": "Alpha", "messaging_room_id": "r1", "status": "active", "aeon_kind": "orbit"] as [String: Any],
                ["id": "dot_b", "display_name": "Primary", "messaging_room_id": "r2", "status": "active", "is_primary": true] as [String: Any]
            ] as [Any]
        ])
        XCTAssertEqual(profiles.count, 2)
        XCTAssertEqual(profiles[0].aeonKind, "orbit")
        XCTAssertEqual(DotDirectProtocol.selectDotProfile(from: profiles)?.id, "dot_b")
        XCTAssertEqual(DotDirectProtocol.selectDotProfile(from: profiles, boundIdentifier: "r1")?.id, "dot_a")

        let creds = DotDirectCredentials(
            accessToken: "tok_abc",
            deviceId: "dev-123",
            chatgptAccountId: "acc-789"
        )
        let headers = DotDirectProtocol.buildBackendAPIHeaders(credentials: creds)
        XCTAssertEqual(headers["User-Agent"], DotDirectAuth.desktopUserAgent)
        XCTAssertEqual(headers["originator"], DotDirectAuth.desktopOriginator)
        XCTAssertEqual(headers["Authorization"], "Bearer tok_abc")
        XCTAssertEqual(headers["chatgpt-account-id"], "acc-789")
        XCTAssertEqual(headers["oai-did"], "dev-123")
    }

    func testAssetPointerAndMarkdownMediaExtraction() {
        XCTAssertEqual(DotDirectProtocol.extractFileId(from: "file-service://file-abc123?foo=1"), "file-abc123")
        XCTAssertEqual(DotDirectProtocol.extractFileId(from: "sediment://file_xyz789"), "file_xyz789")
        XCTAssertEqual(DotDirectProtocol.extractFileId(from: "dotfile://file_dot1"), "file_dot1")
        XCTAssertEqual(DotDirectProtocol.extractFileId(from: "https://chatgpt.com/backend-api/files/download/file_dl1"), "file_dl1")
        XCTAssertEqual(DotDirectProtocol.extractFileId(from: "https://chatgpt.com/backend-api/files/file_dl2/download"), "file_dl2")
        XCTAssertEqual(DotDirectProtocol.extractFileId(from: "https://chatgpt.com/backend-api/estuary/content?id=file_est1"), "file_est1")

        XCTAssertEqual(
            DotDirectProtocol.extractDownloadURL(from: ["file": ["signed_url": "https://cdn.example.com/img.png"]]),
            "https://cdn.example.com/img.png"
        )

        let md = "Here is the chart:\n![Sales](file-service://file_chart1)\nAnd preview ![Pic](https://cdn.example.com/a.webp)"
        let parts = DotDirectProtocol.extractMarkdownMediaParts(from: md)
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0].path, "file-service://file_chart1")
        XCTAssertEqual(parts[1].path, "https://cdn.example.com/a.webp")
    }

    // MARK: - Quota Sync (`wham/usage`) Parsing

    func testParseWhamUsagePrefersDotBucketAndParsesWindowsAndCredits() {
        let payload: [String: Any] = [
            "plan_type": "pro",
            "additional_rate_limits": [
                [
                    "limit_name": "other_feature",
                    "rate_limit": [
                        "primary_window": ["used_percent": 5, "limit_window_seconds": 18000]
                    ]
                ] as [String: Any],
                [
                    "limit_name": "aeon_dot_messages",
                    "rate_limit": [
                        "allowed": true,
                        "limit_reached": false,
                        "primary_window": [
                            "used_percent": 32.4,
                            "limit_window_seconds": 18000,
                            "reset_after_seconds": 7200
                        ],
                        "secondary_window": [
                            "used_percent": 68,
                            "limit_window_seconds": 604800,
                            "reset_after_seconds": 172800
                        ]
                    ]
                ] as [String: Any]
            ] as [Any],
            "credits": [
                "unlimited": false,
                "has_credits": true,
                "balance": "12.50"
            ]
        ]

        let quota = DotDirectProtocol.parseWhamUsage(from: payload)
        XCTAssertNotNil(quota)
        XCTAssertEqual(quota?.planPretty, "Pro")
        XCTAssertEqual(quota?.primaryWindow?.usedPercent, 32)
        XCTAssertEqual(quota?.primaryWindow?.shortLabel, "5h")
        XCTAssertEqual(quota?.primaryWindow?.resetText, "2h")
        XCTAssertEqual(quota?.secondaryWindow?.usedPercent, 68)
        XCTAssertEqual(quota?.secondaryWindow?.shortLabel, "7d")
        XCTAssertEqual(quota?.secondaryWindow?.resetText, "2d")
        XCTAssertEqual(quota?.creditsBalance, "12.50")
        XCTAssertEqual(quota?.remainingPercent, 32)
        XCTAssertEqual(quota?.isRateLimited, false)
        XCTAssertEqual(quota?.summary, "Pro · 5h 32% · 7d 68%")
    }

    func testParseWhamUsageHandlesBlockedBucketAndTopLevelFallback() {
        let blockedPayload: [String: Any] = [
            "plan_type": "plus",
            "rate_limit": [
                "allowed": false,
                "limit_reached": true,
                "primary_window": [
                    "used_percent": 80,
                    "limit_window_seconds": 18000,
                    "reset_after_seconds": 600
                ]
            ]
        ]
        let quota = DotDirectProtocol.parseWhamUsage(from: blockedPayload)
        XCTAssertNotNil(quota)
        XCTAssertEqual(quota?.bucketBlocked, true)
        XCTAssertEqual(quota?.primaryWindow?.usedPercent, 100)
        XCTAssertEqual(quota?.remainingPercent, 0)
        XCTAssertEqual(quota?.isRateLimited, true)
    }

    // MARK: - Dot Room Member Role Classification, Generation Status & Rooms Isolation

    func testParseRoomInfoCollectsDotMembersAndBaselineIds() {
        let rawRoom: [String: Any] = [
            "id": "room_1",
            "members": [
                ["account_user_id": "au_human", "display_name": "Me"] as [String: Any],
                ["account_user_id": "au_dot_1", "aeon_id": "tbo_abc", "display_name": "Dot"] as [String: Any],
                ["account_user_id": "au_dot_2", "aeon_id": "tbo_def"] as [String: Any]
            ] as [Any],
            "latest_messages": [
                ["id": "msg_old_1"] as [String: Any],
                ["id": "msg_old_2"] as [String: Any]
            ] as [Any]
        ]
        let info = DotDirectProtocol.parseRoomInfo(from: rawRoom)
        XCTAssertEqual(info.dotMemberUserIds, Set(["au_dot_1", "au_dot_2"]))
        XCTAssertEqual(info.baselineMessageIds, Set(["msg_old_1", "msg_old_2"]))
    }

    func testRoomMessageAuthorClassificationWithReferenceSamples() {
        let dotMemberIds = Set(["au_dot"])
        let emptyDotIds = Set<String>()

        // Sample 1: Dot reply with NO role, account_user_id + generation (even when dotMemberIds is empty or mismatched)
        let dotReplyNoRole: [String: Any] = [
            "id": "msg_dot_1",
            "room_id": "room_1",
            "account_user_id": "au_other_dot",
            "generation": ["status": "completed"],
            "content": ["text": "Dot 已完成检查"]
        ]
        XCTAssertFalse(DotDirectProtocol.isDotRoomUser(dotReplyNoRole, dotMemberUserIds: emptyDotIds))
        XCTAssertFalse(DotDirectProtocol.isDotRoomUser(dotReplyNoRole, dotMemberUserIds: dotMemberIds))
        let parsedDotNoRole = DotDirectProtocol.parseRoomMessage(dotReplyNoRole, fallbackRoomId: "room_1", dotMemberUserIds: emptyDotIds)
        XCTAssertEqual(parsedDotNoRole.role, "bot")
        XCTAssertEqual(parsedDotNoRole.text, "Dot 已完成检查")
        XCTAssertTrue(parsedDotNoRole.isGenerationCompleted)
        XCTAssertFalse(parsedDotNoRole.isGenerationInProgress)

        // Sample 2: Dot reply with sender_aeon_id and no role/generation
        let dotReplyAeonSender: [String: Any] = [
            "id": "msg_dot_aeon",
            "room_id": "room_1",
            "sender_aeon_id": "aeon_profile_1",
            "account_user_id": "au_unknown",
            "content": ["text": "来自 sender_aeon_id 的回复"]
        ]
        XCTAssertFalse(DotDirectProtocol.isDotRoomUser(dotReplyAeonSender, dotMemberUserIds: emptyDotIds))
        let parsedAeon = DotDirectProtocol.parseRoomMessage(dotReplyAeonSender, fallbackRoomId: "room_1", dotMemberUserIds: emptyDotIds)
        XCTAssertEqual(parsedAeon.role, "bot")

        // Sample 3: Human message with empty role, no generation, account_user_id outside Dot set
        let userEmptyRole: [String: Any] = [
            "id": "msg_user_1",
            "room_id": "room_1",
            "role": "",
            "account_user_id": "au_human",
            "content": ["text": "你好 Dot"]
        ]
        // When dotMemberIds is known -> user; when empty/uncertain -> NOT classified as user
        XCTAssertTrue(DotDirectProtocol.isDotRoomUser(userEmptyRole, dotMemberUserIds: dotMemberIds))
        XCTAssertFalse(DotDirectProtocol.isDotRoomUser(userEmptyRole, dotMemberUserIds: emptyDotIds))
        let parsedUser = DotDirectProtocol.parseRoomMessage(userEmptyRole, fallbackRoomId: "room_1", dotMemberUserIds: dotMemberIds)
        XCTAssertEqual(parsedUser.role, "user")

        // Explicit role == "user" is always user when not a Dot author
        let explicitUser: [String: Any] = [
            "id": "msg_user_2",
            "room_id": "room_1",
            "role": "user",
            "account_user_id": "au_human",
            "content": ["text": "你是谁"]
        ]
        XCTAssertTrue(DotDirectProtocol.isDotRoomUser(explicitUser, dotMemberUserIds: emptyDotIds))
    }

    func testRoomHistoryReclassifiesRawMessagesDeletedAndDescendingGeneration() {
        let dotUids = Set(["au_dot"])
        let rawHistory: [String: Any] = [
            "items": [
                [
                    "id": "msg_dot_2",
                    "room_id": "room_1",
                    "created_at": "2026-12-10T07:01:03Z",
                    "account_user_id": "au_dot",
                    "generation": ["status": "running"],
                    "content": ["text": "第二条总结消息"]
                ] as [String: Any],
                [
                    "id": "msg_dot_deleted",
                    "room_id": "room_1",
                    "deleted_at": "2026-12-10T07:01:02Z",
                    "role": "assistant",
                    "content": ["text": "已删除"]
                ] as [String: Any],
                [
                    "id": "msg_dot_1",
                    "room_id": "room_1",
                    "created_at": "2026-12-10T07:01:02Z",
                    "generation": ["status": "completed"],
                    "raw_messages": [
                        [
                            "author": ["role": "assistant"],
                            "channel": "analysis",
                            "content": ["content_type": "text", "parts": ["内部思考"]]
                        ] as [String: Any],
                        [
                            "author": ["role": "assistant"],
                            "metadata": ["is_hidden": true],
                            "content": ["content_type": "text", "parts": ["隐藏内容"]]
                        ] as [String: Any],
                        [
                            "author": ["role": "assistant"],
                            "content": ["content_type": "text", "parts": ["你好，我是 dot！"]]
                        ] as [String: Any]
                    ] as [Any]
                ] as [String: Any],
                [
                    "id": "msg_user",
                    "room_id": "room_1",
                    "created_at": "2026-12-10T07:01:01Z",
                    "role": "user",
                    "account_user_id": "au_human",
                    "request_id": "req_desc",
                    "content": ["text": "请分段回复"]
                ] as [String: Any]
            ] as [Any]
        ]

        let history = DotDirectProtocol.parseRoomHistory(from: rawHistory, roomId: "room_1", dotMemberUserIds: dotUids)
        XCTAssertEqual(history.messages.map(\.id), ["msg_user", "msg_dot_1", "msg_dot_2"])
        XCTAssertEqual(history.messages[0].role, "user")
        XCTAssertEqual(history.messages[1].role, "bot")
        XCTAssertEqual(history.messages[1].text, "你好，我是 dot！")
        XCTAssertTrue(history.messages[1].isGenerationCompleted)
        XCTAssertEqual(history.messages[2].role, "bot")
        XCTAssertTrue(history.messages[2].isGenerationInProgress)

        // SyncedMessage mapping ensures Dot messages get left-side "bot" role and "dot_" prefix
        let synced = DotDirectProtocol.toSyncedMessages(roomMessages: history.messages, botId: "b1", accountId: "a1")
        XCTAssertEqual(synced.map(\.id), ["dot_u_msg_user", "dot_msg_dot_1", "dot_msg_dot_2"])
        XCTAssertEqual(synced.map(\.role), ["user", "bot", "bot"])

        // Baseline matching extracts new Dot replies even without sentId in page or with skewed timestamps
        let matchedBySent = DotDirectProtocol.matchNewRoomReplies(
            messages: history.messages,
            beforeIds: Set(["msg_old"]),
            sentId: "msg_user",
            sentRequestId: "req_desc"
        )
        XCTAssertEqual(matchedBySent.map(\.id), ["msg_dot_1", "msg_dot_2"])

        let matchedByBaseline = DotDirectProtocol.matchNewRoomReplies(
            messages: [history.messages[1], history.messages[2]],
            beforeIds: Set(["msg_old"]),
            sentId: "msg_not_in_page",
            sentRequestId: "req_desc"
        )
        XCTAssertEqual(matchedByBaseline.map(\.id), ["msg_dot_1", "msg_dot_2"])
    }

    func testSelectDedicatedRoomProfileNeverReusesSingleChatDotRoom() {
        let singleChatPrimary = DotDirectProfile(
            id: "dot_primary",
            displayName: "Dot",
            messagingRoomId: "room_single_chat",
            status: "active",
            isPrimary: true
        )
        let dedicatedCollabRoom = DotDirectProfile(
            id: "dot_collab",
            displayName: "BotLoft Room",
            messagingRoomId: "room_collab_1",
            status: "active",
            isPrimary: false
        )
        let excluded = Set(["room_single_chat"])

        // Never returns single-chat room even if existingRoomId matches it or is nil
        XCTAssertNil(DotDirectProtocol.selectDedicatedRoomProfile(
            from: [singleChatPrimary, dedicatedCollabRoom],
            existingRoomId: nil,
            excludedSingleChatRoomIds: excluded
        ))
        XCTAssertNil(DotDirectProtocol.selectDedicatedRoomProfile(
            from: [singleChatPrimary, dedicatedCollabRoom],
            existingRoomId: "room_single_chat",
            excludedSingleChatRoomIds: excluded
        ))
        // Reuses dedicated collaboration room once bound
        let reused = DotDirectProtocol.selectDedicatedRoomProfile(
            from: [singleChatPrimary, dedicatedCollabRoom],
            existingRoomId: "room_collab_1",
            excludedSingleChatRoomIds: excluded
        )
        XCTAssertEqual(reused?.id, "dot_collab")
        XCTAssertEqual(reused?.messagingRoomId, "room_collab_1")
    }

    private func makeTestJWT(_ payload: [String: Any]) throws -> String {
        let headerB64 = Data("{\"alg\":\"RS256\"}".utf8).base64EncodedString()
        let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [])
        let payloadB64 = DotOAuthSession.base64URLEncode(payloadData)
        return "\(headerB64).\(payloadB64).sig"
    }
}
