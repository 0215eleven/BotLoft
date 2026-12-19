import Foundation

/// Single HTTP cookie captured from `chatgpt.com` / `openai.com` for ChatGPT Dot direct session bootstrap.
/// Never log `value` or include in diagnostics.
public struct DotDirectCookie: Codable, Equatable, Sendable {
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

/// Decoded non-secret claims extracted from a ChatGPT OAuth/session JWT.
public struct DotDecodedJWT: Equatable, Sendable {
    public let chatgptAccountId: String?
    public let chatgptUserId: String?
    public let planType: String?
    public let email: String?
    public let displayName: String?
    public let expiresAtMs: Double?

    public init(
        chatgptAccountId: String? = nil,
        chatgptUserId: String? = nil,
        planType: String? = nil,
        email: String? = nil,
        displayName: String? = nil,
        expiresAtMs: Double? = nil
    ) {
        self.chatgptAccountId = chatgptAccountId
        self.chatgptUserId = chatgptUserId
        self.planType = planType
        self.email = email
        self.displayName = displayName
        self.expiresAtMs = expiresAtMs
    }
}

/// ChatGPT Dot direct credentials stored exclusively in iOS Keychain.
/// Never log `accessToken` or cookie values.
public struct DotDirectCredentials: Codable, Equatable, Sendable {
    public var accessToken: String
    public var cookies: [DotDirectCookie]
    public var deviceId: String
    public var chatgptAccountId: String?
    public var chatgptUserId: String?
    public var email: String?
    public var displayName: String?
    public var planType: String?
    public var expiresAtMs: Double?
    public var savedAt: Double

    public init(
        accessToken: String,
        cookies: [DotDirectCookie] = [],
        deviceId: String = UUID().uuidString.lowercased(),
        chatgptAccountId: String? = nil,
        chatgptUserId: String? = nil,
        email: String? = nil,
        displayName: String? = nil,
        planType: String? = nil,
        expiresAtMs: Double? = nil,
        savedAt: Double = Date().timeIntervalSince1970
    ) {
        self.accessToken = accessToken
        self.cookies = cookies
        self.deviceId = deviceId
        self.chatgptAccountId = chatgptAccountId
        self.chatgptUserId = chatgptUserId
        self.email = email
        self.displayName = displayName
        self.planType = planType
        self.expiresAtMs = expiresAtMs
        self.savedAt = savedAt
    }

    public var hasAccessToken: Bool {
        !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func isAccessTokenExpired(at now: Date = Date(), skewSeconds: TimeInterval = 60) -> Bool {
        guard let expiresAtMs, expiresAtMs > 0 else { return false }
        return (expiresAtMs / 1000.0) <= (now.timeIntervalSince1970 + skewSeconds)
    }

    public func activeCookies(at now: Date = Date()) -> [DotDirectCookie] {
        cookies.filter { !$0.name.isEmpty && !$0.value.isEmpty && !$0.isExpired(at: now) }
    }

    public func cookieHeaderValue(forHost host: String = "chatgpt.com", at now: Date = Date()) -> String {
        let normalizedHost = host.lowercased()
        let matching = activeCookies(at: now).filter { cookie in
            DotDirectAuth.cookieDomainMatches(cookie.domain, host: normalizedHost)
        }
        let ordered = matching.sorted { $0.domain.count > $1.domain.count }
        var seen = Set<String>()
        var pairs: [String] = []
        for cookie in ordered {
            guard seen.insert(cookie.name).inserted else { continue }
            pairs.append("\(cookie.name)=\(cookie.value)")
        }
        return pairs.joined(separator: "; ")
    }
}

/// Cookie domain filter and JWT helper mirrored from desktop `src/main/dot/dotAuth.ts` and `dotLogin.ts`.
public enum DotDirectAuth {
    public static let origin = "https://chatgpt.com"
    public static let loginURL = URL(string: "https://chatgpt.com/dots")!
    public static let sessionURL = URL(string: "https://chatgpt.com/api/auth/session")!
    public static let preferDirectDefaultsKey = "botloft.ios.dot.preferDirect"
    public static let selectedModelIdDefaultsKey = "botloft.ios.dot.selectedModelId"

    public static let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    public static let firefoxCompatUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:136.0) Gecko/20100101 Firefox/136.0"

    private static let allowedCookieDomains: [String] = [
        "chatgpt.com",
        "openai.com",
        "auth.openai.com"
    ]

    /// Strict domain allowlist so only ChatGPT / OpenAI cookies are captured into Keychain.
    public static func isDotCookieDomain(_ domain: String) -> Bool {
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

    public static func extractCookies(from httpCookies: [HTTPCookie], now: Date = Date()) -> [DotDirectCookie] {
        httpCookies.compactMap { cookie in
            guard isDotCookieDomain(cookie.domain) else { return nil }
            if let exp = cookie.expiresDate, exp <= now { return nil }
            let trimmedName = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty, !cookie.value.isEmpty else { return nil }
            return DotDirectCookie(
                name: trimmedName,
                value: cookie.value,
                domain: cookie.domain,
                path: cookie.path.isEmpty ? "/" : cookie.path,
                expiresAt: cookie.expiresDate?.timeIntervalSince1970
            )
        }
    }

    /// Decodes a ChatGPT JWT payload (`base64url`) without verifying signature (for account metadata & exp only).
    public static func decodeChatGptJWT(_ token: String) -> DotDecodedJWT {
        let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count >= 2 else { return DotDecodedJWT() }
        let payloadPart = String(parts[1])
        guard let data = decodeBase64URL(payloadPart),
              let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return DotDecodedJWT()
        }

        let authClaim = json["https://api.openai.com/auth"] as? [String: Any] ?? [:]
        let profileClaim = json["https://api.openai.com/profile"] as? [String: Any] ?? [:]

        let chatgptAccountId = nonEmptyString(authClaim["chatgpt_account_id"])
        let chatgptUserId = nonEmptyString(authClaim["chatgpt_user_id"]) ?? nonEmptyString(authClaim["user_id"])
        let planType = nonEmptyString(authClaim["chatgpt_plan_type"])
        let email = nonEmptyString(profileClaim["email"])
        let displayName = nonEmptyString(profileClaim["name"]) ?? email?.split(separator: "@").first.map(String.init)

        var expiresAtMs: Double?
        if let exp = (json["exp"] as? NSNumber)?.doubleValue, exp > 0 {
            expiresAtMs = exp * 1000.0
        }

        return DotDecodedJWT(
            chatgptAccountId: chatgptAccountId,
            chatgptUserId: chatgptUserId,
            planType: planType,
            email: email,
            displayName: displayName,
            expiresAtMs: expiresAtMs
        )
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
