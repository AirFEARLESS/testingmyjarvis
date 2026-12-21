import CryptoKit
import Foundation
import UserNotifications

/// Bilgisayarla ortak koddan kanal adını ve şifreleme anahtarını üretir (pc/core.py ile aynı).
struct Pairing {
    let topic: String
    private let key: SymmetricKey

    init?(code: String) {
        var base64 = code.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let seed = Data(base64Encoded: base64), seed.count == 32 else { return nil }
        topic = "jarvis-" + SHA256.hash(data: Data("topic".utf8) + seed)
            .map { String(format: "%02x", $0) }.joined().prefix(32)
        key = SymmetricKey(data: SHA256.hash(data: Data("key".utf8) + seed))
    }

    func open(_ text: String) -> JSON? {
        guard let data = Data(base64Encoded: text),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key) else { return nil }
        return (try? JSONSerialization.jsonObject(with: plain)) as? JSON
    }

    func seal(_ json: JSON) -> String? {
        guard let plain = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? AES.GCM.seal(plain, using: key).combined?.base64EncodedString()
    }
}

/// Bilgisayarın gönderdiği uyarıları ntfy.sh üzerinden dinler. İçerik uçtan uca şifrelidir.
@MainActor
final class PCLink: ObservableObject {
    static let shared = PCLink()

    @Published private(set) var isPaired: Bool
    @Published private(set) var status = "Kapalı"
    @Published var enabled: Bool {
        didSet {
            store.set(enabled, forKey: "pcEnabled")
            restart()
        }
    }

    private static let maxAge: TimeInterval = 180
    private let store = UserDefaults.standard
    private var pairing: Pairing?
    private var loop: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?

    private init() {
        pairing = Keychain.read(.pairingCode).flatMap { Pairing(code: $0) }
        isPaired = pairing != nil
        enabled = store.bool(forKey: "pcEnabled")
    }

    func startIfEnabled() {
        #if DEBUG
        // Yalnızca derleme sunucusundaki uçtan uca deneme için.
        if let code = ProcessInfo.processInfo.environment["JARVIS_KOD"] { _ = pair(code); Task { do { NSLog("DENEME YANIT %@", try await ask("merhaba bilgisayar")) } catch { NSLog("DENEME HATA %@", error.localizedDescription) } }; return }
        #endif
        restart()
    }

    func pair(_ code: String) -> Bool {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let new = Pairing(code: code), Keychain.write(code, to: .pairingCode) else { return false }
        pairing = new
        isPaired = true
        store.set(Int(Date().timeIntervalSince1970) - 60, forKey: "pcLastSeen")
        enabled = true
        // Bilgisayar "iPhone eşleşti" yazabilsin.
        Task { _ = try? await ping() }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        return true
    }

    func unpair() {
        _ = Keychain.write("", to: .pairingCode)
        pairing = nil
        isPaired = false
        enabled = false
    }

    /// Telefonun durumunu bilgisayara bildirir: caliyor, cevaplandi, reddedildi, sessiz.
    func report(_ state: String, for id: String) {
        guard let pairing,
              let body = pairing.seal(["tur": "durum", "id": id, "durum": state, "ts": Int(Date().timeIntervalSince1970)]),
              let url = URL(string: "https://ntfy.sh/\(pairing.topic)-durum") else { return }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        Task { _ = try? await URLSession.shared.data(for: request) }
    }

    // MARK: Telefondan bilgisayara

    func ping() async throws { _ = try await request(["tur": "yokla"], timeout: 15) }

    /// İsteği bilgisayardaki Jarvis'e yaptırır, yanıtını döndürür.
    func ask(_ text: String) async throws -> String {
        try await request(["tur": "komut", "mesaj": String(text.prefix(1000))], timeout: 60)
    }

    private func request(_ content: JSON, timeout: Double) async throws -> String {
        guard let pairing else { throw JarvisError("Bilgisayar eşleştirilmemiş. PC'deki karekodu okut.") }
        let id = UUID().uuidString
        let now = Int(Date().timeIntervalSince1970)
        var payload = content
        payload["id"] = id
        payload["ts"] = now
        guard let body = pairing.seal(payload),
              let commandURL = URL(string: "https://ntfy.sh/\(pairing.topic)-komut"),
              let replyURL = URL(string: "https://ntfy.sh/\(pairing.topic)-cevap/json?since=\(now - 10)") else {
            throw JarvisError("İstek hazırlanamadı.")
        }
        var post = URLRequest(url: commandURL, timeoutInterval: 20)
        post.httpMethod = "POST"
        post.httpBody = Data(body.utf8)
        let (_, response) = try await URLSession.shared.data(for: post)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw JarvisError("Bilgisayara ileti gönderilemedi. Biraz sonra dene.")
        }
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                let stream = URLRequest(url: replyURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
                let (bytes, _) = try await URLSession.shared.bytes(for: stream)
                for try await line in bytes.lines {
                    guard let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? JSON,
                          let text = event["message"] as? String, let reply = pairing.open(text),
                          reply["tur"] as? String == "cevap", reply["id"] as? String == id else { continue }
                    return reply["mesaj"] as? String ?? "Tamam."
                }
                throw JarvisError("Bilgisayarla bağlantı koptu.")
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw JarvisError("Bilgisayar yanıt vermedi. PC'de Jarvis açık mı?")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw JarvisError("Bilgisayar yanıt vermedi.") }
            return first
        }
    }

    private func restart() {
        loop?.cancel()
        watchdog?.cancel()
        let active = enabled && pairing != nil
        KeepAlive.shared.enabled = active
        guard active, let pairing else {
            status = "Kapalı"
            return
        }
        status = "Bağlanıyor…"
        loop = Task { await listen(pairing) }
        watchdog = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !Task.isCancelled { KeepAlive.shared.reviveIfNeeded() }
            }
        }
    }

    private func listen(_ pairing: Pairing) async {
        var wait: UInt64 = 2
        while !Task.isCancelled {
            do {
                let since = store.integer(forKey: "pcLastSeen")
                guard let url = URL(string: "https://ntfy.sh/\(pairing.topic)/json?since=\(since)") else { return }
                // Sunucu düzenli "keepalive" yollar; 2 dakika ses çıkmazsa bağlantı kopmuştur.
                let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                status = "Bağlı, aramalar gelebilir"
                wait = 2
                for try await line in bytes.lines { handle(line, pairing) }
            } catch {
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled else { return }
            status = "Yeniden bağlanıyor…"
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            wait = min(60, wait * 2)
        }
    }

    private func handle(_ line: String, _ pairing: Pairing) {
        guard let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? JSON,
              event["event"] as? String == "message",
              let body = event["message"] as? String,
              let alert = pairing.open(body), alert["tur"] as? String == "ara",
              let id = alert["id"] as? String, let message = alert["mesaj"] as? String,
              let sent = (alert["ts"] as? NSNumber)?.doubleValue else { return }

        var seen = store.stringArray(forKey: "pcSeen") ?? []
        guard !seen.contains(id) else { return }
        seen.append(id)
        store.set(Array(seen.suffix(200)), forKey: "pcSeen")
        if let time = (event["time"] as? NSNumber)?.intValue { store.set(time, forKey: "pcLastSeen") }

        if abs(Date().timeIntervalSince1970 - sent) <= Self.maxAge {
            CallManager.shared.ring(id: id, message: message)
        } else {
            missed(message)
        }
    }

    /// Aranamayan uyarıyı sohbete ve bildirim olarak düşürür.
    func missed(_ message: String) {
        Assistant.shared.noteMissedAlert(message)
        let content = UNMutableNotificationContent()
        content.title = "Jarvis sana ulaşamadı"
        content.body = message
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
