import Foundation
import Security

enum MapsApp: String, CaseIterable, Identifiable {
    case apple = "Apple Haritalar"
    case google = "Google Haritalar"
    var id: String { rawValue }
}

enum MusicApp: String, CaseIterable, Identifiable {
    case spotify = "Spotify"
    case apple = "Apple Music"
    case youtube = "YouTube"
    var id: String { rawValue }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let store = UserDefaults.standard

    @Published var userName: String { didSet { store.set(userName, forKey: "userName") } }
    @Published var model: String { didSet { store.set(model, forKey: "model") } }
    @Published var voiceID: String { didSet { store.set(voiceID, forKey: "voiceID") } }
    @Published var keepListening: Bool { didSet { store.set(keepListening, forKey: "keepListening") } }
    @Published var naturalVoice: Bool { didSet { store.set(naturalVoice, forKey: "naturalVoice") } }
    @Published var geminiVoice: String { didSet { store.set(geminiVoice, forKey: "geminiVoice") } }
    @Published var greet: Bool { didSet { store.set(greet, forKey: "greet") } }
    @Published var wakeWord: Bool { didSet { store.set(wakeWord, forKey: "wakeWord") } }
    @Published var maps: MapsApp { didSet { store.set(maps.rawValue, forKey: "maps") } }
    @Published var music: MusicApp { didSet { store.set(music.rawValue, forKey: "music") } }
    /// Jarvis'in çalıştırabileceği Kestirmeler (akıllı ev vb.). Listede olmayan çalıştırılamaz.
    @Published var shortcuts: [String] { didSet { store.set(shortcuts, forKey: "shortcuts") } }
    @Published private(set) var hasAPIKey: Bool

    static let defaultModel = "gemini-3.6-flash"

    private init() {
        userName = store.string(forKey: "userName") ?? ""
        model = store.string(forKey: "model") ?? Self.defaultModel
        voiceID = store.string(forKey: "voiceID") ?? ""
        keepListening = store.bool(forKey: "keepListening")
        naturalVoice = store.object(forKey: "naturalVoice") as? Bool ?? true
        geminiVoice = store.string(forKey: "geminiVoice") ?? "Charon"
        greet = store.object(forKey: "greet") as? Bool ?? true
        wakeWord = store.bool(forKey: "wakeWord")
        maps = MapsApp(rawValue: store.string(forKey: "maps") ?? "") ?? .apple
        music = MusicApp(rawValue: store.string(forKey: "music") ?? "") ?? .spotify
        shortcuts = store.stringArray(forKey: "shortcuts") ?? []
        hasAPIKey = Keychain.read(.geminiKey) != nil
    }

    var apiKey: String? { Keychain.read(.geminiKey) }

    /// Boş metin anahtarı siler. Başarılıysa true döner.
    func saveAPIKey(_ key: String) -> Bool {
        let ok = Keychain.write(key.trimmingCharacters(in: .whitespacesAndNewlines), to: .geminiKey)
        hasAPIKey = Keychain.read(.geminiKey) != nil
        return ok
    }
}

enum Keychain {
    enum Item: String {
        case geminiKey = "gemini-api-key"
        case pairingCode = "pc-pairing-code"
    }

    private static func query(_ item: Item) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "jarvis",
         kSecAttrAccount as String: item.rawValue]
    }

    static func read(_ item: Item) -> String? {
        var q = query(item)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, to item: Item) -> Bool {
        let deleted = SecItemDelete(query(item) as CFDictionary)
        if value.isEmpty { return deleted == errSecSuccess || deleted == errSecItemNotFound }
        var q = query(item)
        q[kSecValueData as String] = Data(value.utf8)
        // Kilit ekranında cevaplanan aramada da okunabilmeli.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
