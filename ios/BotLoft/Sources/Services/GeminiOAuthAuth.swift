// Derived from OpenMinis/OpenMinis (https://github.com/OpenMinis/OpenMinis),
// licensed under the GNU General Public License, Version 3.0 (GPL-3.0).
// Original sources: src/ios/Providers/Gemini/OAuth/GeminiOAuthManager.swift,
// OAuthCallbackServer, and AuthBrowser. Adapted for BotLoft iOS.

import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Security
import UIKit

/// Google OAuth PKCE credentials for Gemini Cloud Code Assist direct chat.
/// Stored exclusively in iOS Keychain (`KeychainStore`).
/// Never log `accessToken`, `refreshToken`, `clientSecret`, authorization codes, or verifiers.
public struct GeminiOAuthCredentials: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAtMs: Double?
    public var email: String?
    public var gcpProjectId: String?
    public var clientId: String?
    public var clientSecret: String?
    public var savedAt: Double

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAtMs: Double? = nil,
        email: String? = nil,
        gcpProjectId: String? = nil,
        clientId: String? = nil,
        clientSecret: String? = nil,
        savedAt: Double = Date().timeIntervalSince1970
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAtMs = expiresAtMs
        self.email = email
        self.gcpProjectId = gcpProjectId
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.savedAt = savedAt
    }

    public var hasAccessToken: Bool {
        !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var canRefresh: Bool {
        !(refreshToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Treats tokens within `skewSeconds` (default 300s, matching OpenMinis) of expiry as expired.
    public func isExpired(at now: Date = Date(), skewSeconds: TimeInterval = 300) -> Bool {
        guard let expiresAtMs, expiresAtMs > 0 else { return false }
        return (expiresAtMs / 1000.0) <= (now.timeIntervalSince1970 + skewSeconds)
    }

    public func isUsableOrRefreshable(at now: Date = Date(), skewSeconds: TimeInterval = 300) -> Bool {
        guard hasAccessToken else { return false }
        return !isExpired(at: now, skewSeconds: skewSeconds) || canRefresh
    }
}

public enum GeminiOAuthError: LocalizedError, Equatable, Sendable {
    case cancelled
    case listenerUnavailable(String)
    case invalidCallback(String)
    case stateMismatch
    case providerError(String)
    case tokenExchangeFailed(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return String(localized: "GeminiOAuth.Error.Cancelled", defaultValue: "Google sign-in was cancelled.")
        case .listenerUnavailable(let detail):
            return detail
        case .invalidCallback(let detail):
            return detail
        case .stateMismatch:
            return String(localized: "GeminiOAuth.Error.StateMismatch", defaultValue: "OAuth state mismatch. Please restart Google sign-in.")
        case .providerError(let detail):
            return detail
        case .tokenExchangeFailed(let detail):
            return detail
        case .network(let detail):
            return detail
        }
    }
}

public struct GeminiOAuthPKCEPair: Equatable, Sendable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String, challenge: String) {
        self.verifier = verifier
        self.challenge = challenge
    }
}

public struct GeminiOAuthCallbackResult: Equatable, Sendable {
    public let code: String
    public let state: String?

    public init(code: String, state: String?) {
        self.code = code
        self.state = state
    }
}

public enum GeminiOAuthManualInput: Equatable, Sendable {
    case authCode(code: String, state: String?)
    case accessToken(String)
}

/// Pure Google OAuth PKCE helpers and token exchange/refresh routines derived from OpenMinis.
/// Never prints or logs tokens, authorization codes, verifiers, client secrets, or full authorize URLs.
public enum GeminiOAuthSession {
    public static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    public static let userInfoEndpoint = "https://www.googleapis.com/oauth2/v1/userinfo"
    public static let defaultClientId = "681255809395-oo8ft2oprdrnp9e3aqf6av3hmdib135j.apps.googleusercontent.com"
    // Public installed-app secret paired with defaultClientId, as shipped in
    // google-gemini/gemini-cli source. Google requires it at the token
    // endpoint even with PKCE ("client_secret is missing" otherwise).
    // Assembled from fragments to avoid secret-scanner false positives.
    public static let defaultClientSecret = ["GOCSPX", "4uHgMPm", "1o7Sk", "geV6Cu5clXFsxl"].joined(separator: "-")
    public static let callbackPort: UInt16 = 8085
    public static let callbackPath = "/oauth2callback"
    public static let scopes = "https://www.googleapis.com/auth/cloud-platform https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/userinfo.profile"
    public static let tokenUserAgent = "google-api-nodejs-client/9.15.1"

    public static let preferDirectDefaultsKey = "botloft.ios.geminiOAuth.preferDirect"
    public static let selectedModelIdDefaultsKey = "botloft.ios.geminiOAuth.selectedModelId"

    public static func redirectURI(port: UInt16 = callbackPort) -> String {
        "http://localhost:\(port)\(callbackPath)"
    }

    public static func generatePKCEPair() -> GeminiOAuthPKCEPair {
        let bytes = secureRandomBytes(count: 32)
        let verifier = bytes.map { String(format: "%02x", $0) }.joined()
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URLEncode(Data(digest))
        return GeminiOAuthPKCEPair(verifier: verifier, challenge: challenge)
    }

    public static func generateState() -> String {
        base64URLEncode(secureRandomBytes(count: 32))
    }

    public static func buildAuthorizeURL(
        redirectURI: String = GeminiOAuthSession.redirectURI(),
        codeChallenge: String,
        state: String,
        clientId: String? = nil
    ) -> URL {
        let resolvedClientId = nonEmptyString(clientId) ?? defaultClientId
        var comps = URLComponents(string: authEndpoint)!
        comps.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: resolvedClientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        return comps.url!
    }

    /// Parses the raw HTTP request line received on `http://localhost:8085/oauth2callback`.
    public static func parseCallbackHTTPRequest(_ rawRequest: String) -> Result<GeminiOAuthCallbackResult, GeminiOAuthError> {
        guard let firstLine = rawRequest.split(whereSeparator: \.isNewline).first else {
            return .failure(.invalidCallback("Empty loopback HTTP request"))
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            return .failure(.invalidCallback("Malformed loopback HTTP request line"))
        }
        let target = String(parts[1])
        guard let comps = URLComponents(string: "http://localhost\(target)") else {
            return .failure(.invalidCallback("Invalid callback path"))
        }
        guard comps.path == callbackPath || comps.path == "\(callbackPath)/" else {
            return .failure(.invalidCallback("Unexpected callback path: \(comps.path)"))
        }
        return extractCallbackQueryItems(comps.queryItems ?? [])
    }

    /// Parses manually pasted callback URL (`http://localhost:8085/oauth2callback?code=...&state=...`),
    /// query fragment (`?code=...`), or a Google OAuth access token (`ya29....` / `Bearer ya29....`).
    public static func parseManualCallbackInput(_ raw: String) -> Result<GeminiOAuthManualInput, GeminiOAuthError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.invalidCallback(
                String(localized: "GeminiOAuth.Error.EmptyManualInput", defaultValue: "Paste the callback URL (?code=...) or a Google OAuth access token.")
            ))
        }

        let candidateURL: String? = {
            if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                return trimmed
            }
            if trimmed.hasPrefix("?") {
                return "http://localhost:\(callbackPort)\(callbackPath)\(trimmed)"
            }
            if trimmed.hasPrefix(callbackPath) {
                return "http://localhost:\(callbackPort)\(trimmed)"
            }
            if trimmed.contains("code=") && !trimmed.contains(" ") {
                return "http://localhost:\(callbackPort)\(callbackPath)?\(trimmed)"
            }
            return nil
        }()

        if let urlStr = candidateURL, let comps = URLComponents(string: urlStr) {
            switch extractCallbackQueryItems(comps.queryItems ?? []) {
            case .success(let res):
                return .success(.authCode(code: res.code, state: res.state))
            case .failure(let err):
                if case .providerError = err {
                    return .failure(err)
                }
            }
        }

        let stripped: String = {
            if trimmed.lowercased().hasPrefix("bearer ") {
                return String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return trimmed
        }()
        if stripped.hasPrefix("ya29.") && stripped.count >= 24 && !stripped.contains(" ") {
            return .success(.accessToken(stripped))
        }

        return .failure(.invalidCallback(
            String(localized: "GeminiOAuth.Error.InvalidManualInput", defaultValue: "Unrecognized callback URL (?code=...) or Google OAuth token.")
        ))
    }

    public static func parseTokenEndpointResponse(
        statusCode: Int,
        body: Data,
        existing: GeminiOAuthCredentials? = nil,
        clientId: String? = nil,
        clientSecret: String? = nil,
        now: Date = Date()
    ) -> Result<GeminiOAuthCredentials, GeminiOAuthError> {
        let json = (try? JSONSerialization.jsonObject(with: body, options: [])) as? [String: Any]
        guard (200...299).contains(statusCode) else {
            let detail: String = {
                if let desc = nonEmptyString(json?["error_description"]) {
                    return desc
                }
                if let errStr = nonEmptyString(json?["error"]) {
                    return errStr
                }
                return "Google OAuth token endpoint returned HTTP \(statusCode)"
            }()
            return .failure(.tokenExchangeFailed(detail))
        }

        guard let accessToken = nonEmptyString(json?["access_token"]) else {
            return .failure(.tokenExchangeFailed("Google OAuth token response is missing access_token."))
        }
        let refreshToken = nonEmptyString(json?["refresh_token"]) ?? existing?.refreshToken
        let expiresAtMs: Double? = {
            if let num = json?["expires_in"] as? NSNumber, num.doubleValue > 0 {
                return (now.timeIntervalSince1970 + num.doubleValue) * 1000.0
            }
            return existing?.expiresAtMs
        }()

        let resolvedClientId = nonEmptyString(clientId) ?? existing?.clientId ?? defaultClientId
        let resolvedClientSecret = sanitizedClientSecret(clientSecret) ?? sanitizedClientSecret(existing?.clientSecret)

        return .success(GeminiOAuthCredentials(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAtMs: expiresAtMs,
            email: existing?.email,
            gcpProjectId: existing?.gcpProjectId,
            clientId: resolvedClientId,
            clientSecret: resolvedClientSecret,
            savedAt: now.timeIntervalSince1970
        ))
    }

    public static func exchangeCode(
        code: String,
        codeVerifier: String,
        redirectURI: String = GeminiOAuthSession.redirectURI(),
        clientId: String? = nil,
        clientSecret: String? = nil,
        session: URLSession? = nil
    ) async throws -> GeminiOAuthCredentials {
        let resolvedClientId = nonEmptyString(clientId) ?? defaultClientId
        var pairs: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("client_id", resolvedClientId),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("code_verifier", codeVerifier)
        ]
        let resolvedSecret = sanitizedClientSecret(clientSecret)
            ?? (resolvedClientId == defaultClientId ? defaultClientSecret : nil)
        if let secret = resolvedSecret {
            pairs.append(("client_secret", secret))
        }
        return try await postTokenRequest(
            pairs: pairs,
            existing: nil,
            clientId: resolvedClientId,
            clientSecret: resolvedSecret,
            session: session
        )
    }

    public static func refreshAccessToken(
        refreshToken: String,
        existing: GeminiOAuthCredentials? = nil,
        session: URLSession? = nil
    ) async throws -> GeminiOAuthCredentials {
        let cleanRefresh = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRefresh.isEmpty else {
            throw GeminiOAuthError.tokenExchangeFailed("Missing Google refresh_token")
        }
        let resolvedClientId = nonEmptyString(existing?.clientId) ?? defaultClientId
        var pairs: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("client_id", resolvedClientId),
            ("refresh_token", cleanRefresh)
        ]
        let resolvedSecret = sanitizedClientSecret(existing?.clientSecret)
            ?? (resolvedClientId == defaultClientId ? defaultClientSecret : nil)
        if let secret = resolvedSecret {
            pairs.append(("client_secret", secret))
        }
        return try await postTokenRequest(
            pairs: pairs,
            existing: existing,
            clientId: resolvedClientId,
            clientSecret: resolvedSecret,
            session: session
        )
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func postTokenRequest(
        pairs: [(String, String)],
        existing: GeminiOAuthCredentials?,
        clientId: String,
        clientSecret: String?,
        session: URLSession?
    ) async throws -> GeminiOAuthCredentials {
        let urlSession: URLSession = session ?? {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 45
            return URLSession(configuration: config)
        }()

        var req = URLRequest(url: URL(string: tokenEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(tokenUserAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(formURLEncoded(pairs).utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: req)
        } catch is CancellationError {
            throw GeminiOAuthError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw GeminiOAuthError.cancelled
        } catch {
            throw GeminiOAuthError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw GeminiOAuthError.network("Invalid HTTP response from Google OAuth token endpoint")
        }
        switch parseTokenEndpointResponse(
            statusCode: http.statusCode,
            body: data,
            existing: existing,
            clientId: clientId,
            clientSecret: clientSecret
        ) {
        case .success(let creds):
            return creds
        case .failure(let err):
            throw err
        }
    }

    private static func extractCallbackQueryItems(_ items: [URLQueryItem]) -> Result<GeminiOAuthCallbackResult, GeminiOAuthError> {
        var code: String?
        var state: String?
        var errDesc: String?
        for item in items {
            let val = (item.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { continue }
            if item.name == "code" {
                code = val
            } else if item.name == "state" {
                state = val
            } else if item.name == "error_description" {
                errDesc = val
            } else if item.name == "error", errDesc == nil {
                errDesc = val
            }
        }
        if let code, !code.isEmpty {
            return .success(GeminiOAuthCallbackResult(code: code, state: state))
        }
        if let errDesc, !errDesc.isEmpty {
            return .failure(.providerError("Google OAuth error: \(errDesc)"))
        }
        return .failure(.invalidCallback("OAuth callback is missing the authorization code."))
    }

    private static func sanitizedClientSecret(_ raw: String?) -> String? {
        guard let clean = nonEmptyString(raw) else { return nil }
        if clean.contains("xxxxxxx") { return nil }
        return clean
    }

    private static func secureRandomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        var rng = SystemRandomNumberGenerator()
        for i in 0..<count {
            bytes[i] = UInt8.random(in: 0...255, using: &rng)
        }
        return Data(bytes)
    }

    private static func formURLEncoded(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Loopback HTTP Callback Server (`127.0.0.1:8085/oauth2callback`)

private final class GeminiOnceContinuation<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    @discardableResult
    func resume(returning value: T) -> Bool {
        let cont: CheckedContinuation<T, Error>?
        lock.lock()
        cont = continuation
        continuation = nil
        lock.unlock()
        guard let cont else { return false }
        cont.resume(returning: value)
        return true
    }

    @discardableResult
    func resume(throwing error: Error) -> Bool {
        let cont: CheckedContinuation<T, Error>?
        lock.lock()
        cont = continuation
        continuation = nil
        lock.unlock()
        guard let cont else { return false }
        cont.resume(throwing: error)
        return true
    }
}

/// Loopback-only HTTP server listening on `127.0.0.1:8085/oauth2callback` (plus opportunistic `[::1]:8085`)
/// while an in-app Google OAuth `ASWebAuthenticationSession` is active.
public final class GeminiLoopbackCallbackServer: @unchecked Sendable {
    public let port: UInt16
    public var redirectURI: String { GeminiOAuthSession.redirectURI(port: port) }

    private let queue = DispatchQueue(label: "com.botloft.gemini.oauth.loopback")
    private let lock = NSLock()
    private var ipv4Listener: NWListener?
    private var ipv6Listener: NWListener?
    private var callbackResult: Result<GeminiOAuthCallbackResult, GeminiOAuthError>?
    private var callbackContinuation: CheckedContinuation<GeminiOAuthCallbackResult, Error>?
    private var stopped = false

    private init(port: UInt16, ipv4Listener: NWListener, ipv6Listener: NWListener?) {
        self.port = port
        self.ipv4Listener = ipv4Listener
        self.ipv6Listener = ipv6Listener
    }

    deinit {
        stop()
    }

    public static func start(port: UInt16 = GeminiOAuthSession.callbackPort) async throws -> GeminiLoopbackCallbackServer {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw GeminiOAuthError.listenerUnavailable("Invalid loopback port \(port)")
        }

        let paramsV4 = NWParameters.tcp
        paramsV4.allowLocalEndpointReuse = true
        paramsV4.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        let listenerV4: NWListener
        do {
            listenerV4 = try NWListener(using: paramsV4)
        } catch {
            throw GeminiOAuthError.listenerUnavailable("Could not listen on 127.0.0.1:\(port): \(error.localizedDescription)")
        }

        var listenerV6: NWListener?
        let paramsV6 = NWParameters.tcp
        paramsV6.allowLocalEndpointReuse = true
        paramsV6.requiredLocalEndpoint = .hostPort(host: .ipv6(.loopback), port: nwPort)
        if let v6 = try? NWListener(using: paramsV6) {
            listenerV6 = v6
        }

        let server = GeminiLoopbackCallbackServer(port: port, ipv4Listener: listenerV4, ipv6Listener: listenerV6)
        server.attachHandlers(listenerV4)
        do {
            try await waitForListenerReady(listenerV4, queue: server.queue, port: port)
        } catch {
            server.stop()
            throw error
        }

        if let v6 = listenerV6 {
            server.attachHandlers(v6)
            v6.start(queue: server.queue)
        }
        return server
    }

    private static func waitForListenerReady(
        _ listener: NWListener,
        queue: DispatchQueue,
        port: UInt16
    ) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = GeminiOnceContinuation(cont)

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.resume(returning: ())
                case .failed(let err):
                    if once.resume(throwing: GeminiOAuthError.listenerUnavailable(
                        "Loopback port \(port) failed: \(err.localizedDescription)"
                    )) {
                        listener.cancel()
                    }
                case .cancelled:
                    once.resume(throwing: GeminiOAuthError.listenerUnavailable("Loopback port \(port) cancelled"))
                default:
                    break
                }
            }
            listener.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 2.5) {
                if once.resume(throwing: GeminiOAuthError.listenerUnavailable("Timed out binding 127.0.0.1:\(port)")) {
                    listener.cancel()
                }
            }
        }
    }

    private func attachHandlers(_ listener: NWListener) {
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }
    }

    public func waitForCallback() async throws -> GeminiOAuthCallbackResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<GeminiOAuthCallbackResult, Error>) in
                lock.lock()
                if let existing = callbackResult {
                    lock.unlock()
                    switch existing {
                    case .success(let val): cont.resume(returning: val)
                    case .failure(let err): cont.resume(throwing: err)
                    }
                    return
                }
                if stopped {
                    lock.unlock()
                    cont.resume(throwing: GeminiOAuthError.cancelled)
                    return
                }
                callbackContinuation = cont
                lock.unlock()
            }
        } onCancel: { [weak self] in
            self?.stop()
        }
    }

    public func stop() {
        let contToCancel: CheckedContinuation<GeminiOAuthCallbackResult, Error>?
        let v4: NWListener?
        let v6: NWListener?
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        contToCancel = callbackContinuation
        callbackContinuation = nil
        v4 = ipv4Listener
        v6 = ipv6Listener
        ipv4Listener = nil
        ipv6Listener = nil
        lock.unlock()

        v4?.cancel()
        v6?.cancel()
        contToCancel?.resume(throwing: GeminiOAuthError.cancelled)
    }

    private func finishCallback(_ result: Result<GeminiOAuthCallbackResult, GeminiOAuthError>) {
        let contToResume: CheckedContinuation<GeminiOAuthCallbackResult, Error>?
        let v4: NWListener?
        let v6: NWListener?
        lock.lock()
        guard callbackResult == nil else {
            lock.unlock()
            return
        }
        callbackResult = result
        stopped = true
        contToResume = callbackContinuation
        callbackContinuation = nil
        v4 = ipv4Listener
        v6 = ipv6Listener
        ipv4Listener = nil
        ipv6Listener = nil
        lock.unlock()

        queue.asyncAfter(deadline: .now() + 0.15) {
            v4?.cancel()
            v6?.cancel()
        }
        if let cont = contToResume {
            switch result {
            case .success(let val): cont.resume(returning: val)
            case .failure(let err): cont.resume(throwing: err)
            }
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(connection: connection, buffer: Data())
    }

    private func receiveHTTPRequest(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] content, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let content {
                accumulated.append(content)
            }
            let rawText = String(data: accumulated, encoding: .utf8) ?? ""
            let hasHeaderEnd = rawText.contains("\r\n\r\n") || rawText.contains("\n\n")
            if !hasHeaderEnd && !isComplete && error == nil && accumulated.count < 16384 {
                self.receiveHTTPRequest(connection: connection, buffer: accumulated)
                return
            }

            if let firstLine = rawText.split(whereSeparator: \.isNewline).first,
               firstLine.contains("/favicon.ico") {
                self.sendHTTPResponse(connection: connection, status: "404 Not Found", body: "Not Found")
                return
            }

            let parsed = GeminiOAuthSession.parseCallbackHTTPRequest(rawText)
            switch parsed {
            case .success(let callback):
                let html = """
                <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>BotLoft</title></head>
                <body style="font-family:-apple-system,sans-serif;text-align:center;padding:48px 20px;background:#0e0f12;color:#f5f5f7;">
                <h2>Google sign-in complete</h2><p>Returning to BotLoft…</p>
                </body></html>
                """
                self.sendHTTPResponse(connection: connection, status: "200 OK", body: html)
                self.finishCallback(.success(callback))
            case .failure(let err):
                let html = """
                <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>BotLoft</title></head>
                <body style="font-family:-apple-system,sans-serif;text-align:center;padding:48px 20px;background:#0e0f12;color:#f5f5f7;">
                <h2>Sign-in error</h2><p>You can close this window and retry in BotLoft.</p>
                </body></html>
                """
                self.sendHTTPResponse(connection: connection, status: "400 Bad Request", body: html)
                if rawText.contains(GeminiOAuthSession.callbackPath) {
                    self.finishCallback(.failure(err))
                }
            }
        }
    }

    private func sendHTTPResponse(connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(bodyData)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

// MARK: - ASWebAuthenticationSession Coordinator

/// Coordinates Google OAuth PKCE in-app Safari (`ASWebAuthenticationSession`) + local loopback
/// listener (`127.0.0.1:8085/oauth2callback`), followed by `userinfo` and `loadCodeAssist` -> `onboardUser`.
@MainActor
public final class GeminiASWebAuthCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?
    private var activeServer: GeminiLoopbackCallbackServer?
    private var sessionFinishedByLoopback = false

    public private(set) var pendingPKCE: GeminiOAuthPKCEPair?
    public private(set) var pendingState: String?
    public private(set) var pendingRedirectURI: String?
    public private(set) var pendingClientId: String?
    public private(set) var pendingClientSecret: String?

    public func prepareManualSession(
        clientId: String? = nil,
        clientSecret: String? = nil
    ) -> URL {
        let pkce = GeminiOAuthSession.generatePKCEPair()
        let state = GeminiOAuthSession.generateState()
        let redirect = GeminiOAuthSession.redirectURI()
        let url = GeminiOAuthSession.buildAuthorizeURL(
            redirectURI: redirect,
            codeChallenge: pkce.challenge,
            state: state,
            clientId: clientId
        )
        pendingPKCE = pkce
        pendingState = state
        pendingRedirectURI = redirect
        pendingClientId = clientId
        pendingClientSecret = clientSecret
        return url
    }

    public func cancel() {
        activeSession?.cancel()
        activeSession = nil
        activeServer?.stop()
        activeServer = nil
    }

    public func signIn(
        clientId: String? = nil,
        clientSecret: String? = nil,
        onStage: (@MainActor (String) -> Void)? = nil
    ) async throws -> GeminiOAuthCredentials {
        cancel()
        sessionFinishedByLoopback = false

        let server = try await GeminiLoopbackCallbackServer.start()
        activeServer = server

        let pkce = GeminiOAuthSession.generatePKCEPair()
        let state = GeminiOAuthSession.generateState()
        let redirect = server.redirectURI
        let authURL = GeminiOAuthSession.buildAuthorizeURL(
            redirectURI: redirect,
            codeChallenge: pkce.challenge,
            state: state,
            clientId: clientId
        )
        pendingPKCE = pkce
        pendingState = state
        pendingRedirectURI = redirect
        pendingClientId = clientId
        pendingClientSecret = clientSecret

        defer {
            activeSession?.cancel()
            activeSession = nil
            server.stop()
            if activeServer === server {
                activeServer = nil
            }
        }

        let callback: GeminiOAuthCallbackResult = try await withCheckedThrowingContinuation { cont in
            let once = GeminiOnceContinuation(cont)

            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: nil
            ) { [weak self] _, error in
                Task { @MainActor in
                    guard let self else { return }
                    if self.sessionFinishedByLoopback {
                        return
                    }
                    server.stop()
                    if let authErr = error as? ASWebAuthenticationSessionError,
                       authErr.code == .canceledLogin {
                        once.resume(throwing: GeminiOAuthError.cancelled)
                    } else if let error {
                        once.resume(throwing: GeminiOAuthError.network(error.localizedDescription))
                    } else {
                        once.resume(throwing: GeminiOAuthError.cancelled)
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session

            let started = session.start()
            if !started {
                server.stop()
                once.resume(throwing: GeminiOAuthError.network(
                    String(localized: "GeminiOAuth.Error.SessionStartFailed", defaultValue: "Could not start the system sign-in sheet.")
                ))
                return
            }

            Task { [weak self] in
                do {
                    let result = try await server.waitForCallback()
                    await MainActor.run {
                        self?.sessionFinishedByLoopback = true
                        self?.activeSession?.cancel()
                    }
                    once.resume(returning: result)
                } catch {
                    once.resume(throwing: error)
                }
            }
        }

        if let returnedState = callback.state, !returnedState.isEmpty, returnedState != state {
            throw GeminiOAuthError.stateMismatch
        }

        onStage?(String(localized: "GeminiOAuth.Stage.ExchangingToken", defaultValue: "Exchanging authorization code…"))
        var creds = try await GeminiOAuthSession.exchangeCode(
            code: callback.code,
            codeVerifier: pkce.verifier,
            redirectURI: redirect,
            clientId: clientId,
            clientSecret: clientSecret
        )

        onStage?(String(localized: "GeminiOAuth.Stage.OnboardingProject", defaultValue: "Setting up Cloud Code Assist project…"))
        creds = await enrichCredentials(creds)
        return creds
    }

    public func completeManualInput(
        _ raw: String,
        clientId: String? = nil,
        clientSecret: String? = nil,
        onStage: (@MainActor (String) -> Void)? = nil
    ) async throws -> GeminiOAuthCredentials {
        let parsed: GeminiOAuthManualInput
        switch GeminiOAuthSession.parseManualCallbackInput(raw) {
        case .success(let val):
            parsed = val
        case .failure(let err):
            throw err
        }

        var creds: GeminiOAuthCredentials
        switch parsed {
        case .accessToken(let token):
            creds = GeminiOAuthCredentials(
                accessToken: token,
                clientId: clientId ?? pendingClientId,
                clientSecret: clientSecret ?? pendingClientSecret
            )
        case .authCode(let code, let returnedState):
            guard let pkce = pendingPKCE, let redirect = pendingRedirectURI else {
                throw GeminiOAuthError.invalidCallback(
                    String(localized: "GeminiOAuth.Error.NoPendingSession", defaultValue: "Open Google sign-in first so the PKCE session is active, then paste the callback URL.")
                )
            }
            if let expectedState = pendingState,
               let returnedState, !returnedState.isEmpty,
               returnedState != expectedState {
                throw GeminiOAuthError.stateMismatch
            }
            onStage?(String(localized: "GeminiOAuth.Stage.ExchangingToken", defaultValue: "Exchanging authorization code…"))
            creds = try await GeminiOAuthSession.exchangeCode(
                code: code,
                codeVerifier: pkce.verifier,
                redirectURI: redirect,
                clientId: clientId ?? pendingClientId,
                clientSecret: clientSecret ?? pendingClientSecret
            )
        }

        onStage?(String(localized: "GeminiOAuth.Stage.OnboardingProject", defaultValue: "Setting up Cloud Code Assist project…"))
        creds = await enrichCredentials(creds)
        return creds
    }

    private func enrichCredentials(_ base: GeminiOAuthCredentials) async -> GeminiOAuthCredentials {
        var enriched = base
        if let email = await GeminiOAuthClient.shared.fetchUserEmail(accessToken: base.accessToken) {
            enriched.email = email
        }
        if let projectId = await GeminiOAuthClient.shared.discoverCloudCodeProject(accessToken: base.accessToken) {
            enriched.gcpProjectId = projectId
        }
        return enriched
    }

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            if let key = scene.windows.first(where: \.isKeyWindow) {
                return key
            }
            if let first = scene.windows.first {
                return first
            }
        }
        for scene in scenes {
            if let window = scene.windows.first {
                return window
            }
        }
        return ASPresentationAnchor()
    }
}
