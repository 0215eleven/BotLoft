import XCTest
@testable import BotLoft

final class GeminiWebDirectTests: XCTestCase {

    // MARK: - Cookie Domain Filtering & SAPISIDHASH

    func testCookieDomainFilteringOnlyCapturesGoogleAndGeminiDomains() {
        XCTAssertTrue(GeminiWebDirectAuth.isGeminiWebCookieDomain("gemini.google.com"))
        XCTAssertTrue(GeminiWebDirectAuth.isGeminiWebCookieDomain(".google.com"))
        XCTAssertTrue(GeminiWebDirectAuth.isGeminiWebCookieDomain("accounts.google.com"))
        XCTAssertTrue(GeminiWebDirectAuth.isGeminiWebCookieDomain("content-push.googleapis.com"))

        XCTAssertFalse(GeminiWebDirectAuth.isGeminiWebCookieDomain("evilgoogle.com"))
        XCTAssertFalse(GeminiWebDirectAuth.isGeminiWebCookieDomain("google.com.evil.org"))
        XCTAssertFalse(GeminiWebDirectAuth.isGeminiWebCookieDomain("example.com"))
        XCTAssertFalse(GeminiWebDirectAuth.isGeminiWebCookieDomain(""))

        let future = Date().addingTimeInterval(3600)
        let past = Date().addingTimeInterval(-60)
        let httpCookies: [HTTPCookie] = [
            HTTPCookie(properties: [
                .domain: ".google.com", .path: "/", .name: "SAPISID", .value: "sap_val", .expires: future
            ])!,
            HTTPCookie(properties: [
                .domain: ".google.com", .path: "/", .name: "__Secure-1PSID", .value: "sid_val", .expires: future
            ])!,
            HTTPCookie(properties: [
                .domain: ".google.com", .path: "/", .name: "EXPIRED", .value: "old", .expires: past
            ])!,
            HTTPCookie(properties: [
                .domain: "tracker.example.com", .path: "/", .name: "TRACK", .value: "nope", .expires: future
            ])!
        ]

        let creds = GeminiWebDirectAuth.extractCredentials(from: httpCookies)
        XCTAssertNotNil(creds)
        XCTAssertEqual(creds?.cookies.map(\.name), ["SAPISID", "__Secure-1PSID"])
        XCTAssertTrue(creds?.hasSigningCookie == true)
        XCTAssertTrue(creds?.hasSessionCookie == true)
    }

    func testSapisidAuthHeaderIsDeterministicAndIncludesVariants() {
        let cookies = [
            GeminiWebDirectCookie(name: "SAPISID", value: "abc123", domain: ".google.com"),
            GeminiWebDirectCookie(name: "__Secure-1PAPISID", value: "p1val", domain: ".google.com"),
            GeminiWebDirectCookie(name: "__Secure-3PAPISID", value: "p3val", domain: ".google.com")
        ]
        let header = GeminiWebDirectAuth.buildSapisidAuthHeader(
            cookies: cookies,
            origin: "https://gemini.google.com",
            nowSec: 1_700_000_000
        )
        XCTAssertNotNil(header)
        XCTAssertTrue(header!.contains("SAPISIDHASH 1700000000_"))
        XCTAssertTrue(header!.contains("SAPISID1PHASH 1700000000_"))
        XCTAssertTrue(header!.contains("SAPISID3PHASH 1700000000_"))
    }

    // MARK: - Dynamic Model Discovery (`otAQ7b`) & Header Encoding

    func testParseModelsAndEncodeModelSelectionHeaders() {
        var status: [Any] = Array(repeating: NSNull(), count: 18)
        status[14] = 1000
        let m1: [Any] = [
            "56fdd199312815e2", "Fast", "Fast answers", NSNull(), NSNull(), NSNull(), NSNull(), NSNull(), NSNull(),
            1, "Fast", "Gemini 3 Fast", "Answers quickly", NSNull(), NSNull(), NSNull(), NSNull(), 2
        ]
        let m2: [Any] = [
            "e6fa609c3fa255c0", "Thinking", "Reasoning", NSNull(), NSNull(), NSNull(), NSNull(), NSNull(), NSNull(),
            1, "Thinking", "Gemini 3 Thinking", "Thinks deeply", NSNull(), NSNull(), NSNull(), NSNull(), 3
        ]
        let mDup: [Any] = ["56fdd199312815e2", "Duplicate"]
        status[15] = [m1, m2, mDup] as [Any]
        status[16] = [16]
        status[17] = [Int]()

        let models = GeminiWebDirectProtocol.parseModels(from: status)
        XCTAssertEqual(models.count, 2)
        XCTAssertEqual(models[0].id, "56fdd199312815e2")
        XCTAssertEqual(models[0].displayName, "Gemini 3 Fast")
        XCTAssertEqual(models[0].capacity, 3)
        XCTAssertEqual(models[0].capacityField, 12)
        XCTAssertEqual(models[0].modelNumber, 2)

        XCTAssertTrue(GeminiWebDirectProtocol.buildModelHeaders(nil).isEmpty)

        let headers12 = GeminiWebDirectProtocol.buildModelHeaders(models[0])
        XCTAssertEqual(
            headers12["x-goog-ext-525001261-jspb"],
            "[1,null,null,null,\"56fdd199312815e2\",null,null,0,[4,5,6,8],null,null,3,null,null,2]"
        )
        XCTAssertEqual(headers12["x-goog-ext-73010989-jspb"], "[0]")
        XCTAssertEqual(headers12["x-goog-ext-73010990-jspb"], "[0,0,0]")

        let cap21 = GeminiWebDirectProtocol.computeCapacity(tierFlags: [21], capabilityFlags: [])
        XCTAssertEqual(cap21.capacity, 1)
        XCTAssertEqual(cap21.capacityField, 13)

        let modelField13 = GeminiWebModelOption(
            id: "e6fa609c3fa255c0",
            displayName: "Gemini 3 Thinking",
            capacity: 2,
            capacityField: 13,
            modelNumber: 3
        )
        let headers13 = GeminiWebDirectProtocol.buildModelHeaders(modelField13)
        XCTAssertEqual(
            headers13["x-goog-ext-525001261-jspb"],
            "[1,null,null,null,\"e6fa609c3fa255c0\",null,null,0,[4,5,6,8],null,null,null,2,null,null,3]"
        )
    }

    // MARK: - Protocol Parsing, Streaming, Thinking & Citations

    func testBootstrapExtractionAndBatchexecuteStreaming() throws {
        let html = """
        <script>WIZ_global_data = {"SNlM0e":"at_tok_123","cfb2h":"boq_assistant-2026","FdrFJe":"99887766","qKIAYe":"feeds/push_ok","Ylro7b":"pctx_xyz","opf0pb":"alice@example.com"};</script>
        <div>Google AI Pro</div>
        """
        let boot = GeminiWebDirectProtocol.extractBootstrap(html: html)
        XCTAssertTrue(boot.signedIn)
        XCTAssertEqual(boot.atToken, "at_tok_123")
        XCTAssertEqual(boot.buildLabel, "boq_assistant-2026")
        XCTAssertEqual(boot.sessionId, "99887766")
        XCTAssertEqual(boot.uploadPushId, "feeds/push_ok")
        XCTAssertEqual(boot.uploadClientPctx, "pctx_xyz")
        XCTAssertEqual(boot.email, "alice@example.com")
        XCTAssertEqual(boot.planDisplayName, "Google AI Pro")

        var cand: [Any] = Array(repeating: NSNull(), count: 39)
        cand[0] = ["c_conv1", "r_turn1", "rc_cand1"]
        cand[1] = ["Hello world"]
        cand[12] = [["Official Docs", "https://example.org/docs"]]
        cand[37] = ["Step 1: verify answer"]

        let innerStr = GeminiWebDirectProtocol.jsonString([cand])!
        let outerRow: [Any] = ["wrb.fr", NSNull(), innerStr]
        let outerStr = GeminiWebDirectProtocol.jsonString([outerRow])!
        let wire = ")]}'\r\n\(outerStr.count)\r\n\(outerStr)\r\n"

        let parser = GeminiWebBatchexecuteParser()
        let split = wire.index(wire.startIndex, offsetBy: 15)
        let events = try parser.push(String(wire[..<split]))
            + parser.push(String(wire[split...]))
            + parser.finish()
        XCTAssertEqual(events.count, 1)

        let acc = GeminiWebStreamAccumulator()
        if case .rpc(_, let payload) = events[0] {
            let snap = acc.push(payload)
            XCTAssertEqual(snap?.conversationId, "c_conv1")
            XCTAssertEqual(snap?.responseId, "r_turn1")
            XCTAssertEqual(snap?.candidateId, "rc_cand1")
            XCTAssertEqual(snap?.text, "Hello world")
            XCTAssertEqual(snap?.thought, "Step 1: verify answer")
            XCTAssertEqual(snap?.tools.first?.name, "Thinking")
            XCTAssertEqual(snap?.citations.first?.url, "https://example.org/docs")
            XCTAssertTrue(snap?.renderedTextWithCitations.contains("https://example.org/docs") == true)
        } else {
            XCTFail("Expected rpc event")
        }
    }

    // MARK: - Two Consecutive Messages Both Match Replies With Cursor Chaining

    func testTwoConsecutiveMessagesInSameSessionBothMatchReplies() throws {
        // Turn 1: fresh conversation -> server returns c_sess1 / r_1 / rc_1
        let turn1Acc = GeminiWebStreamAccumulator()
        let turn1Payload: [Any] = [
            [["c_sess1", "r_1", "rc_1"], ["First reply"]]
        ]
        let snap1 = turn1Acc.push(turn1Payload)
        XCTAssertEqual(snap1?.conversationId, "c_sess1")
        XCTAssertEqual(snap1?.responseId, "r_1")
        XCTAssertEqual(snap1?.candidateId, "rc_1")
        XCTAssertEqual(snap1?.text, "First reply")

        // Turn 2: payload MUST chain cursor from Turn 1 [c_sess1, r_1, rc_1]
        let turn2Req = GeminiWebDirectProtocol.buildStreamGeneratePayload(
            text: "Follow up question",
            conversationId: snap1?.conversationId,
            responseId: snap1?.responseId,
            candidateId: snap1?.candidateId,
            attachments: [GeminiWebUploadedAttachment(uploadedPath: "/contrib_service/ttl_1d/img1", filename: "pic.png")]
        )
        let innerJSON = try XCTUnwrap(turn2Req[1] as? String)
        let innerArr = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(innerJSON.utf8)) as? [Any])
        let cursorTuple = try XCTUnwrap(innerArr[2] as? [Any])
        XCTAssertEqual(cursorTuple[0] as? String, "c_sess1")
        XCTAssertEqual(cursorTuple[1] as? String, "r_1")
        XCTAssertEqual(cursorTuple[2] as? String, "rc_1")

        // Turn 2 stream returns second reply r_2 / rc_2
        let turn2Acc = GeminiWebStreamAccumulator()
        let snap2 = turn2Acc.push([[["c_sess1", "r_2", "rc_2"], ["Second reply"]]])
        XCTAssertEqual(snap2?.conversationId, "c_sess1")
        XCTAssertEqual(snap2?.responseId, "r_2")
        XCTAssertEqual(snap2?.candidateId, "rc_2")
        XCTAssertEqual(snap2?.text, "Second reply")

        // Full history reconcile (hNvQHb returns newest-first) preserves both turns in chronological order
        let cand2: [Any] = ["rc_2", ["Second reply"]]
        let cand1: [Any] = ["rc_1", ["First reply"]]
        let turn2Row: [Any] = [["c_sess1", "r_2"], NSNull(), [["Follow up question"]], [[cand2]], [1700000020, 0]]
        let turn1Row: [Any] = [["c_sess1", "r_1"], NSNull(), [["First prompt"]], [[cand1]], [1700000010, 0]]
        let transcript = GeminiWebDirectProtocol.parseConversation(from: [[turn2Row, turn1Row]], conversationId: "c_sess1")
        XCTAssertEqual(transcript.messages.map { "\($0.role):\($0.text)" }, [
            "user:First prompt",
            "bot:First reply",
            "user:Follow up question",
            "bot:Second reply"
        ])
        XCTAssertEqual(
            transcript.lastTurn,
            GeminiWebTurnCursor(conversationId: "c_sess1", responseId: "r_2", candidateId: "rc_2")
        )
    }

    func testRotateCookiesOutcomeAndMerge() {
        let headers: [AnyHashable: Any] = [
            "Set-Cookie": "__Secure-1PSIDTS=ts_new; Domain=.google.com; Path=/; Secure; HttpOnly, __Secure-3PSIDTS=ts3_new; Domain=.google.com; Path=/; Secure; HttpOnly, NID=other; Domain=.google.com; Path=/"
        ]
        guard case .rotated(let rotated) = GeminiWebDirectAuth.rotateOutcome(statusCode: 200, headerFields: headers) else {
            return XCTFail("Expected rotated cookies")
        }
        XCTAssertEqual(Set(rotated.map(\.name)), ["__Secure-1PSIDTS", "__Secure-3PSIDTS"])
        XCTAssertEqual(rotated.first { $0.name == "__Secure-1PSIDTS" }?.value, "ts_new")

        XCTAssertEqual(GeminiWebDirectAuth.rotateOutcome(statusCode: 200, headerFields: [:]), .unchanged)
        XCTAssertEqual(GeminiWebDirectAuth.rotateOutcome(statusCode: 401, headerFields: headers), .authFailed)
        XCTAssertEqual(GeminiWebDirectAuth.rotateOutcome(statusCode: 403, headerFields: [:]), .authFailed)
        XCTAssertEqual(GeminiWebDirectAuth.rotateOutcome(statusCode: 429, headerFields: [:]), .rateLimited)
        XCTAssertEqual(
            GeminiWebDirectAuth.rotateOutcome(statusCode: 500, headerFields: [:]),
            .transientError("RotateCookies HTTP 500")
        )

        let credentials = GeminiWebDirectCredentials(cookies: [
            GeminiWebDirectCookie(name: "__Secure-1PSID", value: "psid_alpha", domain: ".google.com"),
            GeminiWebDirectCookie(name: "__Secure-1PSIDTS", value: "ts_old", domain: ".google.com"),
            GeminiWebDirectCookie(name: "SAPISID", value: "sap", domain: ".google.com")
        ])
        let updated = GeminiWebDirectAuth.applyingRotatedCookies(rotated, to: credentials)
        let header = updated.cookieHeaderValue(forHost: "accounts.google.com")
        XCTAssertTrue(header.contains("__Secure-1PSIDTS=ts_new"))
        XCTAssertFalse(header.contains("ts_old"))
        XCTAssertTrue(header.contains("__Secure-1PSID=psid_alpha"))
        XCTAssertTrue(header.contains("SAPISID=sap"))

        // A cookie that is not part of rotation is never taken from the response.
        let unrelated = [GeminiWebDirectCookie(name: "SAPISID", value: "replaced", domain: ".google.com")]
        XCTAssertEqual(GeminiWebDirectAuth.applyingRotatedCookies(unrelated, to: credentials), credentials)
    }

    func testRotationSessionKeyFollowsTheSignIn() {
        func credentials(psid: String?) -> GeminiWebDirectCredentials {
            var cookies = [GeminiWebDirectCookie(name: "SAPISID", value: "sap", domain: ".google.com")]
            if let psid {
                cookies.append(GeminiWebDirectCookie(name: "__Secure-1PSID", value: psid, domain: ".google.com"))
            }
            return GeminiWebDirectCredentials(cookies: cookies)
        }
        let alpha = GeminiWebDirectAuth.rotationSessionKey(for: credentials(psid: "psid_alpha"))
        XCTAssertNotNil(alpha)
        XCTAssertEqual(alpha, GeminiWebDirectAuth.rotationSessionKey(for: credentials(psid: "psid_alpha")))
        XCTAssertNotEqual(alpha, GeminiWebDirectAuth.rotationSessionKey(for: credentials(psid: "psid_beta")))
        XCTAssertFalse(alpha?.contains("psid_alpha") ?? true)
        XCTAssertNil(GeminiWebDirectAuth.rotationSessionKey(for: credentials(psid: nil)))
    }

    func testSecondGoogleAccountIsSelectedByPath() {
        let bootstrap = GeminiWebBootstrap(
            signedIn: true,
            atToken: "at",
            buildLabel: "bl",
            sessionId: "sid",
            authUser: nil,
            uploadPushId: nil,
            uploadClientPctx: nil,
            email: nil,
            displayName: nil,
            planDisplayName: nil,
            conversations: [],
            initDataRaw: []
        )
        XCTAssertEqual(GeminiWebDirectProtocol.accountPathPrefix(authUser: "0"), "")
        XCTAssertEqual(GeminiWebDirectProtocol.accountPathPrefix(authUser: "x"), "")
        XCTAssertEqual(GeminiWebDirectProtocol.accountPathPrefix(authUser: "2"), "/u/2")
        XCTAssertEqual(GeminiWebDirectProtocol.appURL(authUser: "1").path, "/u/1/app")

        let stream = GeminiWebDirectProtocol.buildStreamGenerateURL(bootstrap: bootstrap, authUser: "1", requestId: 100_000)
        XCTAssertEqual(stream.path, "/u/1" + GeminiWebDirectProtocol.streamGeneratePath)
        let rpc = GeminiWebDirectProtocol.buildBatchexecuteURL(rpcId: "abc", bootstrap: bootstrap, authUser: "2", requestId: 100_000)
        XCTAssertEqual(rpc.path, "/u/2" + GeminiWebDirectProtocol.batchexecutePath)
        let first = GeminiWebDirectProtocol.buildStreamGenerateURL(bootstrap: bootstrap, authUser: "0", requestId: 100_000)
        XCTAssertEqual(first.path, GeminiWebDirectProtocol.streamGeneratePath)
    }

    func testStockFailureSentencesAreNotTreatedAsAnAnswer() {
        XCTAssertTrue(GeminiWebDirectProtocol.isStockFailureReply(
            "I'm having a hard time fulfilling your request. Can I help you with something else instead?"
        ))
        XCTAssertTrue(GeminiWebDirectProtocol.isStockFailureReply(
            "  I\u{2019}m having a hard time fulfilling your request. Can I help you with something else instead?\n"
        ))
        XCTAssertTrue(GeminiWebDirectProtocol.isStockFailureReply(
            "I encountered an error doing what you asked. Could you try again?"
        ))

        // A real reply that only quotes the sentence is still an answer.
        XCTAssertFalse(GeminiWebDirectProtocol.isStockFailureReply(
            "Gemini said: I encountered an error doing what you asked. Could you try again? That usually passes."
        ))
        XCTAssertFalse(GeminiWebDirectProtocol.isStockFailureReply("大家好！今天想聊点什么？"))
        XCTAssertFalse(GeminiWebDirectProtocol.isStockFailureReply(""))
    }

    func testPlatformIdDecodesGeminiWeb() throws {
        let decoded = try JSONDecoder().decode(PlatformId.self, from: Data("\"gemini-web\"".utf8))
        XCTAssertEqual(decoded, .geminiWeb)
        XCTAssertTrue(decoded.supportsNativeMobileDirect)
    }
}
