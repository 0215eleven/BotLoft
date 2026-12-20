import Foundation
import Security

/// Hardware-backed iOS Keychain storage for paired desktop credentials.
public enum KeychainStore {
    private static let service = "com.eleven0215.botloft.ios"
    /// Legacy Keychain service retained strictly for read-fallback and cleanup migration.
    private static let legacyService = "com.qybaihe.botark.ios"
    private static let pairedDesktopKey = "paired_desktop_info_v1"
    private static let legacyDirectHermesKey = "direct_hermes_credentials_v1"
    private static let harkDirectCredentialsKey = "direct_hark_credentials_v1"
    private static let geminiWebDirectCredentialsKey = "direct_gemini_web_credentials_v1"
    private static let geminiOAuthCredentialsKey = "direct_gemini_oauth_credentials_v1"
    private static let dotDirectCredentialsKey = "direct_dot_credentials_v1"
    private static let museDirectCredentialsKey = "direct_muse_credentials_v1"

    private static func simulatorFallbackUrl(forKey account: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BotArk/.sim-keychain", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(account).json")
    }

    public static func save<T: Encodable>(_ value: T, forKey account: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement {
            try? data.write(to: simulatorFallbackUrl(forKey: account), options: [.atomic, .completeFileProtection])
        }
        #else
        _ = status
        #endif
    }

    private static func loadData(forKey account: String, service serviceName: String) -> (OSStatus, Data?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, status == errSecSuccess ? result as? Data : nil)
    }

    public static func load<T: Decodable>(_ type: T.Type, forKey account: String) -> T? {
        let (status, primaryData) = loadData(forKey: account, service: service)
        if let data = primaryData {
            return try? JSONDecoder().decode(type, from: data)
        }
        if status == errSecItemNotFound {
            let (_, legacyData) = loadData(forKey: account, service: legacyService)
            if let data = legacyData {
                return try? JSONDecoder().decode(type, from: data)
            }
        }
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement,
           let data = try? Data(contentsOf: simulatorFallbackUrl(forKey: account)) {
            return try? JSONDecoder().decode(type, from: data)
        }
        #endif
        return nil
    }

    public static func delete(forKey account: String) {
        for serviceName in [service, legacyService] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(query as CFDictionary)
        }
        #if targetEnvironment(simulator)
        try? FileManager.default.removeItem(at: simulatorFallbackUrl(forKey: account))
        #endif
    }

    public static func savePairedDesktop(_ info: PairedDesktopInfo) {
        save(info, forKey: pairedDesktopKey)
    }

    public static func loadPairedDesktop() -> PairedDesktopInfo? {
        load(PairedDesktopInfo.self, forKey: pairedDesktopKey)
    }

    public static func clearPairedDesktop() {
        delete(forKey: pairedDesktopKey)
    }

    public static func clearLegacyDirectHermesCredentials() {
        delete(forKey: legacyDirectHermesKey)
    }

    public static func saveHarkDirectCredentials(_ credentials: HarkDirectCredentials) {
        save(credentials, forKey: harkDirectCredentialsKey)
    }

    public static func loadHarkDirectCredentials() -> HarkDirectCredentials? {
        load(HarkDirectCredentials.self, forKey: harkDirectCredentialsKey)
    }

    public static func clearHarkDirectCredentials() {
        delete(forKey: harkDirectCredentialsKey)
    }

    public static func saveGeminiWebDirectCredentials(_ credentials: GeminiWebDirectCredentials) {
        save(credentials, forKey: geminiWebDirectCredentialsKey)
    }

    public static func loadGeminiWebDirectCredentials() -> GeminiWebDirectCredentials? {
        load(GeminiWebDirectCredentials.self, forKey: geminiWebDirectCredentialsKey)
    }

    public static func clearGeminiWebDirectCredentials() {
        delete(forKey: geminiWebDirectCredentialsKey)
    }

    public static func saveGeminiOAuthCredentials(_ credentials: GeminiOAuthCredentials) {
        save(credentials, forKey: geminiOAuthCredentialsKey)
    }

    public static func loadGeminiOAuthCredentials() -> GeminiOAuthCredentials? {
        load(GeminiOAuthCredentials.self, forKey: geminiOAuthCredentialsKey)
    }

    public static func clearGeminiOAuthCredentials() {
        delete(forKey: geminiOAuthCredentialsKey)
    }

    public static func saveDotDirectCredentials(_ credentials: DotDirectCredentials) {
        save(credentials, forKey: dotDirectCredentialsKey)
    }

    public static func loadDotDirectCredentials() -> DotDirectCredentials? {
        load(DotDirectCredentials.self, forKey: dotDirectCredentialsKey)
    }

    public static func clearDotDirectCredentials() {
        delete(forKey: dotDirectCredentialsKey)
    }

    public static func saveMuseDirectCredentials(_ credentials: MuseDirectCredentials) {
        save(credentials, forKey: museDirectCredentialsKey)
    }

    public static func loadMuseDirectCredentials() -> MuseDirectCredentials? {
        load(MuseDirectCredentials.self, forKey: museDirectCredentialsKey)
    }

    public static func clearMuseDirectCredentials() {
        delete(forKey: museDirectCredentialsKey)
    }
}
