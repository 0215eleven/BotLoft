// Derived from OpenMinis/OpenMinis (https://github.com/OpenMinis/OpenMinis),
// licensed under the GNU General Public License, Version 3.0 (GPL-3.0).
// Original sources: src/ios/Providers/Gemini/OAuth/GeminiOAuthManager.swift,
// src/ios/Providers/Gemini/GeminiProvider.swift, and src/ios/Providers/Gemini/GeminiModelsAPI.swift.
// Adapted for BotLoft iOS.

import Foundation

public enum GeminiOAuthClientError: LocalizedError, Equatable, Sendable {
    case unauthorized(String)
    case rateLimited(String)
    case missingProject(String)
    case httpError(Int, String)
    case network(String)
    case cancelled

    public var isAuthFailure: Bool {
        switch self {
        case .unauthorized: return true
        case .httpError(let code, _): return code == 401
        default: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let msg): return msg
        case .rateLimited(let msg): return msg
        case .missingProject(let msg): return msg
        case .httpError(_, let msg): return msg
        case .network(let msg): return msg
        case .cancelled:
            return String(localized: "GeminiOAuth.Error.StreamCancelled", defaultValue: "Generation cancelled.")
        }
    }
}

/// Direct iOS network client for Google OAuth + Cloud Code Assist (`cloudcode-pa.googleapis.com`).
///
/// Uses an ephemeral `URLSession` with Bearer tokens loaded strictly from Keychain.
/// Supports automatic token refresh, single retry on HTTP 401, `loadCodeAssist -> onboardUser`
/// project discovery, and cancellable SSE streaming. Never logs tokens or secrets.
public actor GeminiOAuthClient {
    public static let shared = GeminiOAuthClient()

    private let session: URLSession
    private var refreshedCredentialsHandler: (@Sendable (GeminiOAuthCredentials) async -> Void)?
    private var modelsCache: (accountKey: String, models: [GeminiOAuthModelOption], fetchedAt: Date)?
    private let modelsTTL: TimeInterval = 10 * 60

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 120  // long roundtable prompts: Gemini can take >30s before first byte
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
    }

    public func setRefreshedCredentialsHandler(_ handler: (@Sendable (GeminiOAuthCredentials) async -> Void)?) {
        refreshedCredentialsHandler = handler
    }

    public func clearCaches() {
        modelsCache = nil
    }

    // MARK: - Token Auto-Refresh

    public func ensureFreshCredentials(
        _ credentials: GeminiOAuthCredentials,
        forceRefresh: Bool = false
    ) async throws -> GeminiOAuthCredentials {
        if !forceRefresh && !credentials.isExpired(skewSeconds: 300) {
            return credentials
        }
        guard credentials.canRefresh, let refreshToken = credentials.refreshToken else {
            if credentials.isExpired(skewSeconds: 0) {
                throw GeminiOAuthClientError.unauthorized(
                    String(localized: "GeminiOAuth.Error.SessionExpired", defaultValue: "Google OAuth authorization expired. Please sign in again.")
                )
            }
            return credentials
        }
        do {
            let refreshed = try await GeminiOAuthSession.refreshAccessToken(
                refreshToken: refreshToken,
                existing: credentials,
                session: session
            )
            if let handler = refreshedCredentialsHandler {
                await handler(refreshed)
            }
            return refreshed
        } catch let oauthErr as GeminiOAuthError {
            throw GeminiOAuthClientError.unauthorized(oauthErr.localizedDescription)
        } catch {
            throw GeminiOAuthClientError.unauthorized(error.localizedDescription)
        }
    }

    // MARK: - User Info & Project Discovery (`loadCodeAssist` -> `onboardUser` -> CRM fallback)

    public func fetchUserEmail(accessToken: String) async -> String? {
        guard let url = URL(string: GeminiOAuthSession.userInfoEndpoint) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              let email = json["email"] as? String else {
            return nil
        }
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Last reason project discovery failed (server ineligibility message or HTTP status), surfaced in the UI.
    private var lastDiscoveryError: String?

    public func discoverCloudCodeProject(accessToken: String) async -> String? {
        lastDiscoveryError = nil
        // Mirrors gemini-cli setup.ts: loadCodeAssist -> (currentTier? project) -> onboardUser(default allowed tier) -> poll LRO.
        let loadRes = await loadCodeAssist(accessToken: accessToken)
        if let loadRes, let projectId = GeminiOAuthProtocol.extractProjectId(from: loadRes) {
            return projectId
        }
        let tierId = Self.defaultOnboardTierId(from: loadRes)
        if let projectId = await onboardUser(accessToken: accessToken, tierId: tierId) {
            lastDiscoveryError = nil
            return projectId
        }
        if let loadRes, let reason = Self.ineligibleReason(from: loadRes) {
            lastDiscoveryError = reason
        }
        return await fetchGCPProjectFallback(accessToken: accessToken)
    }

    static func defaultOnboardTierId(from loadRes: [String: Any]?) -> String {
        if let tiers = loadRes?["allowedTiers"] as? [[String: Any]] {
            if let def = tiers.first(where: { ($0["isDefault"] as? Bool) == true }),
               let id = def["id"] as? String, !id.isEmpty {
                return id
            }
        }
        return "free-tier"
    }

    static func ineligibleReason(from loadRes: [String: Any]) -> String? {
        guard let tiers = loadRes["ineligibleTiers"] as? [[String: Any]], !tiers.isEmpty else { return nil }
        let parts = tiers.compactMap { t -> String? in
            var msg = (t["reasonMessage"] as? String) ?? (t["reasonCode"] as? String) ?? ""
            if let url = t["validationUrl"] as? String, !url.isEmpty { msg += " " + url }
            return msg.isEmpty ? nil : msg
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    private func recordHTTPFailure(_ step: String, data: Data?, resp: URLResponse?) {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        var body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        if let d = data, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let err = j["error"] as? [String: Any], let m = err["message"] as? String {
            body = m
        }
        lastDiscoveryError = "\(step) HTTP \(code): \(body.prefix(200))"
    }

    private func loadCodeAssist(accessToken: String) async -> [String: Any]? {
        var req = URLRequest(url: GeminiOAuthProtocol.loadCodeAssistURL())
        req.httpMethod = "POST"
        for (k, v) in GeminiOAuthProtocol.buildSetupHeaders(accessToken: accessToken) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let body: [String: Any] = ["metadata": GeminiOAuthProtocol.clientMetadata]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                recordHTTPFailure("loadCodeAssist", data: data, resp: resp)
                return nil
            }
            return json
        } catch {
            lastDiscoveryError = "loadCodeAssist: \(error.localizedDescription)"
            return nil
        }
    }

    private func onboardUser(accessToken: String, tierId: String) async -> String? {
        var req = URLRequest(url: GeminiOAuthProtocol.onboardUserURL())
        req.httpMethod = "POST"
        for (k, v) in GeminiOAuthProtocol.buildSetupHeaders(accessToken: accessToken) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        // Free tier uses a Google-managed project: do not send cloudaicompanionProject (server returns Precondition Failed).
        let body: [String: Any] = [
            "tierId": tierId,
            "metadata": GeminiOAuthProtocol.clientMetadata
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])

        let json: [String: Any]
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let parsed = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                recordHTTPFailure("onboardUser(\(tierId))", data: data, resp: resp)
                return nil
            }
            json = parsed
        } catch {
            lastDiscoveryError = "onboardUser: \(error.localizedDescription)"
            return nil
        }

        if (json["done"] as? Bool) == true {
            return GeminiOAuthProtocol.extractProjectId(from: json)
        }
        if let opName = json["name"] as? String, !opName.isEmpty {
            return await pollOperation(name: opName, accessToken: accessToken)
        }
        return GeminiOAuthProtocol.extractProjectId(from: json)
    }

    private func pollOperation(name: String, accessToken: String) async -> String? {
        guard let url = GeminiOAuthProtocol.operationURL(name: name) else { return nil }
        for _ in 0..<24 {
            if Task.isCancelled { return nil }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { return nil }

            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            for (k, v) in GeminiOAuthProtocol.buildSetupHeaders(accessToken: accessToken) {
                req.setValue(v, forHTTPHeaderField: k)
            }

            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                continue
            }
            if (json["done"] as? Bool) == true {
                return GeminiOAuthProtocol.extractProjectId(from: json)
            }
        }
        lastDiscoveryError = "onboardUser: operation did not finish in 120s"
        return nil
    }

    private func fetchGCPProjectFallback(accessToken: String) async -> String? {
        guard let url = URL(string: GeminiOAuthProtocol.cloudResourceManagerProjectsURL) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return nil
        }
        return GeminiOAuthProtocol.extractProjectId(from: json)
    }

    // MARK: - Models Discovery

    public func listModels(
        credentials: GeminiOAuthCredentials,
        forceRefresh: Bool = false
    ) async -> [GeminiOAuthModelOption] {
        let accountKey = credentials.email ?? credentials.gcpProjectId ?? "default"
        if !forceRefresh,
           let cached = modelsCache,
           cached.accountKey == accountKey,
           Date().timeIntervalSince(cached.fetchedAt) < modelsTTL {
            return cached.models
        }

        let activeCreds = (try? await ensureFreshCredentials(credentials)) ?? credentials
        var comps = URLComponents(string: GeminiOAuthProtocol.modelsListURL)!
        comps.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
        if let url = comps.url {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("Bearer \(activeCreds.accessToken)", forHTTPHeaderField: "Authorization")
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data, options: []) {
                let parsed = GeminiOAuthProtocol.parseModelsList(from: json)
                if !parsed.isEmpty {
                    modelsCache = (accountKey, parsed, Date())
                    return parsed
                }
            }
        }

        let fallback = GeminiOAuthModelOption.defaultModels
        modelsCache = (accountKey, fallback, Date())
        return fallback
    }

    // MARK: - Cloud Code Assist SSE Streaming (`streamGenerateContent?alt=sse`)

    public func streamChat(
        credentials: GeminiOAuthCredentials,
        modelId: String,
        sessionId: String,
        history: [GeminiOAuthHistoryTurn],
        prompt: String,
        attachments: [MobileOutboundAttachment] = [],
        onUpdate: @escaping @Sendable (GeminiOAuthStreamUpdate) async -> Void
    ) async throws -> GeminiOAuthStreamUpdate {
        var activeCreds = try await ensureFreshCredentials(credentials)
        if (activeCreds.gcpProjectId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let discovered = await discoverCloudCodeProject(accessToken: activeCreds.accessToken) {
                activeCreds.gcpProjectId = discovered
                if let handler = refreshedCredentialsHandler {
                    await handler(activeCreds)
                }
            }
        }
        guard let projectId = activeCreds.gcpProjectId,
              !projectId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let base = String(localized: "GeminiOAuth.Error.MissingProject", defaultValue: "Could not discover a Google Cloud Code Assist project for this account. Please re-sign in or check account eligibility.")
            throw GeminiOAuthClientError.missingProject(
                lastDiscoveryError.map { "\($0) — \(base)" } ?? base
            )
        }

        let chosenModel = modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? GeminiOAuthModelOption.defaultModelId
            : modelId

        return try await executeStreamWith401Retry(
            credentials: activeCreds,
            projectId: projectId,
            modelId: chosenModel,
            sessionId: sessionId,
            history: history,
            prompt: prompt,
            attachments: attachments,
            allowRefreshRetry: true,
            onUpdate: onUpdate
        )
    }

    private func executeStreamWith401Retry(
        credentials: GeminiOAuthCredentials,
        projectId: String,
        modelId: String,
        sessionId: String,
        history: [GeminiOAuthHistoryTurn],
        prompt: String,
        attachments: [MobileOutboundAttachment],
        allowRefreshRetry: Bool,
        onUpdate: @escaping @Sendable (GeminiOAuthStreamUpdate) async -> Void
    ) async throws -> GeminiOAuthStreamUpdate {
        try Task.checkCancellation()

        var req = URLRequest(url: GeminiOAuthProtocol.streamGenerateURL())
        req.httpMethod = "POST"
        for (k, v) in GeminiOAuthProtocol.buildCloudCodeHeaders(
            accessToken: credentials.accessToken,
            modelId: modelId
        ) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let body = GeminiOAuthProtocol.buildCloudCodeStreamBody(
            modelId: modelId,
            projectId: projectId,
            sessionId: sessionId,
            history: history,
            prompt: prompt,
            attachments: attachments
        )
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: req)
        } catch is CancellationError {
            throw GeminiOAuthClientError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw GeminiOAuthClientError.cancelled
        } catch {
            throw GeminiOAuthClientError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw GeminiOAuthClientError.network("Invalid HTTP response from Cloud Code Assist")
        }

        if !(200...299).contains(http.statusCode) {
            var errText = ""
            do {
                for try await line in bytes.lines {
                    errText += line + "\n"
                    if errText.utf8.count > 4096 { break }
                }
            } catch {
                // ignore partial drain error
            }

            if http.statusCode == 401 && allowRefreshRetry && credentials.canRefresh {
                let refreshed = try await ensureFreshCredentials(credentials, forceRefresh: true)
                return try await executeStreamWith401Retry(
                    credentials: refreshed,
                    projectId: projectId,
                    modelId: modelId,
                    sessionId: sessionId,
                    history: history,
                    prompt: prompt,
                    attachments: attachments,
                    allowRefreshRetry: false,
                    onUpdate: onUpdate
                )
            }

            let friendly = GeminiOAuthProtocol.humanFriendlyError(
                statusCode: http.statusCode,
                body: errText,
                retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After")
            )
            if http.statusCode == 401 {
                throw GeminiOAuthClientError.unauthorized(friendly)
            }
            if http.statusCode == 429 || errText.lowercased().contains("resource_exhausted") {
                throw GeminiOAuthClientError.rateLimited(friendly)
            }
            throw GeminiOAuthClientError.httpError(http.statusCode, friendly)
        }

        let accumulator = GeminiOAuthStreamAccumulator()
        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                let events = GeminiOAuthProtocol.parseSSELine(line)
                if accumulator.ingest(events) {
                    await onUpdate(accumulator.makeSnapshot(done: false))
                }
            }
        } catch is CancellationError {
            throw GeminiOAuthClientError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw GeminiOAuthClientError.cancelled
        } catch {
            if !accumulator.text.isEmpty || !accumulator.media.isEmpty {
                let partial = accumulator.makeSnapshot(done: true)
                await onUpdate(partial)
                return partial
            }
            throw GeminiOAuthClientError.network(error.localizedDescription)
        }

        let finalSnap = accumulator.makeSnapshot(done: true)
        await onUpdate(finalSnap)
        return finalSnap
    }
}
