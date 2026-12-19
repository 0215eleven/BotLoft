import Foundation

/// A single domain-filtered HTTP cookie captured for direct Meta Muse requests.
/// Stored exclusively in iOS Keychain; never logged or printed.
public struct MuseDirectCookie: Codable, Equatable, Sendable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let isSecure: Bool
    public let expiresAt: TimeInterval?

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        isSecure: Bool = true,
        expiresAt: TimeInterval? = nil
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.isSecure = isSecure
        self.expiresAt = expiresAt
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now.timeIntervalSince1970
    }

    /// RFC 6265 host-matching check so cookies are only sent to hosts they belong to.
    public func matchesHost(_ host: String) -> Bool {
        let h = host.lowercased()
        let d = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard !d.isEmpty else { return false }
        if domain.hasPrefix(".") {
            return h == d || h.hasSuffix(".\(d)")
        }
        return h == d || h.hasSuffix(".\(d)")
    }
}

/// Persisted credentials for direct iOS → Meta Muse control plane + Noise gateway communication.
/// Stored strictly in iOS Keychain; never printed or logged.
public struct MuseDirectCredentials: Codable, Equatable, Sendable {
    public let cookies: [MuseDirectCookie]
    public let viewerId: String?
    public let displayName: String?
    public let savedAt: TimeInterval

    public init(
        cookies: [MuseDirectCookie],
        viewerId: String? = nil,
        displayName: String? = nil,
        savedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.cookies = cookies
        self.viewerId = viewerId
        self.displayName = displayName
        self.savedAt = savedAt
    }

    public var hasHatchSession: Bool {
        MuseDirectAuth.hasNonEmptyHatchSession(cookies)
    }

    public func cookieHeaderValue(forHost host: String = "muse.ai", at now: Date = Date()) -> String {
        var byName: [String: MuseDirectCookie] = [:]
        for c in cookies where !c.isExpired(at: now) && c.matchesHost(host) {
            if let existing = byName[c.name] {
                if c.domain.count >= existing.domain.count {
                    byName[c.name] = c
                }
            } else {
                byName[c.name] = c
            }
        }
        return byName.values
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }
}

/// Constants and strict domain-filtering helpers for Meta Muse direct auth.
public enum MuseDirectAuth {
    public static let origin = "https://muse.ai"
    public static let loginURL = URL(string: "https://muse.ai/")!
    public static let noiseGatewayURL = "wss://hatch.metaaivm.com/v1/noise"
    public static let preferDirectDefaultsKey = "botloft.preferDirectMuse"

    /// Standard iOS Safari UA (strips WKWebView markers to avoid Google OAuth `disallowed_useragent`).
    public static let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Mobile/15E148 Safari/604.1"

    /// Compatibility Firefox UA fallback if Google OAuth still flags an embedded webview.
    public static let firefoxCompatUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14.7; rv:136.0) Gecko/20100101 Firefox/136.0"

    /// Strict allowlist of cookie domains captured from the Muse sign-in WebView.
    public static let allowedDomains: [String] = [
        "muse.ai",
        "meta.ai",
        "metaaivm.com"
    ]

    public static func isAllowedDomain(_ rawDomain: String) -> Bool {
        let clean = rawDomain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard !clean.isEmpty else { return false }
        for allowed in allowedDomains {
            if clean == allowed || clean.hasSuffix(".\(allowed)") {
                return true
            }
        }
        return false
    }

    public static func filterCookies(_ cookies: [HTTPCookie]) -> [MuseDirectCookie] {
        let now = Date()
        var out: [MuseDirectCookie] = []
        for cookie in cookies {
            guard isAllowedDomain(cookie.domain) else { continue }
            if let exp = cookie.expiresDate, exp <= now { continue }
            out.append(
                MuseDirectCookie(
                    name: cookie.name,
                    value: cookie.value,
                    domain: cookie.domain,
                    path: cookie.path,
                    isSecure: cookie.isSecure,
                    expiresAt: cookie.expiresDate?.timeIntervalSince1970
                )
            )
        }
        return out
    }

    public static func hasNonEmptyHatchSession(_ cookies: [MuseDirectCookie], at now: Date = Date()) -> Bool {
        cookies.contains { cookie in
            cookie.name == "hatch_sess"
                && !cookie.isExpired(at: now)
                && !cookie.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}
