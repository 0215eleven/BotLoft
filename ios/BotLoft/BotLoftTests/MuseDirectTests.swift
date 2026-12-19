import CryptoKit
import Foundation
import XCTest
@testable import BotLoft

final class MuseDirectTests: XCTestCase {

    func testControlPlaneAuthRejectionKeeps401And403Distinct() throws {
        let expired = try XCTUnwrap(MuseDirectError.controlPlaneAuthRejection(status: 401))
        let denied = try XCTUnwrap(MuseDirectError.controlPlaneAuthRejection(status: 403))
        XCTAssertTrue(expired.isAuthFailure)
        XCTAssertTrue(denied.isAuthFailure)
        guard case .httpError(401, _) = expired, case .httpError(403, _) = denied else {
            return XCTFail("Rejections should preserve their HTTP status.")
        }
        XCTAssertNotEqual(expired.errorDescription, denied.errorDescription)
        XCTAssertNil(MuseDirectError.controlPlaneAuthRejection(status: 200))
        XCTAssertNil(MuseDirectError.controlPlaneAuthRejection(status: 429))
        XCTAssertNil(MuseDirectError.controlPlaneAuthRejection(status: 503))
    }

    // MARK: - Cookie Domain Filtering & Session Detection

    func testCookieDomainAllowlist() {
        XCTAssertTrue(MuseDirectAuth.isAllowedDomain("muse.ai"))
        XCTAssertTrue(MuseDirectAuth.isAllowedDomain(".muse.ai"))
        XCTAssertTrue(MuseDirectAuth.isAllowedDomain("api.muse.ai"))
        XCTAssertTrue(MuseDirectAuth.isAllowedDomain("agent.meta.ai"))
        XCTAssertTrue(MuseDirectAuth.isAllowedDomain(".metaaivm.com"))

        XCTAssertFalse(MuseDirectAuth.isAllowedDomain("google.com"))
        XCTAssertFalse(MuseDirectAuth.isAllowedDomain("evilmuse.ai"))
        XCTAssertFalse(MuseDirectAuth.isAllowedDomain("notmeta.ai"))
        XCTAssertFalse(MuseDirectAuth.isAllowedDomain(""))
    }

    func testHatchSessionCookieDetectionAndHeader() {
        let validCookies: [MuseDirectCookie] = [
            MuseDirectCookie(name: "hatch_sess", value: "sess_abc", domain: ".muse.ai"),
            MuseDirectCookie(name: "cf_clearance", value: "clr_1", domain: "muse.ai"),
            MuseDirectCookie(name: "other", value: "v", domain: "agent.meta.ai")
        ]
        XCTAssertTrue(MuseDirectAuth.hasNonEmptyHatchSession(validCookies))

        let creds = MuseDirectCredentials(cookies: validCookies, viewerId: "v_1", displayName: "Muse")
        XCTAssertTrue(creds.hasHatchSession)
        let header = creds.cookieHeaderValue(forHost: "muse.ai")
        XCTAssertTrue(header.contains("hatch_sess=sess_abc"))
        XCTAssertTrue(header.contains("cf_clearance=clr_1"))
        XCTAssertFalse(header.contains("other=v"))

        let emptySession: [MuseDirectCookie] = [
            MuseDirectCookie(name: "hatch_sess", value: "   ", domain: ".muse.ai")
        ]
        XCTAssertFalse(MuseDirectAuth.hasNonEmptyHatchSession(emptySession))
    }

    // MARK: - Protobuf & CVM Challenge Detection

    func testProtobufRoundTripAndOwnerRvChallenge() throws {
        var writer = MusePbWriter()
        writer.uint(1, 42)
        writer.string(2, "hello muse")
        writer.bool(3, true)
        let encoded = writer.finish()

        let decoded = try musePbDecode(encoded)
        XCTAssertEqual(musePbGet(decoded, 1)?.intValue, 42)
        XCTAssertEqual(String(data: musePbGet(decoded, 2)?.bytesValue ?? Data(), encoding: .utf8), "hello muse")
        XCTAssertEqual(musePbGet(decoded, 3)?.intValue, 1)

        // Positive RV challenge (field 1 bytes, field 2 == 1, field 3 == 32B nonce)
        var rv = MusePbWriter()
        rv.data(1, Data([0xAA, 0xBB]))
        rv.uint(2, 1)
        rv.data(3, Data(repeating: 0x07, count: 32))
        XCTAssertTrue(museIsOwnerRvChallenge(rv.finish()))

        // Negative RV challenge (wrong nonce length)
        var nonRv = MusePbWriter()
        nonRv.data(1, Data([0xAA]))
        nonRv.uint(2, 1)
        nonRv.data(3, Data(repeating: 0x07, count: 16))
        XCTAssertFalse(museIsOwnerRvChallenge(nonRv.finish()))
    }

    // MARK: - Noise_XX Handshake & Multi-Chunk Transport Round-Trip

    func testNoiseXXHandshakeAndMultiChunkTransportRoundTrip() throws {
        // Minimal responder mirroring Noise_XX_25519_AESGCM_SHA256 to verify initiator math end-to-end.
        let responderSS = MuseNoiseSymmetricState()
        let responderStatic = Curve25519.KeyAgreement.PrivateKey()
        let responderEph = Curve25519.KeyAgreement.PrivateKey()

        let initiator = MuseNoiseXXInitiator()
        let msg1 = try initiator.writeMessage1(payload: MuseNoiseXXInitiator.defaultMessage1Payload())
        XCTAssertGreaterThanOrEqual(msg1.count, 32)

        // Responder reads msg1: -> e
        let iePub = msg1.prefix(32)
        responderSS.mixHash(iePub)
        let msg1Payload = try responderSS.decryptAndHash(msg1.dropFirst(32))
        XCTAssertEqual(try musePbDecode(msg1Payload).first?.bytesValue?.count, 32)

        // Responder writes msg2: <- e, ee, s, es
        let rePub = responderEph.publicKey.rawRepresentation
        responderSS.mixHash(rePub)
        let ieKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: iePub)
        let ee = try responderEph.sharedSecretFromKeyAgreement(with: ieKey).withUnsafeBytes { Data($0) }
        responderSS.mixKey(ee)
        let encRs = try responderSS.encryptAndHash(responderStatic.publicKey.rawRepresentation)
        let es = try responderStatic.sharedSecretFromKeyAgreement(with: ieKey).withUnsafeBytes { Data($0) }
        responderSS.mixKey(es)
        let encPayload2 = try responderSS.encryptAndHash(Data("ok".utf8))

        var msg2 = Data()
        msg2.append(rePub)
        msg2.append(encRs)
        msg2.append(encPayload2)

        // Initiator reads msg2 & writes msg3
        let p2 = try initiator.readMessage2(msg2)
        XCTAssertEqual(String(data: p2, encoding: .utf8), "ok")
        XCTAssertEqual(initiator.remoteStatic, responderStatic.publicKey.rawRepresentation)

        let msg3 = try initiator.writeMessage3(payload: Data())

        // Responder reads msg3: -> s, se
        let isPub = try responderSS.decryptAndHash(msg3.prefix(48))
        let isKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: isPub)
        let se = try responderEph.sharedSecretFromKeyAgreement(with: isKey).withUnsafeBytes { Data($0) }
        responderSS.mixKey(se)
        let p3 = try responderSS.decryptAndHash(msg3.dropFirst(48))
        XCTAssertTrue(p3.isEmpty)

        // Both sides split into matching cipher pairs
        let (initSend, initRecv) = try initiator.split()
        let (respRecv, respSend) = responderSS.split()
        XCTAssertEqual(initiator.handshakeHash, responderSS.handshakeHash)

        // Verify multi-chunk (>65489 bytes) HTTP-over-Noise request encryption
        let clientTransport = MuseNoiseTransport(send: initSend, recv: initRecv)
        let bigBody = Data(repeating: 0x41, count: 70_000)
        let (streamId, frames) = try clientTransport.encryptRequest(
            MuseNoiseHttpRequest(verb: "POST", path: "/fs/write", headers: [("content-type", "application/json")], body: bigBody)
        )
        XCTAssertEqual(streamId, 1)
        XCTAssertEqual(frames.count, 2)

        // Responder decrypts both chunks and verifies chunk headers
        for (idx, frame) in frames.enumerated() {
            let plain = try respRecv.decryptWithAd(Data(), ciphertext: frame)
            let nf = try musePbDecode(plain)
            XCTAssertEqual(musePbGet(nf, 2)?.intValue, UInt64(idx))
            XCTAssertEqual(musePbGet(nf, 3)?.intValue, 2)
        }

        // Responder sends a ServiceResponse back to initiator and initiator decrypts it
        var httpResp = MusePbWriter()
        httpResp.uint(1, 200)
        var hdr = MusePbWriter()
        hdr.string(1, "content-type")
        hdr.string(2, "application/json")
        httpResp.data(2, hdr.finish())
        httpResp.data(3, Data("{\"ok\":true}".utf8))
        httpResp.bool(4, true)

        var sf = MusePbWriter()
        sf.int64(1, 1)
        sf.data(3, httpResp.finish())

        var sr = MusePbWriter()
        sr.data(1, sf.finish())

        var nf = MusePbWriter()
        nf.int64(1, 999)
        nf.uint(2, 0)
        nf.uint(3, 1)
        nf.data(4, sr.finish())

        let wireResp = try respSend.encryptWithAd(Data(), plaintext: nf.finish())
        let inbound = try clientTransport.decrypt(wireResp)
        guard case .response(let sid, let status, let headers, let body, let endBody) = inbound else {
            return XCTFail("Expected .response frame")
        }
        XCTAssertEqual(sid, 1)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(headers.first?.0, "content-type")
        XCTAssertEqual(String(data: body, encoding: .utf8), "{\"ok\":true}")
        XCTAssertTrue(endBody)
    }

    // MARK: - Sessions & History Transcript Parsing

    func testSessionListAndStartParsing() {
        let rawList: [String: Any] = [
            "ok": true,
            "result": [
                "sessions": [
                    ["id": "sess_old", "title": "Old Chat", "updated_at_ms": 1_700_000_000_000.0] as [String: Any],
                    ["id": "sess_pin", "title": "Pinned Chat", "pinned": true, "updated_at_ms": 1_699_000_000_000.0] as [String: Any],
                    ["id": "sess_new", "title": "Recent Chat", "updated_at_ms": 1_700_100_000_000.0] as [String: Any]
                ] as [Any]
            ] as [String: Any]
        ]
        let sessions = MuseDirectProtocol.parseSessions(from: rawList)
        XCTAssertEqual(sessions.map(\.id), ["sess_pin", "sess_new", "sess_old"])

        let started: [String: Any] = ["ok": true, "result": ["session": ["session_id": "sess_created_1"]]]
        XCTAssertEqual(MuseDirectProtocol.extractStartedSessionId(from: started), "sess_created_1")
    }

    func testHistoryTranscriptParsingAndWidgetStripping() {
        let rawHistory: [String: Any] = [
            "ok": true,
            "result": [
                "chat_events": [
                    [
                        "event_name": "message.user",
                        "seq": 1,
                        "ts_ms": 1_700_000_001_000.0,
                        "payload": [
                            "message_id": "u1",
                            "items": [["type": "text", "text": "Draw a cat"]] as [Any]
                        ] as [String: Any]
                    ] as [String: Any],
                    [
                        "event_name": "delta.message_done",
                        "seq": 2,
                        "ts_ms": 1_700_000_002_000.0,
                        "payload": [
                            "message_id": "a1",
                            "status": "completed",
                            "display_text": "Here is your cat [[hatch_widget:img_1]]",
                            "images": [["path": "/home/muse/workspace/out/cat.png", "mime_type": "image/png"]] as [Any]
                        ] as [String: Any]
                    ] as [String: Any]
                ] as [Any]
            ] as [String: Any]
        ]

        let msgs = MuseDirectProtocol.parseHistoryTranscript(from: rawHistory, botId: "bot_1", accountId: "acc_1")
        XCTAssertEqual(msgs.count, 2)
        XCTAssertEqual(msgs[0].role, "user")
        XCTAssertEqual(msgs[0].text, "Draw a cat")
        XCTAssertEqual(msgs[1].role, "bot")
        XCTAssertEqual(msgs[1].text, "Here is your cat")
        XCTAssertEqual(msgs[1].media?.first?.path, "workspace/out/cat.png")
    }

    // MARK: - Streaming & Consecutive Two-Message Reply Matching

    func testConsecutiveTwoMessagesBothMatchRepliesInSameSession() {
        let sessionId = "sess_consec_1"
        let nodeId = "ios-test-node"

        // Turn 1
        var acc1 = MuseDirectStreamAccumulator(sessionId: sessionId, nodeId: nodeId)
        _ = acc1.applyAck(["session_id": sessionId, "message_id": "user_msg_1"])

        _ = acc1.applyLineObject([
            "type": "event", "event": "delta.message_start", "seq": 10,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_1", "user_message_id": "user_msg_1"]
        ])
        _ = acc1.applyLineObject([
            "type": "event", "event": "tool.start", "seq": 11,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_1", "tool_name": "web_search", "tool_call_id": "tc_1"]
        ])
        _ = acc1.applyLineObject([
            "type": "event", "event": "delta.text_append", "seq": 12,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_1", "user_message_id": "user_msg_1", "text": "First "]
        ])
        _ = acc1.applyLineObject([
            "type": "event", "event": "delta.text_append", "seq": 13,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_1", "user_message_id": "user_msg_1", "text": "reply."]
        ])
        let done1 = acc1.applyLineObject([
            "type": "event", "event": "delta.message_done", "seq": 14,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_1", "user_message_id": "user_msg_1", "status": "completed", "display_text": "First reply."]
        ])
        let idle1 = acc1.applyLineObject([
            "type": "event", "event": "agent.status", "seq": 15,
            "payload": ["session_id": sessionId, "activity_code": "idle"]
        ])

        XCTAssertEqual(done1?.text, "First reply.")
        XCTAssertEqual(done1?.tools.first?.name, "web_search")
        XCTAssertEqual(done1?.tools.first?.status, "completed")
        XCTAssertEqual(idle1?.isAllDoneAndIdle, true)

        // Turn 2 in same session: stale replay of turn 1 MUST be ignored, turn 2 reply MUST match
        var acc2 = MuseDirectStreamAccumulator(
            sessionId: sessionId,
            nodeId: nodeId,
            ignoredAssistantIds: Set(["asst_msg_1"])
        )
        _ = acc2.applyAck(["session_id": sessionId, "message_id": "user_msg_2"])

        // Stale event from turn 1
        let stale = acc2.applyLineObject([
            "type": "event", "event": "delta.message_done", "seq": 14,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_1", "user_message_id": "user_msg_1", "display_text": "First reply."]
        ])
        XCTAssertNil(stale)

        // Fresh events for turn 2
        _ = acc2.applyLineObject([
            "type": "event", "event": "delta.message_start", "seq": 20,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_2", "user_message_id": "user_msg_2"]
        ])
        _ = acc2.applyLineObject([
            "type": "event", "event": "delta.text_append", "seq": 21,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_2", "user_message_id": "user_msg_2", "text": "Second reply!"]
        ])
        let done2 = acc2.applyLineObject([
            "type": "event", "event": "delta.message_done", "seq": 22,
            "payload": ["session_id": sessionId, "message_id": "asst_msg_2", "user_message_id": "user_msg_2", "status": "completed", "display_text": "Second reply!"]
        ])

        XCTAssertEqual(done2?.messageId, "asst_msg_2")
        XCTAssertEqual(done2?.text, "Second reply!")
        XCTAssertEqual(done2?.done, true)
        XCTAssertEqual(done2?.isAllDoneAndIdle, true)
    }
}
