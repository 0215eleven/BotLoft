// Derived from ldjx7/multi-agent-account-manager (Copyright 2026 ldjx7),
// licensed under the Apache License, Version 2.0.
// Source: https://github.com/ldjx7/multi-agent-account-manager (src-tauri/src/protocol_dot.rs)
// Adapted for BotLoft iOS (ASWebAuthenticationSession + Network.framework loopback listener).

import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Security
import UIKit

public enum DotOAuthError: LocalizedError, Equatable, Sendable {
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
            return String(localized: "Dot.OAuth.Cancelled", defaultValue: "Sign-in was cancelled.")
        case .listenerUnavailable(let detail):
            return detail
        case .invalidCallback(let detail):
            return detail
        case .stateMismatch:
            return String(localized: "Dot.OAuth.StateMismatch", defaultValue: "OAuth state mismatch. Please restart sign-in.")
        case .providerError(let detail):
            return detail
        case .tokenExchangeFailed(let detail):
            return detail
        case .network(let detail):
            return detail
        }
    }
}

public struct DotPKCEPair: Equatable, Sendable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String, challenge: String) {
        self.verifier = verifier
        self.challenge = challenge
    }
}

public struct DotOAuthCallbackResult: Equatable, Sendable {
    public let code: String
    public let state: String?

    public init(code: String, state: String?) {
        self.code = code
        self.state = state
    }
}

public enum DotManualCallbackInput: Equatable, Sendable {
    case authCode(code: String, state: String?)
    case accessToken(String)
}

/// Pure OpenAI Official OAuth PKCE protocol helpers and token exchange client for ChatGPT Dot.
/// Never logs or prints authorization codes, PKCE verifiers, access tokens, or refresh tokens.
public enum DotOAuthSession {
    public static let clientId = "app_EMoamEEZ73f0CkXaXp7hrann"
    public static let issuer = "https://auth.openai.com"
    public static let authorizeEndpoint = "\(issuer)/oauth/authorize"
    public static let tokenEndpoint = "\(issuer)/oauth/token"
    public static let callbackPorts: [UInt16] = [1455, 1457]
    public static let callbackPath = "/auth/callback"
    public static let scope = "openid profile email offline_access"

    public static func redirectURI(port: UInt16 = 1455) -> String {
        "http://localhost:\(port)\(callbackPath)"
    }

    public static func generatePKCEPair() -> DotPKCEPair {
        let verifierBytes = secureRandomBytes(count: 32)
        let verifier = base64URLEncode(verifierBytes)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URLEncode(Data(digest))
        return DotPKCEPair(verifier: verifier, challenge: challenge)
    }

    public static func generateOAuthState() -> String {
        base64URLEncode(secureRandomBytes(count: 24))
    }

    public static func buildAuthorizeURL(
        redirectURI: String,
        codeChallenge: String,
        state: String
    ) -> URL {
        var comps = URLComponents(string: authorizeEndpoint)!
        comps.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "id_token_add_organizations", value: "true"),
            URLQueryItem(name: "codex_cli_simplified_flow", value: "true"),
            URLQueryItem(name: "originator", value: "codex_cli_rs"),
            URLQueryItem(name: "state", value: state)
        ]
        return comps.url!
    }

    /// Parses a manually pasted callback URL (`http://localhost:1455/auth/callback?code=...&state=...`),
    /// query fragment (`?code=...`), or JWT access token (`eyJ...` / `Bearer eyJ...`).
    public static func parseManualCallbackInput(_ raw: String) -> Result<DotManualCallbackInput, DotOAuthError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.invalidCallback(
                String(localized: "Dot.OAuth.EmptyManualInput", defaultValue: "Paste the callback URL (?code=...) or an OpenAI Access Token.")
            ))
        }

        // 1. Full http(s) callback URL or bare query string containing code= / error=
        let candidateURLString: String? = {
            if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                return trimmed
            }
            if trimmed.hasPrefix("?") {
                return "http://localhost:1455\(callbackPath)\(trimmed)"
            }
            if trimmed.hasPrefix("/auth/callback") {
                return "http://localhost:1455\(trimmed)"
            }
            if trimmed.contains("code=") && !trimmed.contains(" ") {
                return "http://localhost:1455\(callbackPath)?\(trimmed)"
            }
            return nil
        }()

        if let urlStr = candidateURLString, let comps = URLComponents(string: urlStr) {
            let items = comps.queryItems ?? []
            var code: String?
            var state: String?
            var errorDesc: String?
            for item in items {
                let val = (item.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !val.isEmpty else { continue }
                if item.name == "code" {
                    code = val
                } else if item.name == "state" {
                    state = val
                } else if item.name == "error_description" {
                    errorDesc = val
                } else if item.name == "error", errorDesc == nil {
                    errorDesc = val
                }
            }
            if let code, !code.isEmpty {
                return .success(.authCode(code: code, state: state))
            }
            if let errorDesc, !errorDesc.isEmpty {
                return .failure(.providerError("OpenAI OAuth error: \(errorDesc)"))
            }
        }

        // 2. Direct JWT Access Token (optionally prefixed with "Bearer ")
        let stripped: String = {
            if trimmed.lowercased().hasPrefix("bearer ") {
                return String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return trimmed
        }()
        let segs = stripped.split(separator: ".", omittingEmptySubsequences: false)
        if segs.count == 3,
           segs.allSatisfy({ !$0.isEmpty }),
           DotDirectAuth.decodeChatGptJWT(stripped).hasAnyClaim {
            return .success(.accessToken(stripped))
        }

        return .failure(.invalidCallback(
            String(localized: "Dot.OAuth.InvalidManualInput", defaultValue: "Unrecognized callback URL (?code=...) or OpenAI Access Token.")
        ))
    }

    /// Parses the raw HTTP request line received by the local loopback server.
    public static func parseCallbackHTTPRequest(_ rawRequest: String) -> Result<DotOAuthCallbackResult, DotOAuthError> {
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
        let items = comps.queryItems ?? []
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
            return .success(DotOAuthCallbackResult(code: code, state: state))
        }
        if let errDesc, !errDesc.isEmpty {
            return .failure(.providerError("OpenAI OAuth error: \(errDesc)"))
        }
        return .failure(.invalidCallback("OAuth callback is missing the authorization code."))
    }

    public static func parseTokenEndpointResponse(
        statusCode: Int,
        body: Data,
        existing: DotDirectCredentials? = nil,
        now: Date = Date()
    ) -> Result<DotDirectCredentials, DotOAuthError> {
        let json = (try? JSONSerialization.jsonObject(with: body, options: [])) as? [String: Any]
        guard (200...299).contains(statusCode) else {
            let detail: String = {
                if let desc = nonEmptyString(json?["error_description"]) {
                    return desc
                }
                if let errObj = json?["error"] as? [String: Any],
                   let msg = nonEmptyString(errObj["message"]) {
                    return msg
                }
                if let errStr = nonEmptyString(json?["error"]) {
                    return errStr
                }
                return "OpenAI OAuth token endpoint returned HTTP \(statusCode)"
            }()
            return .failure(.tokenExchangeFailed(detail))
        }

        guard let accessToken = nonEmptyString(json?["access_token"]) else {
            return .failure(.tokenExchangeFailed("OpenAI OAuth token response is missing access_token."))
        }
        let refreshToken = nonEmptyString(json?["refresh_token"]) ?? existing?.refreshToken
        let idToken = nonEmptyString(json?["id_token"]) ?? existing?.idToken
        let expiresInSeconds: Double? = {
            if let num = json?["expires_in"] as? NSNumber, num.doubleValue > 0 {
                return num.doubleValue
            }
            return nil
        }()

        let creds = DotDirectAuth.credentialsFromOAuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            idToken: idToken,
            expiresInSeconds: expiresInSeconds,
            existing: existing,
            now: now
        )
        return .success(creds)
    }

    public static func exchangeOAuthCode(
        code: String,
        codeVerifier: String,
        redirectURI: String,
        session: URLSession? = nil
    ) async throws -> DotDirectCredentials {
        let form = formURLEncoded([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("client_id", clientId),
            ("code_verifier", codeVerifier)
        ])
        return try await postTokenForm(form, existing: nil, session: session)
    }

    public static func refreshOAuthToken(
        refreshToken: String,
        existing: DotDirectCredentials? = nil,
        session: URLSession? = nil
    ) async throws -> DotDirectCredentials {
        let cleanRefresh = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRefresh.isEmpty else {
            throw DotOAuthError.tokenExchangeFailed("Missing refresh_token")
        }
        let form = formURLEncoded([
            ("grant_type", "refresh_token"),
            ("refresh_token", cleanRefresh),
            ("client_id", clientId)
        ])
        return try await postTokenForm(form, existing: existing, session: session)
    }

    private static func postTokenForm(
        _ formBody: String,
        existing: DotDirectCredentials?,
        session: URLSession?
    ) async throws -> DotDirectCredentials {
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
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = Data(formBody.utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: req)
        } catch is CancellationError {
            throw DotOAuthError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw DotOAuthError.cancelled
        } catch {
            throw DotOAuthError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw DotOAuthError.network("Invalid HTTP response from OpenAI OAuth token endpoint")
        }
        switch parseTokenEndpointResponse(statusCode: http.statusCode, body: data, existing: existing) {
        case .success(let creds):
            return creds
        case .failure(let err):
            throw err
        }
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func secureRandomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        // Fallback to SystemRandomNumberGenerator if SecRandomCopyBytes ever fails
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

private final class DotOnceContinuation<T>: @unchecked Sendable {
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

// MARK: - Loopback HTTP Listener (127.0.0.1:1455 / 1457 via Network.framework)

/// Temporary loopback-only HTTP server that listens on `127.0.0.1:1455` (fallback `1457`)
/// during an active `ASWebAuthenticationSession` OAuth login. Never binds to non-loopback interfaces.
public final class DotLoopbackOAuthServer: @unchecked Sendable {
    public let port: UInt16
    public var redirectURI: String { DotOAuthSession.redirectURI(port: port) }

    private let queue = DispatchQueue(label: "com.botloft.dot.oauth.loopback")
    private let lock = NSLock()
    private var ipv4Listener: NWListener?
    private var ipv6Listener: NWListener?
    private var callbackResult: Result<DotOAuthCallbackResult, DotOAuthError>?
    private var callbackContinuation: CheckedContinuation<DotOAuthCallbackResult, Error>?
    private var stopped = false

    private init(port: UInt16, ipv4Listener: NWListener, ipv6Listener: NWListener?) {
        self.port = port
        self.ipv4Listener = ipv4Listener
        self.ipv6Listener = ipv6Listener
    }

    deinit {
        stop()
    }

    /// Starts a loopback listener on the first available port in `ports` (default `[1455, 1457]`).
    public static func start(ports: [UInt16] = DotOAuthSession.callbackPorts) async throws -> DotLoopbackOAuthServer {
        var lastError = "Unable to bind loopback OAuth callback listener."
        for port in ports {
            do {
                return try await startOnPort(port)
            } catch {
                lastError = error.localizedDescription
            }
        }
        throw DotOAuthError.listenerUnavailable(lastError)
    }

    private static func startOnPort(_ port: UInt16) async throws -> DotLoopbackOAuthServer {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw DotOAuthError.listenerUnavailable("Invalid loopback port \(port)")
        }

        let paramsV4 = NWParameters.tcp
        paramsV4.allowLocalEndpointReuse = true
        paramsV4.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        let listenerV4: NWListener
        do {
            listenerV4 = try NWListener(using: paramsV4)
        } catch {
            throw DotOAuthError.listenerUnavailable("Could not listen on 127.0.0.1:\(port): \(error.localizedDescription)")
        }

        // Opportunistically also listen on [::1] so Safari resolving `localhost` to IPv6 hits immediately.
        var listenerV6: NWListener?
        let paramsV6 = NWParameters.tcp
        paramsV6.allowLocalEndpointReuse = true
        paramsV6.requiredLocalEndpoint = .hostPort(host: .ipv6(.loopback), port: nwPort)
        if let v6 = try? NWListener(using: paramsV6) {
            listenerV6 = v6
        }

        let server = DotLoopbackOAuthServer(port: port, ipv4Listener: listenerV4, ipv6Listener: listenerV6)
        // Network.framework requires newConnectionHandler to be installed BEFORE calling start(queue:).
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
            let once = DotOnceContinuation(cont)

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.resume(returning: ())
                case .failed(let err):
                    listener.cancel()
                    once.resume(throwing: DotOAuthError.listenerUnavailable(
                        "Loopback port \(port) failed: \(err.localizedDescription)"
                    ))
                case .cancelled:
                    once.resume(throwing: DotOAuthError.listenerUnavailable("Loopback port \(port) cancelled"))
                default:
                    break
                }
            }
            listener.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 2.5) {
                if once.resume(throwing: DotOAuthError.listenerUnavailable("Timed out binding 127.0.0.1:\(port)")) {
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

    public func waitForCallback() async throws -> DotOAuthCallbackResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<DotOAuthCallbackResult, Error>) in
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
                    cont.resume(throwing: DotOAuthError.cancelled)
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
        let contToCancel: CheckedContinuation<DotOAuthCallbackResult, Error>?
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
        contToCancel?.resume(throwing: DotOAuthError.cancelled)
    }

    private func finishCallback(_ result: Result<DotOAuthCallbackResult, DotOAuthError>) {
        let contToResume: CheckedContinuation<DotOAuthCallbackResult, Error>?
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

        // Slight delay before tearing down listeners so the HTTP 200 page flushes cleanly.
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

            // Ignore favicon or unrelated browser probe requests without aborting login.
            if let firstLine = rawText.split(whereSeparator: \.isNewline).first,
               firstLine.contains("/favicon.ico") {
                self.sendHTTPResponse(
                    connection: connection,
                    status: "404 Not Found",
                    body: "Not Found"
                )
                return
            }

            let parsed = DotOAuthSession.parseCallbackHTTPRequest(rawText)
            switch parsed {
            case .success(let callback):
                let html = """
                <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>BotLoft</title></head>
                <body style="font-family:-apple-system,sans-serif;text-align:center;padding:48px 20px;background:#0e0f12;color:#f5f5f7;">
                <h2>Sign-in complete</h2><p>Returning to BotLoft…</p>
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
                // Only fail the login on an actual /auth/callback error; ignore stray probes.
                if rawText.contains(DotOAuthSession.callbackPath) {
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

// MARK: - ASWebAuthenticationSession Coordinator (Supports Passkeys / Face ID)

/// Coordinates OpenAI official OAuth PKCE in-app using `ASWebAuthenticationSession`
/// (with `prefersEphemeralWebBrowserSession = false` so iOS Passkeys and Safari credentials work)
/// paired with `DotLoopbackOAuthServer` on `127.0.0.1:1455` (fallback `1457`).
@MainActor
public final class DotASWebAuthCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?
    private var activeServer: DotLoopbackOAuthServer?
    private var sessionFinishedByLoopback = false

    /// Active PKCE parameters exposed so the user can still paste a manual callback URL
    /// if they complete sign-in outside the automatic loopback redirect.
    public private(set) var pendingPKCE: DotPKCEPair?
    public private(set) var pendingState: String?
    public private(set) var pendingRedirectURI: String?
    public private(set) var pendingAuthorizeURL: URL?

    public func prepareManualSession(port: UInt16 = 1455) -> URL {
        let pkce = DotOAuthSession.generatePKCEPair()
        let state = DotOAuthSession.generateOAuthState()
        let redirect = DotOAuthSession.redirectURI(port: port)
        let url = DotOAuthSession.buildAuthorizeURL(
            redirectURI: redirect,
            codeChallenge: pkce.challenge,
            state: state
        )
        pendingPKCE = pkce
        pendingState = state
        pendingRedirectURI = redirect
        pendingAuthorizeURL = url
        return url
    }

    public func cancel() {
        activeSession?.cancel()
        activeSession = nil
        activeServer?.stop()
        activeServer = nil
    }

    /// Runs the full official OpenAI OAuth PKCE flow on iOS and returns Keychain-ready credentials.
    public func signIn() async throws -> DotDirectCredentials {
        cancel()
        sessionFinishedByLoopback = false

        let server = try await DotLoopbackOAuthServer.start()
        activeServer = server

        let pkce = DotOAuthSession.generatePKCEPair()
        let state = DotOAuthSession.generateOAuthState()
        let redirect = server.redirectURI
        let authURL = DotOAuthSession.buildAuthorizeURL(
            redirectURI: redirect,
            codeChallenge: pkce.challenge,
            state: state
        )
        pendingPKCE = pkce
        pendingState = state
        pendingRedirectURI = redirect
        pendingAuthorizeURL = authURL

        defer {
            activeSession?.cancel()
            activeSession = nil
            server.stop()
            if activeServer === server {
                activeServer = nil
            }
        }

        let callback: DotOAuthCallbackResult = try await withCheckedThrowingContinuation { cont in
            let once = DotOnceContinuation(cont)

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
                        once.resume(throwing: DotOAuthError.cancelled)
                    } else if let error {
                        once.resume(throwing: DotOAuthError.network(error.localizedDescription))
                    } else {
                        once.resume(throwing: DotOAuthError.cancelled)
                    }
                }
            }
            session.presentationContextProvider = self
            // Keep non-ephemeral so iCloud Passkeys / Face ID and Safari OpenAI session work.
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session

            let started = session.start()
            if !started {
                server.stop()
                once.resume(throwing: DotOAuthError.network(
                    String(localized: "Dot.OAuth.SessionStartFailed", defaultValue: "Could not start the system sign-in sheet.")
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
            throw DotOAuthError.stateMismatch
        }

        return try await DotOAuthSession.exchangeOAuthCode(
            code: callback.code,
            codeVerifier: pkce.verifier,
            redirectURI: redirect
        )
    }

    /// Completes sign-in from a user-pasted callback URL (`http://localhost:1455/auth/callback?code=...`)
    /// or a JWT Access Token when loopback capture is unavailable.
    public func completeManualInput(_ raw: String) async throws -> DotDirectCredentials {
        let parsed: DotManualCallbackInput
        switch DotOAuthSession.parseManualCallbackInput(raw) {
        case .success(let val):
            parsed = val
        case .failure(let err):
            throw err
        }

        switch parsed {
        case .accessToken(let token):
            return DotDirectAuth.credentialsFromOAuthTokens(
                accessToken: token,
                refreshToken: nil,
                idToken: nil,
                expiresInSeconds: nil,
                existing: nil
            )
        case .authCode(let code, let returnedState):
            guard let pkce = pendingPKCE, let redirect = pendingRedirectURI else {
                throw DotOAuthError.invalidCallback(
                    String(localized: "Dot.OAuth.NoPendingSession", defaultValue: "Start sign-in first so the PKCE session is active, then paste the callback URL.")
                )
            }
            if let expectedState = pendingState,
               let returnedState, !returnedState.isEmpty,
               returnedState != expectedState {
                throw DotOAuthError.stateMismatch
            }
            return try await DotOAuthSession.exchangeOAuthCode(
                code: code,
                codeVerifier: pkce.verifier,
                redirectURI: redirect
            )
        }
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
