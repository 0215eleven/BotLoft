import Foundation

public enum GeminiWebDirectError: LocalizedError, Sendable {
    case unauthorized(String)
    case rateLimited
    case httpError(Int, String)
    case network(String)
    case cancelled
    case uploadFailed(String)

    public var isAuthFailure: Bool {
        switch self {
        case .unauthorized: return true
        case .httpError(let code, _): return code == 401 || code == 403
        default: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let msg): return msg
        case .rateLimited:
            return String(localized: "GeminiWeb.Direct.RateLimited", defaultValue: "Gemini Web rate limit reached (HTTP 429). Please try again shortly.")
        case .httpError(let code, let msg):
            return msg.isEmpty ? "Gemini Web HTTP \(code)" : msg
        case .network(let msg): return msg
        case .cancelled:
            return String(localized: "GeminiWeb.Direct.Cancelled", defaultValue: "Generation cancelled.")
        case .uploadFailed(let msg): return msg
        }
    }
}

public struct GeminiWebVerifiedSession: Sendable {
    public let authUser: String
    public let email: String?
    public let displayName: String?
    public let planDisplayName: String?
    public let conversations: [GeminiWebConversationSummary]
}

/// Direct iOS network client for Gemini Web (`https://gemini.google.com`).
///
/// Uses an ephemeral `URLSession` with cookies attached strictly from Keychain
/// `GeminiWebDirectCredentials` + Google `SAPISIDHASH` signing. Never logs cookies
/// or Authorization headers.
public actor GeminiWebDirectClient {
    public static let shared = GeminiWebDirectClient()

    private let session: URLSession
    private var reqIdCounter: Int
    private var serverClockOffsetSec: Double = 0
    private var bootstrapCache: (key: String, bootstrap: GeminiWebBootstrap, fetchedAt: Date)?
    private var modelsCache: (authUser: String, models: [GeminiWebModelOption], fetchedAt: Date)?
    private var sessionCursors: [String: GeminiWebTurnCursor] = [:]
    private var mediaDataURLCache: [String: SyncedMediaPart] = [:]

    private struct CookieRotation {
        let sessionKey: String
        var cookies: [GeminiWebDirectCookie] = []
        var lastAttemptAt: Date?
        var pausedUntil: Date?
    }
    private var rotation: CookieRotation?
    private var rotatedCookiesHandler: (@Sendable (String, [GeminiWebDirectCookie]) async -> Void)?

    private let bootstrapTTL: TimeInterval = 5 * 60
    private let modelsTTL: TimeInterval = 10 * 60
    private let maxMediaBytes = 15 * 1024 * 1024

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 120  // long roundtable prompts: Gemini can take >30s before first byte
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
        self.reqIdCounter = Int.random(in: 100_000...899_999)
    }

    public func clearCaches() {
        bootstrapCache = nil
        modelsCache = nil
        sessionCursors.removeAll()
        mediaDataURLCache.removeAll()
    }

    public func cachedCursor(for conversationId: String) -> GeminiWebTurnCursor? {
        let key = GeminiWebDirectProtocol.normalizeConversationId(conversationId)
        guard !key.isEmpty else { return nil }
        return sessionCursors[key]
    }

    public func setCursor(_ cursor: GeminiWebTurnCursor?) {
        guard let cursor, !cursor.conversationId.isEmpty else { return }
        let key = GeminiWebDirectProtocol.normalizeConversationId(cursor.conversationId)
        sessionCursors[key] = cursor
    }

    // MARK: - Cookie Rotation (accounts.google.com/RotateCookies)
    //
    // Adapted from ldjx7/multi-agent-account-manager (src-tauri/src/protocol_gemini.rs), Apache-2.0.

    public func setRotatedCookiesHandler(
        _ handler: (@Sendable (_ sessionKey: String, _ rotated: [GeminiWebDirectCookie]) async -> Void)?
    ) {
        rotatedCookiesHandler = handler
    }

    /// Asks Google for fresh short-lived cookies when the last attempt for this sign-in is at
    /// least eight minutes old. Never throws: a failed rotation leaves the stored cookies as
    /// they are, and the next real request decides whether the sign-in still works.
    @discardableResult
    public func rotateCookiesIfDue(
        credentials: GeminiWebDirectCredentials,
        now: Date = Date()
    ) async -> GeminiWebRotateOutcome {
        guard let sessionKey = GeminiWebDirectAuth.rotationSessionKey(for: credentials) else { return .skipped }
        if rotation?.sessionKey != sessionKey {
            rotation = CookieRotation(sessionKey: sessionKey)
        }
        if let pausedUntil = rotation?.pausedUntil, now < pausedUntil { return .skipped }
        if let lastAttemptAt = rotation?.lastAttemptAt,
           now.timeIntervalSince(lastAttemptAt) < GeminiWebDirectAuth.rotateIntervalSeconds {
            return .skipped
        }
        // Recorded before the request so a second caller arriving meanwhile does not rotate too.
        rotation?.lastAttemptAt = now

        let outcome = await requestRotatedCookies(credentials: effectiveCredentials(credentials))
        guard rotation?.sessionKey == sessionKey else { return outcome }
        switch outcome {
        case .rotated(let cookies):
            for cookie in cookies {
                rotation?.cookies.removeAll { $0.name == cookie.name }
                rotation?.cookies.append(cookie)
            }
            await rotatedCookiesHandler?(sessionKey, cookies)
        case .rateLimited:
            rotation?.pausedUntil = now.addingTimeInterval(GeminiWebDirectAuth.rotateRateLimitBackoffSeconds)
        case .authFailed:
            // Stop asking until the user signs in again; a new sign-in has a new session key.
            rotation?.pausedUntil = Date.distantFuture
        case .unchanged, .transientError, .skipped:
            break
        }
        return outcome
    }

    private func requestRotatedCookies(credentials: GeminiWebDirectCredentials) async -> GeminiWebRotateOutcome {
        let url = GeminiWebDirectAuth.rotateCookiesURL
        let cookieHeader = credentials.cookieHeaderValue(forHost: url.host ?? "accounts.google.com")
        guard !cookieHeader.isEmpty else { return .skipped }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://accounts.google.com", forHTTPHeaderField: "Origin")
        req.setValue("https://accounts.google.com/", forHTTPHeaderField: "Referer")
        req.setValue(GeminiWebDirectAuth.safariUserAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(#"[000,"-0000000000000000000"]"#.utf8)
        do {
            let (_, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return .transientError("RotateCookies returned no HTTP response")
            }
            return GeminiWebDirectAuth.rotateOutcome(
                statusCode: http.statusCode,
                headerFields: http.allHeaderFields,
                url: url
            )
        } catch {
            return .transientError(error.localizedDescription)
        }
    }

    /// The credentials with the newest rotated cookies of the same sign-in applied.
    private func effectiveCredentials(_ credentials: GeminiWebDirectCredentials) -> GeminiWebDirectCredentials {
        guard let rotation, !rotation.cookies.isEmpty,
              rotation.sessionKey == GeminiWebDirectAuth.rotationSessionKey(for: credentials) else {
            return credentials
        }
        return GeminiWebDirectAuth.applyingRotatedCookies(rotation.cookies, to: credentials)
    }

    // MARK: - Session Verification & Bootstrap

    public func verifySession(credentials: GeminiWebDirectCredentials) async throws -> GeminiWebVerifiedSession {
        guard credentials.hasSigningCookie else {
            throw GeminiWebDirectError.unauthorized(
                String(localized: "GeminiWeb.Direct.MissingCookies", defaultValue: "Missing Google sign-in cookies (SAPISID). Please sign in again.")
            )
        }
        var candidates: [String] = []
        if let u = GeminiWebDirectAuth.parseAuthUser(credentials.authUser) {
            candidates.append(u)
        }
        for fallback in ["0", "1", "2"] where !candidates.contains(fallback) {
            candidates.append(fallback)
        }

        var lastAuthError: GeminiWebDirectError?
        for authUser in candidates {
            var trial = credentials
            trial.authUser = authUser
            do {
                // No rotation while signing in: the credentials are not saved yet, so a rotated
                // cookie could not be stored with them.
                let boot = try await fetchBootstrap(
                    credentials: trial,
                    conversationId: nil,
                    forceRefresh: true,
                    rotateCookies: false
                )
                return GeminiWebVerifiedSession(
                    authUser: authUser,
                    email: boot.email,
                    displayName: boot.displayName ?? boot.email?.split(separator: "@").first.map(String.init),
                    planDisplayName: boot.planDisplayName,
                    conversations: boot.conversations
                )
            } catch let err as GeminiWebDirectError where err.isAuthFailure {
                lastAuthError = err
                continue
            }
        }
        throw lastAuthError ?? GeminiWebDirectError.unauthorized(
            String(localized: "GeminiWeb.Direct.SessionExpired", defaultValue: "Your Gemini Web sign-in expired. Please sign in again.")
        )
    }

    public func fetchBootstrap(
        credentials: GeminiWebDirectCredentials,
        conversationId: String? = nil,
        forceRefresh: Bool = false,
        rotateCookies: Bool = true
    ) async throws -> GeminiWebBootstrap {
        if rotateCookies {
            await rotateCookiesIfDue(credentials: credentials)
        }
        let authUser = GeminiWebDirectAuth.parseAuthUser(credentials.authUser) ?? "0"
        let cacheKey = "\(authUser):\(conversationId ?? "app")"
        if !forceRefresh, conversationId == nil,
           let cached = bootstrapCache,
           cached.key == cacheKey,
           Date().timeIntervalSince(cached.fetchedAt) < bootstrapTTL,
           cached.bootstrap.atToken != nil {
            return cached.bootstrap
        }

        let targetURL = GeminiWebDirectProtocol.appURL(conversationId: conversationId, authUser: authUser)
        var req = try makeRequest(url: targetURL, method: "GET", credentials: credentials, authUser: authUser)
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let (data, response) = try await performData(req)
        guard let http = response as? HTTPURLResponse else {
            throw GeminiWebDirectError.network("Invalid HTTP response from Gemini Web")
        }
        observeServerClock(from: http)
        if http.statusCode == 429 { throw GeminiWebDirectError.rateLimited }
        if http.statusCode == 401 || http.statusCode == 403 {
            bootstrapCache = nil
            throw GeminiWebDirectError.unauthorized("Gemini Web session rejected (HTTP \(http.statusCode))")
        }
        guard (200...299).contains(http.statusCode) else {
            throw GeminiWebDirectError.httpError(http.statusCode, "Gemini Web bootstrap HTTP \(http.statusCode)")
        }

        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let finalURL = http.url ?? targetURL
        let bootstrap = GeminiWebDirectProtocol.extractBootstrap(html: html, sourceURL: finalURL)
        guard bootstrap.signedIn else {
            bootstrapCache = nil
            throw GeminiWebDirectError.unauthorized(
                String(localized: "GeminiWeb.Direct.SessionExpired", defaultValue: "Your Gemini Web sign-in expired. Please sign in again.")
            )
        }
        if conversationId == nil {
            bootstrapCache = (cacheKey, bootstrap, Date())
        }
        return bootstrap
    }

    // MARK: - Live Models (`otAQ7b`)

    public func listModels(
        credentials: GeminiWebDirectCredentials,
        forceRefresh: Bool = false
    ) async throws -> [GeminiWebModelOption] {
        let authUser = GeminiWebDirectAuth.parseAuthUser(credentials.authUser) ?? "0"
        if !forceRefresh,
           let cached = modelsCache,
           cached.authUser == authUser,
           Date().timeIntervalSince(cached.fetchedAt) < modelsTTL {
            return cached.models
        }
        let payload = try await callRPC(
            credentials: credentials,
            rpcId: GeminiWebDirectProtocol.RPCId.getUserStatus,
            payload: [Any](),
            extraHeaders: GeminiWebDirectProtocol.buildUserStatusHeaders(),
            retryOnAuth: true
        )
        let models = payload.map { GeminiWebDirectProtocol.parseModels(from: $0) } ?? []
        modelsCache = (authUser, models, Date())
        return models
    }

    // MARK: - Conversations (`MaZiqc` / `hNvQHb` / `ST9vvd`)

    public func listConversations(
        credentials: GeminiWebDirectCredentials,
        pageSize: Int = 30
    ) async throws -> [GeminiWebConversationSummary] {
        do {
            let payload = try await callRPC(
                credentials: credentials,
                rpcId: GeminiWebDirectProtocol.RPCId.listConversations,
                payload: GeminiWebDirectProtocol.buildListConversationsPayload(pageSize: pageSize),
                extraHeaders: [:],
                retryOnAuth: true
            )
            if let payload {
                let parsed = GeminiWebDirectProtocol.parseConversations(from: payload)
                if !parsed.isEmpty { return parsed }
            }
        } catch let err as GeminiWebDirectError {
            if err.isAuthFailure { throw err }
            if case .rateLimited = err { throw err }
        }
        let boot = try await fetchBootstrap(credentials: credentials, conversationId: nil, forceRefresh: true)
        return boot.conversations
    }

    public func getConversation(
        credentials: GeminiWebDirectCredentials,
        conversationId: String
    ) async throws -> GeminiWebConversationTranscript {
        let normalizedId = GeminiWebDirectProtocol.normalizeConversationId(conversationId)
        guard !normalizedId.isEmpty else {
            return GeminiWebConversationTranscript(conversationId: "", messages: [], lastTurn: nil)
        }

        // First try hNvQHb RPC directly (fast, structured, chronological/newest-first turns).
        var transcript: GeminiWebConversationTranscript?
        do {
            let payload = try await callRPC(
                credentials: credentials,
                rpcId: GeminiWebDirectProtocol.RPCId.getConversation,
                payload: GeminiWebDirectProtocol.buildGetConversationPayload(conversationId: normalizedId),
                sourcePath: "/app/\(normalizedId)",
                extraHeaders: [:],
                retryOnAuth: true
            )
            if let payload {
                let parsed = GeminiWebDirectProtocol.parseConversation(from: payload, conversationId: normalizedId)
                if !parsed.messages.isEmpty || parsed.lastTurn != nil {
                    transcript = parsed
                }
            }
        } catch let err as GeminiWebDirectError {
            if err.isAuthFailure { throw err }
            if case .rateLimited = err { throw err }
        }

        if transcript == nil {
            let boot = try await fetchBootstrap(credentials: credentials, conversationId: normalizedId, forceRefresh: true)
            let decodedInit: [Any] = boot.initDataRaw.compactMap { raw in
                guard let data = raw.data(using: .utf8) else { return nil }
                return try? JSONSerialization.jsonObject(with: data, options: [])
            }
            transcript = GeminiWebDirectProtocol.parseConversation(from: decodedInit, conversationId: normalizedId)
        }

        let finalTranscript = transcript ?? GeminiWebConversationTranscript(conversationId: normalizedId, messages: [], lastTurn: nil)
        if let last = finalTranscript.lastTurn, !last.responseId.isEmpty {
            sessionCursors[normalizedId] = last
        } else {
            sessionCursors.removeValue(forKey: normalizedId)
        }
        return finalTranscript
    }

    public func deleteConversation(
        credentials: GeminiWebDirectCredentials,
        conversationId: String
    ) async throws {
        let normalizedId = GeminiWebDirectProtocol.normalizeConversationId(conversationId)
        guard !normalizedId.isEmpty else { return }
        _ = try await callRPC(
            credentials: credentials,
            rpcId: GeminiWebDirectProtocol.RPCId.deleteConversation,
            payload: GeminiWebDirectProtocol.buildDeleteConversationPayload(conversationId: normalizedId),
            extraHeaders: [:],
            retryOnAuth: true
        )
        sessionCursors.removeValue(forKey: normalizedId)
    }

    // MARK: - Resumable Image / File Upload

    public func uploadAttachment(
        credentials: GeminiWebDirectCredentials,
        attachment: MobileOutboundAttachment,
        bootstrap: GeminiWebBootstrap
    ) async throws -> GeminiWebUploadedAttachment {
        guard let rawBytes = Self.decodeDataURLBytes(attachment.dataUrl), !rawBytes.isEmpty else {
            throw GeminiWebDirectError.uploadFailed("Empty or unreadable attachment data for \(attachment.name)")
        }

        let authUser = GeminiWebDirectAuth.parseAuthUser(credentials.authUser) ?? "0"
        let useClients6 = bootstrap.uploadClientPctx != nil && !(bootstrap.uploadClientPctx?.isEmpty ?? true)
        let startURL = URL(string: useClients6
            ? "https://push.clients6.google.com/upload/"
            : "https://content-push.googleapis.com/upload")!

        var startReq = try makeRequest(
            url: startURL,
            method: "POST",
            credentials: credentials,
            authUser: authUser,
            includeSapisid: true
        )
        let pushId = bootstrap.uploadPushId ?? GeminiWebDirectProtocol.defaultUploadPushId
        startReq.setValue(pushId, forHTTPHeaderField: "Push-ID")
        startReq.setValue("bard-storage", forHTTPHeaderField: "X-Tenant-Id")
        startReq.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        startReq.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        startReq.setValue(String(rawBytes.count), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        startReq.setValue(attachment.mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        startReq.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        if let pctx = bootstrap.uploadClientPctx, !pctx.isEmpty {
            startReq.setValue(pctx, forHTTPHeaderField: "X-Client-Pctx")
        }
        startReq.httpBody = "File name: \(attachment.name)".data(using: .utf8)

        let (_, startResp) = try await performData(startReq)
        guard let startHTTP = startResp as? HTTPURLResponse else {
            throw GeminiWebDirectError.uploadFailed("Invalid upload initiation response")
        }
        if startHTTP.statusCode == 401 || startHTTP.statusCode == 403 {
            throw GeminiWebDirectError.unauthorized("Gemini Web upload unauthorized (HTTP \(startHTTP.statusCode))")
        }
        guard (200...299).contains(startHTTP.statusCode),
              let uploadURLStr = startHTTP.value(forHTTPHeaderField: "X-Goog-Upload-URL"),
              let uploadURL = URL(string: uploadURLStr) else {
            throw GeminiWebDirectError.uploadFailed("Gemini Web upload initiation failed (HTTP \(startHTTP.statusCode))")
        }

        var finalizeReq = try makeRequest(
            url: uploadURL,
            method: "POST",
            credentials: credentials,
            authUser: authUser,
            includeSapisid: true
        )
        finalizeReq.setValue(pushId, forHTTPHeaderField: "Push-ID")
        finalizeReq.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        finalizeReq.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        finalizeReq.setValue(attachment.mimeType, forHTTPHeaderField: "Content-Type")
        finalizeReq.httpBody = rawBytes

        let (finData, finResp) = try await performData(finalizeReq)
        guard let finHTTP = finResp as? HTTPURLResponse, (200...299).contains(finHTTP.statusCode) else {
            let code = (finResp as? HTTPURLResponse)?.statusCode ?? 0
            throw GeminiWebDirectError.uploadFailed("Gemini Web file upload failed (HTTP \(code))")
        }
        let uploadedPath = (String(data: finData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !uploadedPath.isEmpty else {
            throw GeminiWebDirectError.uploadFailed("Gemini Web returned an empty upload path")
        }
        return GeminiWebUploadedAttachment(uploadedPath: uploadedPath, filename: attachment.name)
    }

    private static func decodeDataURLBytes(_ dataURL: String) -> Data? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let b64 = String(dataURL[dataURL.index(after: comma)...])
        return Data(base64Encoded: b64, options: [.ignoreUnknownCharacters])
    }

    // MARK: - Authenticated Media Download (for Generated Images)

    /// Downloads allowlisted Google media URLs using the user's Gemini cookies and converts them
    /// to inline `data:` URIs so generated images render and save natively without unauthenticated loads.
    public func resolveMediaParts(
        credentials: GeminiWebDirectCredentials,
        parts: [SyncedMediaPart]
    ) async -> [SyncedMediaPart] {
        guard !parts.isEmpty else { return [] }
        var resolved: [SyncedMediaPart] = []
        for part in parts {
            if part.path.hasPrefix("data:") || !GeminiWebDirectProtocol.isAllowedMediaURL(part.path) {
                resolved.append(part)
                continue
            }
            if let cached = mediaDataURLCache[part.path] {
                resolved.append(cached)
                continue
            }
            if let downloaded = await downloadMediaAsDataURL(credentials: credentials, part: part) {
                if mediaDataURLCache.count > 64 { mediaDataURLCache.removeAll() }
                mediaDataURLCache[part.path] = downloaded
                resolved.append(downloaded)
            } else {
                resolved.append(part)
            }
        }
        return resolved
    }

    private func downloadMediaAsDataURL(
        credentials: GeminiWebDirectCredentials,
        part: SyncedMediaPart
    ) async -> SyncedMediaPart? {
        guard let url = URL(string: part.path), GeminiWebDirectProtocol.isAllowedMediaURL(part.path) else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(GeminiWebDirectAuth.safariUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("\(GeminiWebDirectProtocol.origin)/", forHTTPHeaderField: "Referer")
        req.setValue("image/*, application/pdf, */*;q=0.8", forHTTPHeaderField: "Accept")
        let cookieHeader = credentials.cookieHeaderValue(forHost: url.host ?? "googleusercontent.com")
        if !cookieHeader.isEmpty {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            guard !data.isEmpty, data.count <= maxMediaBytes else { return nil }
            let headerMime = http.value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let mime = (headerMime?.contains("/") == true ? headerMime : nil) ?? part.mimeType ?? "image/jpeg"
            let dataUrl = "data:\(mime);base64,\(data.base64EncodedString())"
            return SyncedMediaPart(
                kind: mime.hasPrefix("image/") ? "image" : "file",
                path: dataUrl,
                name: part.name ?? "gemini-image.png",
                mimeType: mime
            )
        } catch {
            return nil
        }
    }

    // MARK: - Streaming Chat (`StreamGenerate`)

    public func streamMessage(
        credentials: GeminiWebDirectCredentials,
        text: String,
        conversationId: String?,
        explicitCursor: GeminiWebTurnCursor? = nil,
        model: GeminiWebModelOption? = nil,
        attachments: [MobileOutboundAttachment] = [],
        onUpdate: @escaping @Sendable (GeminiWebTurnSnapshot) async -> Void
    ) async throws -> GeminiWebTurnSnapshot {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            throw GeminiWebDirectError.httpError(400, "Message text is required")
        }

        let normalizedConvId = conversationId.map { GeminiWebDirectProtocol.normalizeConversationId($0) } ?? ""
        var cursor: GeminiWebTurnCursor? = explicitCursor
        if cursor == nil, !normalizedConvId.isEmpty {
            cursor = sessionCursors[normalizedConvId]
            if cursor == nil {
                if let hist = try? await getConversation(credentials: credentials, conversationId: normalizedConvId) {
                    cursor = hist.lastTurn
                }
            }
        }
        try Task.checkCancellation()

        let bootstrap = try await fetchBootstrap(credentials: credentials, conversationId: nil, forceRefresh: false)
        try Task.checkCancellation()

        var uploaded: [GeminiWebUploadedAttachment] = []
        for att in attachments {
            try Task.checkCancellation()
            let up = try await uploadAttachment(credentials: credentials, attachment: att, bootstrap: bootstrap)
            uploaded.append(up)
        }

        let authUser = GeminiWebDirectAuth.parseAuthUser(credentials.authUser) ?? "0"
        reqIdCounter += 1000
        let streamURL = GeminiWebDirectProtocol.buildStreamGenerateURL(
            bootstrap: bootstrap,
            authUser: authUser,
            requestId: reqIdCounter
        )
        let promptText = trimmed.isEmpty ? "Please inspect the attached file." : trimmed
        let payload = GeminiWebDirectProtocol.buildStreamGeneratePayload(
            text: promptText,
            conversationId: (cursor?.conversationId.isEmpty == false ? cursor?.conversationId : nil) ?? (normalizedConvId.isEmpty ? nil : normalizedConvId),
            responseId: cursor?.responseId.isEmpty == false ? cursor?.responseId : nil,
            candidateId: cursor?.candidateId.isEmpty == false ? cursor?.candidateId : nil,
            attachments: uploaded
        )

        var req = try makeRequest(url: streamURL, method: "POST", credentials: credentials, authUser: authUser)
        req.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("text/plain, */*", forHTTPHeaderField: "Accept")
        for (k, v) in GeminiWebDirectProtocol.buildModelHeaders(model) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = GeminiWebDirectProtocol.buildFormBody(fReq: payload, atToken: bootstrap.atToken).data(using: .utf8)

        let bytesStream: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytesStream, response) = try await session.bytes(for: req)
        } catch is CancellationError {
            throw GeminiWebDirectError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw GeminiWebDirectError.cancelled
        } catch {
            throw GeminiWebDirectError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw GeminiWebDirectError.network("Invalid response from Gemini Web StreamGenerate")
        }
        observeServerClock(from: http)
        if http.statusCode == 429 { throw GeminiWebDirectError.rateLimited }
        if http.statusCode == 401 || http.statusCode == 403 {
            bootstrapCache = nil
            throw GeminiWebDirectError.unauthorized("Gemini Web session expired (HTTP \(http.statusCode))")
        }
        guard (200...299).contains(http.statusCode) else {
            throw GeminiWebDirectError.httpError(http.statusCode, "Gemini Web StreamGenerate HTTP \(http.statusCode)")
        }

        let parser = GeminiWebBatchexecuteParser()
        let accumulator = GeminiWebStreamAccumulator()
        var pendingBytes = Data()
        pendingBytes.reserveCapacity(8192)
        var lastEmittedLength = -1
        var lastEmittedThought = ""

        do {
            for try await byte in bytesStream {
                try Task.checkCancellation()
                pendingBytes.append(byte)
                if byte == 0x0A || pendingBytes.count >= 4096 {
                    if let chunk = String(data: pendingBytes, encoding: .utf8) {
                        pendingBytes.removeAll(keepingCapacity: true)
                        let events = try parser.push(chunk)
                        for event in events {
                            switch event {
                            case .rpc(_, let rpcPayload):
                                if let snap = accumulator.push(rpcPayload) {
                                    let textChanged = snap.text.count != lastEmittedLength
                                    let thoughtChanged = (snap.thought ?? "") != lastEmittedThought
                                    if textChanged || thoughtChanged {
                                        lastEmittedLength = snap.text.count
                                        lastEmittedThought = snap.thought ?? ""
                                        await onUpdate(snap)
                                    }
                                }
                            case .error(let code, _, let message):
                                if code == 16 || code == 401 || code == 403 {
                                    bootstrapCache = nil
                                    throw GeminiWebDirectError.unauthorized(message)
                                }
                                if code == 429 { throw GeminiWebDirectError.rateLimited }
                                throw GeminiWebDirectError.httpError(code == 0 ? 502 : code, message)
                            }
                        }
                    }
                }
            }
            if !pendingBytes.isEmpty {
                let tail = String(decoding: pendingBytes, as: UTF8.self)
                let events = try parser.push(tail)
                for event in events {
                    if case .rpc(_, let rpcPayload) = event {
                        _ = accumulator.push(rpcPayload)
                    }
                }
            }
            let finishingEvents = try parser.finish()
            for event in finishingEvents {
                if case .rpc(_, let rpcPayload) = event {
                    _ = accumulator.push(rpcPayload)
                }
            }
        } catch is CancellationError {
            throw GeminiWebDirectError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw GeminiWebDirectError.cancelled
        } catch let err as GeminiWebDirectError {
            throw err
        } catch {
            if accumulator.snapshot(done: true) == nil {
                throw GeminiWebDirectError.network(error.localizedDescription)
            }
        }

        guard let finalSnap = accumulator.snapshot(done: true) else {
            throw GeminiWebDirectError.httpError(502, "Gemini Web returned an empty response")
        }

        if !finalSnap.conversationId.isEmpty && !finalSnap.responseId.isEmpty {
            let norm = GeminiWebDirectProtocol.normalizeConversationId(finalSnap.conversationId)
            sessionCursors[norm] = GeminiWebTurnCursor(
                conversationId: norm,
                responseId: finalSnap.responseId,
                candidateId: finalSnap.candidateId
            )
        }
        return finalSnap
    }

    // MARK: - Internal RPC & Request Signing Helpers

    private func callRPC(
        credentials: GeminiWebDirectCredentials,
        rpcId: String,
        payload: Any,
        sourcePath: String = "/app",
        extraHeaders: [String: String],
        retryOnAuth: Bool
    ) async throws -> Any? {
        let authUser = GeminiWebDirectAuth.parseAuthUser(credentials.authUser) ?? "0"
        let bootstrap = try await fetchBootstrap(credentials: credentials, conversationId: nil, forceRefresh: false)
        reqIdCounter += 1000
        let url = GeminiWebDirectProtocol.buildBatchexecuteURL(
            rpcId: rpcId,
            bootstrap: bootstrap,
            authUser: authUser,
            sourcePath: sourcePath,
            requestId: reqIdCounter
        )
        var req = try makeRequest(url: url, method: "POST", credentials: credentials, authUser: authUser)
        req.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = GeminiWebDirectProtocol.buildBatchexecuteBody(
            rpcId: rpcId,
            payload: payload,
            atToken: bootstrap.atToken
        ).data(using: .utf8)

        let (data, resp) = try await performData(req)
        guard let http = resp as? HTTPURLResponse else {
            throw GeminiWebDirectError.network("Invalid HTTP response from Gemini Web RPC \(rpcId)")
        }
        observeServerClock(from: http)
        if http.statusCode == 429 { throw GeminiWebDirectError.rateLimited }
        if http.statusCode == 401 || http.statusCode == 403 {
            if retryOnAuth {
                bootstrapCache = nil
                return try await callRPC(
                    credentials: credentials,
                    rpcId: rpcId,
                    payload: payload,
                    sourcePath: sourcePath,
                    extraHeaders: extraHeaders,
                    retryOnAuth: false
                )
            }
            throw GeminiWebDirectError.unauthorized("Gemini Web RPC HTTP \(http.statusCode)")
        }
        guard (200...299).contains(http.statusCode) else {
            throw GeminiWebDirectError.httpError(http.statusCode, "Gemini Web RPC HTTP \(http.statusCode)")
        }

        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let parser = GeminiWebBatchexecuteParser()
        let events = try parser.push(text) + parser.finish()
        for event in events {
            switch event {
            case .error(let code, _, let message):
                if (code == 16 || code == 401 || code == 403) && retryOnAuth {
                    bootstrapCache = nil
                    return try await callRPC(
                        credentials: credentials,
                        rpcId: rpcId,
                        payload: payload,
                        sourcePath: sourcePath,
                        extraHeaders: extraHeaders,
                        retryOnAuth: false
                    )
                }
                if code == 16 || code == 401 || code == 403 {
                    throw GeminiWebDirectError.unauthorized(message)
                }
                throw GeminiWebDirectError.httpError(code == 0 ? 502 : code, message)
            case .rpc(let gotId, let innerPayload):
                if gotId == rpcId { return innerPayload }
            }
        }
        for event in events {
            if case .rpc(_, let innerPayload) = event { return innerPayload }
        }
        return nil
    }

    private func makeRequest(
        url: URL,
        method: String,
        credentials: GeminiWebDirectCredentials,
        authUser: String,
        includeSapisid: Bool = true
    ) throws -> URLRequest {
        let host = url.host ?? "gemini.google.com"
        let credentials = effectiveCredentials(credentials)
        let cookieHeader = credentials.cookieHeaderValue(forHost: host)
        guard !cookieHeader.isEmpty else {
            throw GeminiWebDirectError.unauthorized(
                String(localized: "GeminiWeb.Direct.MissingCookies", defaultValue: "Missing Google sign-in cookies (SAPISID). Please sign in again.")
            )
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("1", forHTTPHeaderField: "X-Same-Domain")
        // gemini.google.com picks the account from the /u/<n> path; only the upload hosts,
        // which have no such path, still need the header.
        if host != "gemini.google.com" {
            req.setValue(authUser, forHTTPHeaderField: "X-Goog-AuthUser")
        }
        req.setValue(GeminiWebDirectProtocol.origin, forHTTPHeaderField: "Origin")
        req.setValue("\(GeminiWebDirectProtocol.origin)/", forHTTPHeaderField: "Referer")
        req.setValue(GeminiWebDirectAuth.safariUserAgent, forHTTPHeaderField: "User-Agent")

        if includeSapisid {
            let nowSec = Int(Date().timeIntervalSince1970 + serverClockOffsetSec)
            guard let authHeader = GeminiWebDirectAuth.buildSapisidAuthHeader(
                cookies: credentials.activeCookies(),
                origin: GeminiWebDirectProtocol.origin,
                nowSec: nowSec
            ) else {
                throw GeminiWebDirectError.unauthorized(
                    String(localized: "GeminiWeb.Direct.MissingCookies", defaultValue: "Missing Google sign-in cookies (SAPISID). Please sign in again.")
                )
            }
            req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func performData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch is CancellationError {
            throw GeminiWebDirectError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw GeminiWebDirectError.cancelled
        } catch {
            throw GeminiWebDirectError.network(error.localizedDescription)
        }
    }

    private func observeServerClock(from http: HTTPURLResponse) {
        guard let dateStr = http.value(forHTTPHeaderField: "Date") else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let serverDate = formatter.date(from: dateStr) {
            let offset = serverDate.timeIntervalSince(Date())
            if abs(offset) <= 24 * 3600 {
                serverClockOffsetSec = offset
            }
        }
    }
}
