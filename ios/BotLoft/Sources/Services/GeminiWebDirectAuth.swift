import CryptoKit
import Foundation

/// Single Google HTTP cookie captured from `gemini.google.com` / `google.com`
/// for direct iOS Gemini Web requests. Never log `value` or include in diagnostics.
public struct GeminiWebDirectCookie: Codable, Equatable, Sendable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let expiresAt: Double?

    public init(name: String, value: String, domain: String, path: String = "/", expiresAt: Double? = nil) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresAt = expiresAt
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now.timeIntervalSince1970
    }
}

/// Gemini Web credentials stored exclusively in iOS Keychain.
public struct GeminiWebDirectCredentials: Codable, Equatable, Sendable {
    public var cookies: [GeminiWebDirectCookie]
    public var authUser: String
    public var email: String?
    public var displayName: String?
    public var planDisplayName: String?
    public var savedAt: Double

    public init(
        cookies: [GeminiWebDirectCookie],
        authUser: String = "0",
        email: String? = nil,
        displayName: String? = nil,
        planDisplayName: String? = nil,
        savedAt: Double = Date().timeIntervalSince1970
    ) {
        self.cookies = cookies
        self.authUser = authUser
        self.email = email
        self.displayName = displayName
        self.planDisplayName = planDisplayName
        self.savedAt = savedAt
    }

    public func activeCookies(at now: Date = Date()) -> [GeminiWebDirectCookie] {
        cookies.filter { !$0.name.isEmpty && !$0.value.isEmpty && !$0.isExpired(at: now) }
    }

    public var hasSigningCookie: Bool {
        activeCookies().contains { GeminiWebDirectAuth.isSigningCookie($0.name) }
    }

    public var hasSessionCookie: Bool {
        activeCookies().contains { GeminiWebDirectAuth.isSessionCookie($0.name) }
    }

    /// Formats active cookies for the given host into a standard HTTP `Cookie` header.
    public func cookieHeaderValue(forHost host: String = "gemini.google.com", at now: Date = Date()) -> String {
        let normalizedHost = host.lowercased()
        let matching = activeCookies(at: now).filter { cookie in
            GeminiWebDirectAuth.cookieDomainMatches(cookie.domain, host: normalizedHost)
        }
        // Prefer more specific host cookies (e.g. gemini.google.com) over parent .google.com duplicates.
        let ordered = matching.sorted { a, b in
            a.domain.count > b.domain.count
        }
        var seen = Set<String>()
        var pairs: [String] = []
        for cookie in ordered {
            guard seen.insert(cookie.name).inserted else { continue }
            pairs.append("\(cookie.name)=\(cookie.value)")
        }
        return pairs.joined(separator: "; ")
    }
}

/// Result of one accounts.google.com/RotateCookies attempt.
public enum GeminiWebRotateOutcome: Equatable, Sendable {
    /// Google issued new short-lived cookies.
    case rotated([GeminiWebDirectCookie])
    /// The request succeeded and the current cookies stay valid.
    case unchanged
    /// Google rejected the sign-in cookies (HTTP 401 / 403).
    case authFailed
    /// HTTP 429: rotation pauses for an hour.
    case rateLimited
    case transientError(String)
    /// Not due yet, paused, or no rotatable sign-in.
    case skipped
}

/// Cookie domain filter and Google `SAPISIDHASH` signer mirrored from
/// desktop `src/main/googleFirstPartyAuth.ts` and `src/main/gemini-web/geminiWebProtocol.ts`.
public enum GeminiWebDirectAuth {
    public static let origin = "https://gemini.google.com"
    public static let appURL = URL(string: "https://gemini.google.com/app")!
    public static let preferDirectDefaultsKey = "botloft.ios.geminiWeb.preferDirect"
    public static let selectedModelIdDefaultsKey = "botloft.ios.geminiWeb.selectedModelId"

    /// Standard iOS Safari UA for Google OAuth inside `WKWebView`.
    public static let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Fallback desktop Firefox UA matching desktop `googleOAuthUaGuard.ts` if Google blocks mobile WKWebView OAuth.
    public static let firefoxCompatUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:136.0) Gecko/20100101 Firefox/136.0"

    private static let allowedCookieDomains: [String] = [
        "gemini.google.com",
        "google.com",
        "accounts.google.com",
        "www.google.com",
        "content-push.googleapis.com",
        "push.clients6.google.com",
        "googleusercontent.com"
    ]

    private static let signingCookieNames: Set<String> = [
        "SAPISID",
        "__Secure-3PAPISID",
        "__Secure-1PAPISID"
    ]

    private static let sessionCookieNames: Set<String> = [
        "SID",
        "__Secure-1PSID",
        "__Secure-3PSID",
        "SSID",
        "HSID"
    ]

    /// Strict domain allowlist so only Google / Gemini cookies are captured into Keychain.
    public static func isGeminiWebCookieDomain(_ domain: String) -> Bool {
        let trimmed = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
        guard !host.isEmpty else { return false }
        return allowedCookieDomains.contains { allowed in
            host == allowed || host.hasSuffix(".\(allowed)")
        }
    }

    public static func cookieDomainMatches(_ cookieDomain: String, host: String) -> Bool {
        let trimmed = cookieDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let domain = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
        let normalizedHost = host.lowercased()
        guard !domain.isEmpty else { return false }
        return normalizedHost == domain || normalizedHost.hasSuffix(".\(domain)")
    }

    public static func isSigningCookie(_ name: String) -> Bool {
        signingCookieNames.contains(name)
    }

    public static func isSessionCookie(_ name: String) -> Bool {
        sessionCookieNames.contains(name)
    }

    /// Parses a numeric Google `authuser` index (`0`..`99`) from a URL (`/u/<n>/...` or `?authuser=<n>`).
    public static func authUserFromURL(_ url: URL?) -> String? {
        guard let url else { return nil }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let raw = comps.queryItems?.first(where: { $0.name.lowercased() == "authuser" })?.value,
           let parsed = parseAuthUser(raw) {
            return parsed
        }
        let path = url.path
        if let range = path.range(of: #"/u/(\d{1,2})(?:/|$)"#, options: .regularExpression) {
            let segment = String(path[range])
            let digits = segment.filter(\.isNumber)
            return parseAuthUser(digits)
        }
        return nil
    }

    public static func parseAuthUser(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2, trimmed.allSatisfy(\.isNumber) else { return nil }
        return trimmed
    }

    /// Builds `SAPISIDHASH` / `SAPISID1PHASH` / `SAPISID3PHASH` header using SHA-1,
    /// matching desktop `buildSapisidAuthHeader` in `src/main/googleFirstPartyAuth.ts`.
    public static func buildSapisidAuthHeader(
        cookies: [GeminiWebDirectCookie],
        origin: String = GeminiWebDirectAuth.origin,
        nowSec: Int? = nil
    ) -> String? {
        let map: [String: String] = {
            var dict: [String: String] = [:]
            for c in cookies.sorted(by: { $0.domain.count > $1.domain.count }) where !c.value.isEmpty {
                if dict[c.name] == nil { dict[c.name] = c.value }
            }
            return dict
        }()

        let ts = nowSec ?? Int(Date().timeIntervalSince1970)
        let sapisid = map["SAPISID"] ?? map["__Secure-3PAPISID"] ?? map["__Secure-1PAPISID"]
        let p1 = map["__Secure-1PAPISID"]
        let p3 = map["__Secure-3PAPISID"]

        var parts: [String] = []
        if let sapisid {
            parts.append("SAPISIDHASH \(ts)_\(sha1Hex("\(ts) \(sapisid) \(origin)"))")
        }
        if let p1 {
            parts.append("SAPISID1PHASH \(ts)_\(sha1Hex("\(ts) \(p1) \(origin)"))")
        }
        if let p3 {
            parts.append("SAPISID3PHASH \(ts)_\(sha1Hex("\(ts) \(p3) \(origin)"))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Converts `WKHTTPCookieStore` cookies into Keychain-ready `GeminiWebDirectCredentials`
    /// when a valid Google signing cookie is present.
    public static func extractCredentials(
        from httpCookies: [HTTPCookie],
        authUser: String? = nil,
        email: String? = nil,
        displayName: String? = nil,
        planDisplayName: String? = nil,
        now: Date = Date()
    ) -> GeminiWebDirectCredentials? {
        let filtered: [GeminiWebDirectCookie] = httpCookies.compactMap { cookie in
            guard isGeminiWebCookieDomain(cookie.domain) else { return nil }
            if let exp = cookie.expiresDate, exp <= now { return nil }
            let trimmedName = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty, !cookie.value.isEmpty else { return nil }
            return GeminiWebDirectCookie(
                name: trimmedName,
                value: cookie.value,
                domain: cookie.domain,
                path: cookie.path.isEmpty ? "/" : cookie.path,
                expiresAt: cookie.expiresDate?.timeIntervalSince1970
            )
        }
        let creds = GeminiWebDirectCredentials(
            cookies: filtered,
            authUser: parseAuthUser(authUser) ?? "0",
            email: email,
            displayName: displayName,
            planDisplayName: planDisplayName,
            savedAt: now.timeIntervalSince1970
        )
        return creds.hasSigningCookie ? creds : nil
    }

    // MARK: - Cookie Rotation
    //
    // Adapted from ldjx7/multi-agent-account-manager (src-tauri/src/protocol_gemini.rs),
    // Apache-2.0: Google replaces the short-lived __Secure-1PSIDTS cookie through
    // accounts.google.com/RotateCookies, and a session that never rotates it signs out early.

    public static let rotateCookiesURL = URL(string: "https://accounts.google.com/RotateCookies")!
    /// Minimum time between two rotation attempts for one sign-in.
    public static let rotateIntervalSeconds: TimeInterval = 480
    /// How long rotation stays paused after Google answers HTTP 429.
    public static let rotateRateLimitBackoffSeconds: TimeInterval = 3600

    public static func isRotatingCookie(_ name: String) -> Bool {
        name == "__Secure-1PSIDTS" || name == "__Secure-3PSIDTS"
    }

    /// Identifies one Google sign-in without keeping its cookie value: a hash of __Secure-1PSID.
    public static func rotationSessionKey(for credentials: GeminiWebDirectCredentials) -> String? {
        guard let psid = credentials.activeCookies().first(where: { $0.name == "__Secure-1PSID" })?.value,
              !psid.isEmpty else { return nil }
        return SHA256.hash(data: Data(psid.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads the outcome of a RotateCookies response from its status and Set-Cookie headers.
    public static func rotateOutcome(
        statusCode: Int,
        headerFields: [AnyHashable: Any],
        url: URL = GeminiWebDirectAuth.rotateCookiesURL
    ) -> GeminiWebRotateOutcome {
        if statusCode == 401 || statusCode == 403 { return .authFailed }
        if statusCode == 429 { return .rateLimited }
        guard (200...299).contains(statusCode) else {
            return .transientError("RotateCookies HTTP \(statusCode)")
        }
        var fields: [String: String] = [:]
        for (key, value) in headerFields {
            if let name = key as? String, let text = value as? String {
                fields[name] = text
            }
        }
        let rotated = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            .filter { isRotatingCookie($0.name) && !$0.value.isEmpty }
            .map { cookie in
                GeminiWebDirectCookie(
                    name: cookie.name,
                    value: cookie.value,
                    domain: cookie.domain,
                    path: cookie.path.isEmpty ? "/" : cookie.path,
                    expiresAt: cookie.expiresDate?.timeIntervalSince1970
                )
            }
        return rotated.isEmpty ? .unchanged : .rotated(rotated)
    }

    /// Returns the credentials with each rotated cookie replacing the stored one of that name.
    public static func applyingRotatedCookies(
        _ rotated: [GeminiWebDirectCookie],
        to credentials: GeminiWebDirectCredentials
    ) -> GeminiWebDirectCredentials {
        var updated = credentials
        for cookie in rotated where isRotatingCookie(cookie.name) && !cookie.value.isEmpty {
            updated.cookies.removeAll { $0.name == cookie.name }
            updated.cookies.append(cookie)
        }
        return updated
    }

    private static func sha1Hex(_ input: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
