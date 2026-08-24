import AppKit
import Combine

final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard

    @Published var apiKey: String {
        didSet { KeychainStore.set(apiKey, account: "api-key") }
    }
    @Published var model: String {
        didSet { defaults.set(model, forKey: "model") }
    }
    @Published var baseURL: String {
        didSet { defaults.set(baseURL, forKey: "baseURL") }
    }
    @Published var language: String {
        didSet { defaults.set(language, forKey: "language") }
    }
    @Published var cleanupEnabled: Bool {
        didSet { defaults.set(cleanupEnabled, forKey: "cleanupEnabled") }
    }
    @Published var hotkeyRightOnly: Bool {
        didSet { defaults.set(hotkeyRightOnly, forKey: "hotkeyRightOnly") }
    }

    var hasAPIKey: Bool { !apiKey.isEmpty }

    init() {
        KeychainStore.migrateLegacyIfNeeded()
        apiKey = KeychainStore.get(account: "api-key") ?? ""
        model = defaults.string(forKey: "model") ?? "llama-3.3-70b-versatile"
        baseURL = defaults.string(forKey: "baseURL") ?? "https://api.groq.com/openai/v1"
        language = defaults.string(forKey: "language") ?? "ru"
        cleanupEnabled = defaults.object(forKey: "cleanupEnabled") as? Bool ?? true
        hotkeyRightOnly = defaults.object(forKey: "hotkeyRightOnly") as? Bool ?? true
    }
}

enum KeychainStore {
    private static let service = "ru.jcdesign.listentype.app"
    private static let legacyService = "com.listentype.app"

    /// Moves the API key from the pre-rename keychain service to the new one.
    static func migrateLegacyIfNeeded() {
        if (get(account: "api-key") ?? "").isEmpty,
           let legacyQuery = readRaw(service: legacyService, account: "api-key") {
            set(legacyQuery, account: "api-key")
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: legacyService,
                kSecAttrAccount as String: "api-key",
            ] as CFDictionary)
        }
    }

    private static func readRaw(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let data = Data(value.utf8)
        if value.isEmpty {
            SecItemDelete(query as CFDictionary)
            return
        }
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        } else {
            var add = query
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func get(account: String) -> String? {
        readRaw(service: service, account: account)
    }
}
