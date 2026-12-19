import Foundation

/// Single HTTP cookie captured from `app.hark.com` for direct iOS API requests.
/// Never log `value` or serialize into diagnostics.
public struct HarkDirectCookie: Codable, Equatable, Sendable {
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

/// Hark session credentials stored exclusively in iOS Keychain.
public struct HarkDirectCredentials: Codable, Equatable, Sendable {
    public var cookies: [HarkDirectCookie]
    public var handle: String?
    public var displayName: String?
    public var userId: String?
    public var savedAt: Double

    public init(
        cookies: [HarkDirectCookie],
        handle: String? = nil,
        displayName: String? = nil,
        userId: String? = nil,
        savedAt: Double = Date().timeIntervalSince1970
    ) {
        self.cookies = cookies
        self.handle = handle
        self.displayName = displayName
        self.userId = userId
        self.savedAt = savedAt
    }

    public func activeCookies(at now: Date = Date()) -> [HarkDirectCookie] {
        cookies.filter { !$0.name.isEmpty && !$0.value.isEmpty && !$0.isExpired(at: now) }
    }

    public var hasSessionCookie: Bool {
        activeCookies().contains { HarkDirectAuth.looksLikeSessionCookie($0.name) }
    }

    /// Formats active Hark cookies into a standard HTTP `Cookie` request header.
    public func cookieHeaderValue(at now: Date = Date()) -> String {
        var seen = Set<String>()
        var pairs: [String] = []
        // Prefer more specific host cookies (e.g. app.hark.com) over parent domain duplicates.
        let ordered = activeCookies(at: now).sorted { a, b in
            a.domain.count > b.domain.count
        }
        for cookie in ordered {
            guard seen.insert(cookie.name).inserted else { continue }
            pairs.append("\(cookie.name)=\(cookie.value)")
        }
        return pairs.joined(separator: "; ")
    }
}

/// Constants and cookie classification rules mirrored from desktop `src/main/hark/harkClient.ts`.
public enum HarkDirectAuth {
    public static let origin = "https://app.hark.com"
    public static let apiBase = "https://app.hark.com/api"
    public static let loginURL = URL(string: "https://app.hark.com/login")!
    public static let clientVersion = "0.1.21"
    public static let preferDirectDefaultsKey = "botloft.ios.hark.preferDirect"

    /// Matches `hark.com` and any subdomain such as `app.hark.com`.
    public static func isHarkCookieDomain(_ domain: String) -> Bool {
        let trimmed = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
        return host == "hark.com" || host.hasSuffix(".hark.com")
    }

    /// Cookie names that indicate a signed-in Hark better-auth session.
    /// Mirrors `looksLikeSessionCookie` in `src/main/hark/harkClient.ts`.
    public static func looksLikeSessionCookie(_ name: String) -> Bool {
        if name == "__Secure-hark.state" || name == "__Secure-hark.region_flow" {
            return false
        }
        if name.hasPrefix("__Secure-hark.") {
            return true
        }
        let lower = name.lowercased()
        if lower.hasPrefix("better-auth.session")
            || lower.hasPrefix("__secure-better-auth.session")
            || lower.hasPrefix("__host-better-auth.session") {
            return true
        }
        if lower.contains("hark") && lower.contains("session")
            && !lower.contains("state") && !lower.contains("region") {
            return true
        }
        return false
    }

    /// Converts `WKHTTPCookieStore` cookies into Keychain-ready `HarkDirectCredentials`
    /// if a valid Hark session cookie is present.
    public static func extractCredentials(
        from httpCookies: [HTTPCookie],
        handle: String? = nil,
        displayName: String? = nil,
        userId: String? = nil,
        now: Date = Date()
    ) -> HarkDirectCredentials? {
        let harkCookies: [HarkDirectCookie] = httpCookies.compactMap { cookie in
            guard isHarkCookieDomain(cookie.domain) else { return nil }
            if let exp = cookie.expiresDate, exp <= now { return nil }
            let trimmedName = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty, !cookie.value.isEmpty else { return nil }
            return HarkDirectCookie(
                name: trimmedName,
                value: cookie.value,
                domain: cookie.domain,
                path: cookie.path.isEmpty ? "/" : cookie.path,
                expiresAt: cookie.expiresDate?.timeIntervalSince1970
            )
        }
        let creds = HarkDirectCredentials(
            cookies: harkCookies,
            handle: handle,
            displayName: displayName,
            userId: userId,
            savedAt: now.timeIntervalSince1970
        )
        return creds.hasSessionCookie ? creds : nil
    }
}
