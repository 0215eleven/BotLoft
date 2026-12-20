// Derived from OpenMinis/OpenMinis (https://github.com/OpenMinis/OpenMinis),
// licensed under the GNU General Public License, Version 3.0 (GPL-3.0).

import CryptoKit
import XCTest
@testable import BotLoft

final class GeminiOAuthTests: XCTestCase {

    // MARK: - PKCE & Authorize URL

    func testPKCEPairAndGoogleAuthorizeURL() {
        let pkce = GeminiOAuthSession.generatePKCEPair()
        XCTAssertEqual(pkce.verifier.count, 64)
        XCTAssertTrue(pkce.verifier.allSatisfy { $0.isHexDigit })

        let expectedChallenge = GeminiOAuthSession.base64URLEncode(Data(SHA256.hash(data: Data(pkce.verifier.utf8))))
        XCTAssertEqual(pkce.challenge, expectedChallenge)
        XCTAssertFalse(pkce.challenge.contains("+"))
        XCTAssertFalse(pkce.challenge.contains("/"))
        XCTAssertFalse(pkce.challenge.contains("="))

        let state = GeminiOAuthSession.generateState()
        XCTAssertGreaterThanOrEqual(state.count, 43)

        let redirectURI = GeminiOAuthSession.redirectURI()
        XCTAssertEqual(redirectURI, "http://localhost:8085/oauth2callback")

        let url = GeminiOAuthSession.buildAuthorizeURL(
            redirectURI: redirectURI,
            codeChallenge: pkce.challenge,
            state: state
        )
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        XCTAssertEqual(comps?.scheme, "https")
        XCTAssertEqual(comps?.host, "accounts.google.com")
        XCTAssertEqual(comps?.path, "/o/oauth2/v2/auth")

        let query = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["client_id"], GeminiOAuthSession.defaultClientId)
        XCTAssertEqual(query["redirect_uri"], redirectURI)
        XCTAssertEqual(query["scope"], GeminiOAuthSession.scopes)
        XCTAssertEqual(query["state"], state)
        XCTAssertEqual(query["access_type"], "offline")
        XCTAssertEqual(query["prompt"], "consent")
        XCTAssertEqual(query["code_challenge"], pkce.challenge)
        XCTAssertEqual(query["code_challenge_method"], "S256")
    }

    // MARK: - Loopback Callback HTTP Request Parsing

    func testCallbackHTTPRequestParsing() {
        let validReq = "GET /oauth2callback?code=4/0AeaYSH_test123&state=state_xyz HTTP/1.1\r\nHost: localhost:8085\r\n\r\n"
        switch GeminiOAuthSession.parseCallbackHTTPRequest(validReq) {
        case .success(let res):
            XCTAssertEqual(res.code, "4/0AeaYSH_test123")
            XCTAssertEqual(res.state, "state_xyz")
        case .failure(let err):
            XCTFail("Expected success, got \(err)")
        }

        let deniedReq = "GET /oauth2callback?error=access_denied&error_description=User%20cancelled HTTP/1.1\r\nHost: localhost:8085\r\n\r\n"
        if case .failure(.providerError(let msg)) = GeminiOAuthSession.parseCallbackHTTPRequest(deniedReq) {
            XCTAssertTrue(msg.contains("User cancelled"))
        } else {
            XCTFail("Expected provider error")
        }

        let wrongPathReq = "GET /wrong?code=123 HTTP/1.1\r\nHost: localhost:8085\r\n\r\n"
        if case .failure(.invalidCallback) = GeminiOAuthSession.parseCallbackHTTPRequest(wrongPathReq) {
            // expected
        } else {
            XCTFail("Expected invalid callback error for unexpected path")
        }
    }

    // MARK: - Manual Paste Fallback Parsing

    func testManualCallbackPasteParsing() {
        let pastedURL = "http://localhost:8085/oauth2callback?state=st_1&code=4/0AbC_code99&scope=email"
        if case .success(.authCode(let code, let state)) = GeminiOAuthSession.parseManualCallbackInput(pastedURL) {
            XCTAssertEqual(code, "4/0AbC_code99")
            XCTAssertEqual(state, "st_1")
        } else {
            XCTFail("Expected authCode from full localhost callback URL")
        }

        if case .success(.authCode(let code, let state)) = GeminiOAuthSession.parseManualCallbackInput("?code=bare_code&state=st_2") {
            XCTAssertEqual(code, "bare_code")
            XCTAssertEqual(state, "st_2")
        } else {
            XCTFail("Expected authCode from bare query string")
        }

        let token = "ya29.a0AfH6SMC_fake_google_oauth_access_token_123456"
        if case .success(.accessToken(let parsedToken)) = GeminiOAuthSession.parseManualCallbackInput("Bearer \(token)") {
            XCTAssertEqual(parsedToken, token)
        } else {
            XCTFail("Expected accessToken from Bearer ya29 token")
        }

        if case .failure = GeminiOAuthSession.parseManualCallbackInput("random invalid text") {
            // expected
        } else {
            XCTFail("Expected failure for invalid manual paste")
        }
    }

    // MARK: - Token Response Parsing & Refresh Preservation

    func testTokenResponseParsingAndRefreshFallback() throws {
        let initialJSON: [String: Any] = [
            "access_token": "ya29.initial_token_value",
            "refresh_token": "1//0g_refresh_token_value",
            "expires_in": 3600
        ]
        let initialData = try JSONSerialization.data(withJSONObject: initialJSON, options: [])
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        guard case .success(var creds) = GeminiOAuthSession.parseTokenEndpointResponse(
            statusCode: 200,
            body: initialData,
            clientId: GeminiOAuthSession.defaultClientId,
            clientSecret: nil,
            now: t0
        ) else {
            return XCTFail("Expected valid parsed credentials")
        }
        creds.email = "tester@example.com"
        creds.gcpProjectId = "cloud-code-proj-1"

        XCTAssertEqual(creds.accessToken, "ya29.initial_token_value")
        XCTAssertEqual(creds.refreshToken, "1//0g_refresh_token_value")
        XCTAssertEqual(creds.expiresAtMs, (1_800_000_000 + 3600) * 1000)
        XCTAssertTrue(creds.canRefresh)
        XCTAssertFalse(creds.isExpired(at: t0.addingTimeInterval(100)))
        XCTAssertTrue(creds.isExpired(at: t0.addingTimeInterval(3400))) // within 300s skew
        XCTAssertTrue(creds.isUsableOrRefreshable(at: t0.addingTimeInterval(4000)))

        // Refresh response omits refresh_token; existing refreshToken, email, and gcpProjectId must be preserved.
        let refreshJSON: [String: Any] = [
            "access_token": "ya29.refreshed_token_value",
            "expires_in": 3600
        ]
        let refreshData = try JSONSerialization.data(withJSONObject: refreshJSON, options: [])
        let t1 = t0.addingTimeInterval(3500)
        guard case .success(let refreshed) = GeminiOAuthSession.parseTokenEndpointResponse(
            statusCode: 200,
            body: refreshData,
            existing: creds,
            now: t1
        ) else {
            return XCTFail("Expected refreshed credentials")
        }
        XCTAssertEqual(refreshed.accessToken, "ya29.refreshed_token_value")
        XCTAssertEqual(refreshed.refreshToken, "1//0g_refresh_token_value")
        XCTAssertEqual(refreshed.email, "tester@example.com")
        XCTAssertEqual(refreshed.gcpProjectId, "cloud-code-proj-1")

        // Token error handling
        let errData = try JSONSerialization.data(withJSONObject: ["error": "invalid_grant", "error_description": "Token has been revoked"], options: [])
        if case .failure(.tokenExchangeFailed(let msg)) = GeminiOAuthSession.parseTokenEndpointResponse(statusCode: 400, body: errData) {
            XCTAssertTrue(msg.contains("revoked"))
        } else {
            XCTFail("Expected tokenExchangeFailed error")
        }
    }

    // MARK: - Cloud Code Assist Wire Format, SSE Parsing & Project Discovery

    func testCloudCodeSSEParsingThinkingTextAndWireFormat() {
        XCTAssertEqual(GeminiOAuthWireFormat.nonEmptyText(""), " ")
        XCTAssertEqual(GeminiOAuthWireFormat.nonEmptyText(nil), " ")
        XCTAssertEqual(GeminiOAuthWireFormat.textPart("")["text"] as? String, " ")

        let acc = GeminiOAuthStreamAccumulator()
        let thoughtLine = #"data: {"response":{"modelVersion":"gemini-2.5-pro","candidates":[{"content":{"parts":[{"text":"Planning steps","thought":true}]}}]}}"#
        let textLine1 = #"data: {"response":{"candidates":[{"content":{"parts":[{"text":"Hello "}]}}]}}"#
        let textLine2 = #"data: {"response":{"candidates":[{"content":{"parts":[{"text":"world!"}]},"finishReason":"STOP"}]}}"#

        XCTAssertTrue(acc.ingest(GeminiOAuthProtocol.parseSSELine(thoughtLine)))
        let midSnap = acc.makeSnapshot(done: false)
        XCTAssertEqual(midSnap.thought, "Planning steps")
        XCTAssertEqual(midSnap.tools.first?.status, "running")

        XCTAssertTrue(acc.ingest(GeminiOAuthProtocol.parseSSELine(textLine1)))
        XCTAssertTrue(acc.ingest(GeminiOAuthProtocol.parseSSELine(textLine2)))
        XCTAssertFalse(acc.ingest(GeminiOAuthProtocol.parseSSELine("data: [DONE]")))

        let finalSnap = acc.makeSnapshot(done: true)
        XCTAssertEqual(finalSnap.text, "Hello world!")
        XCTAssertEqual(finalSnap.thought, "Planning steps")
        XCTAssertEqual(finalSnap.tools.first?.status, "completed")
        XCTAssertEqual(finalSnap.finishReason, "STOP")
        XCTAssertEqual(finalSnap.modelVersion, "gemini-2.5-pro")
        XCTAssertTrue(finalSnap.done)
    }

    func testProjectDiscoveryModelsAndFriendlyQuotaErrors() {
        XCTAssertEqual(
            GeminiOAuthProtocol.extractProjectId(from: ["cloudaicompanionProject": "proj-direct-1"]),
            "proj-direct-1"
        )
        XCTAssertEqual(
            GeminiOAuthProtocol.extractProjectId(from: ["done": true, "response": ["cloudaicompanionProject": ["id": "proj-op-2"]]]),
            "proj-op-2"
        )
        XCTAssertEqual(
            GeminiOAuthProtocol.extractProjectId(from: ["projects": [["projectId": "proj-crm-3"]]]),
            "proj-crm-3"
        )

        let body = GeminiOAuthProtocol.buildCloudCodeStreamBody(
            modelId: "gemini-2.5-pro",
            projectId: "proj-direct-1",
            sessionId: "sess_1",
            history: [
                GeminiOAuthHistoryTurn(role: "user", text: "Hi"),
                GeminiOAuthHistoryTurn(role: "model", text: "Hello!")
            ],
            prompt: "Follow up"
        )
        XCTAssertEqual(body["model"] as? String, "gemini-2.5-pro")
        XCTAssertEqual(body["project"] as? String, "proj-direct-1")
        let inner = body["request"] as? [String: Any]
        let contents = inner?["contents"] as? [[String: Any]]
        XCTAssertEqual(contents?.count, 3)

        let quotaMsg = GeminiOAuthProtocol.humanFriendlyError(
            statusCode: 429,
            body: #"{"error":{"status":"RESOURCE_EXHAUSTED","details":[{"retryDelay":"45s"}]}}"#
        )
        XCTAssertTrue(quotaMsg.contains("429"))
        XCTAssertTrue(quotaMsg.contains("45s"))

        let models = GeminiOAuthProtocol.parseModelsList(from: [
            "models": [
                ["name": "models/gemini-2.5-pro", "displayName": "Gemini 2.5 Pro", "supportedGenerationMethods": ["generateContent"]] as [String: Any],
                ["name": "models/embedding-001", "displayName": "Embed", "supportedGenerationMethods": ["embedContent"]] as [String: Any]
            ] as [Any]
        ])
        XCTAssertEqual(models.map(\.id), ["gemini-2.5-pro"])
    }
}
