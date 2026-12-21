import Contacts
import CoreLocation
import EventKit
import Foundation
import MapKit
import UserNotifications

/// Jarvis'in telefonda yapabildiği her şey. Yeni yetenek eklemek için:
/// 1) `declarations` listesine tanımını, 2) `execute` içine karşılığını ekle.
@MainActor
final class Toolbox {
    /// Yanıt okunduktan sonra açılacak bağlantı.
    var pendingURL: URL?
    /// Kullanıcı vedalaştığında yanıttan sonra arama kapatılır.
    var hangUp = false

    private let settings = AppSettings.shared
    private let events = EKEventStore()
    private let locator = Locator()
    private let notes = NoteStore()

    // MARK: Modele tanıtılan araçlar

    static let declarations: [JSON] = [
        tool("takvim_ekle", "Takvime etkinlik ekler.",
             ["baslik": str("Etkinlik adı"), "baslangic": str("yyyy-MM-ddTHH:mm"),
              "sure_dakika": int("Süre; belirtilmediyse 60"), "yer": str("Konum")],
             required: ["baslik", "baslangic"]),
        tool("takvim_listele", "İki tarih arasındaki etkinlikleri getirir.",
             ["baslangic": str("yyyy-MM-ddTHH:mm"), "bitis": str("yyyy-MM-ddTHH:mm")],
             required: ["baslangic", "bitis"]),
        tool("hatirlatici_ekle", "Anımsatıcılar uygulamasına hatırlatıcı ekler.",
             ["baslik": str("Ne hatırlatılacak"), "zaman": str("yyyy-MM-ddTHH:mm, isteğe bağlı")],
             required: ["baslik"]),
        tool("hatirlatici_listele", "Tamamlanmamış hatırlatıcıları getirir."),
        tool("not_ekle", "Jarvis'in not defterine not yazar.", ["metin": str("Not")], required: ["metin"]),
        tool("not_listele", "Jarvis'in not defterindeki notları getirir.",
             ["arama": str("Aranacak kelime, isteğe bağlı")]),
        tool("zamanlayici_kur", "Süre dolunca bildirim gönderir.",
             ["saniye": int("Süre, saniye"), "etiket": str("Zamanlayıcı adı")], required: ["saniye"]),
        tool("konum_bul", "Kullanıcının bulunduğu adresi getirir."),
        tool("yakinda_ara", "Yakındaki yerleri bulur (eczane, kafe, benzinlik vb.).",
             ["aranan": str("Aranacak yer türü veya adı")], required: ["aranan"]),
        tool("yol_tarifi", "Hedefi bulur, süreyi hesaplar ve haritada yol tarifini açar.",
             ["hedef": str("Adres veya yer adı"),
              "ulasim": ["type": "string", "enum": ["araba", "yuruyus", "toplu_tasima"]]],
             required: ["hedef"]),
        tool("hava_durumu", "Güncel hava ve 3 günlük tahmin.",
             ["sehir": str("Şehir; boşsa bulunulan konum")]),
        tool("kisi_ara", "Rehberdeki kişiyi telefonla arama ekranını açar.",
             ["kisi": str("Rehberdeki ad, yalın halde")], required: ["kisi"]),
        tool("mesaj_yaz", "Kişiye mesaj taslağı açar; göndermeyi kullanıcı yapar.",
             ["kisi": str("Rehberdeki ad, yalın halde"), "metin": str("Mesaj"),
              "uygulama": ["type": "string", "enum": ["whatsapp", "sms"]]],
             required: ["kisi", "metin"]),
        tool("muzik_ac", "Müzik uygulamasında şarkı veya sanatçı aramasını açar.",
             ["aranan": str("Şarkı, sanatçı veya liste")], required: ["aranan"]),
        tool("kestirme_calistir", "Kullanıcının izin verdiği bir kestirmeyi çalıştırır (akıllı ev vb.).",
             ["ad": str("Listedeki kestirme adı, birebir")], required: ["ad"]),
        tool("bilgisayara_yaptir", "İsteği kullanıcının Windows bilgisayarındaki Jarvis'e iletir ve sonucunu getirir.",
             ["istek": str("Bilgisayarda yapılacak iş, tam cümle")], required: ["istek"]),
        tool("gorusmeyi_bitir", "Telefon görüşmesinde kullanıcı vedalaşınca veya başka isteği kalmayınca aramayı kapatır."),
        tool("web_ara", "Tarayıcıda arama sayfası açar.", ["sorgu": str("Arama")], required: ["sorgu"])
    ]

    private static func str(_ text: String) -> JSON { ["type": "string", "description": text] }
    private static func int(_ text: String) -> JSON { ["type": "integer", "description": text] }

    private static func tool(_ name: String, _ description: String,
                             _ properties: JSON = [:], required: [String] = []) -> JSON {
        var result: JSON = ["name": name, "description": description]
        if !properties.isEmpty {
            var schema: JSON = ["type": "object", "properties": properties]
            if !required.isEmpty { schema["required"] = required }
            result["parameters"] = schema
        }
        return result
    }

    // MARK: Çalıştırma

    func run(_ name: String, args: JSON) async -> String {
        do { return try await execute(name, Arguments(values: args)) } catch {
            return "HATA: \(error.localizedDescription)"
        }
    }

    private func execute(_ name: String, _ a: Arguments) async throws -> String {
        switch name {
        case "takvim_ekle": return try await addEvent(a)
        case "takvim_listele": return try await listEvents(a)
        case "hatirlatici_ekle": return try await addReminder(a)
        case "hatirlatici_listele": return try await listReminders()
        case "not_ekle":
            try notes.add(a.required("metin"))
            return "Not kaydedildi."
        case "not_listele": return notes.list(matching: a.string("arama"))
        case "zamanlayici_kur": return try await setTimer(a)
        case "konum_bul": return try await currentAddress()
        case "yakinda_ara": return try await nearby(a)
        case "yol_tarifi": return try await route(a)
        case "hava_durumu": return try await weather(a)
        case "kisi_ara":
            let person = try await findContact(a.required("kisi"))
            try queue("tel:\(person.number)")
            return "\(person.name) için arama ekranı açılacak."
        case "mesaj_yaz": return try await message(a)
        case "muzik_ac": return try music(a)
        case "kestirme_calistir": return try runShortcut(a)
        case "bilgisayara_yaptir": return try await PCLink.shared.ask(a.required("istek"))
        case "gorusmeyi_bitir":
            guard AudioSession.callActive else { throw JarvisError("Şu an görüşme yok.") }
            hangUp = true
            return "Yanıtından sonra arama kapanacak. Kısa bir veda et."
        case "web_ara":
            try queue("https://www.google.com/search?q=\(encode(a.required("sorgu")))")
            return "Arama sayfası açılacak."
        default: throw JarvisError("Bilinmeyen araç: \(name)")
        }
    }

    private func queue(_ string: String) throws {
        guard !AudioSession.callActive else {
            throw JarvisError("Telefon görüşmesi sırasında başka uygulama açılamaz.")
        }
        guard pendingURL == nil else {
            throw JarvisError("Aynı anda yalnızca bir uygulama açılabilir; bu ikinci istek yapılmadı.")
        }
        guard let url = URL(string: string) else { throw JarvisError("Bağlantı oluşturulamadı.") }
        pendingURL = url
    }

    private func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }

    // MARK: Takvim ve hatırlatıcılar

    private func calendarAccess(_ type: EKEntityType) async throws -> Bool {
        if #available(iOS 17, *) {
            return type == .event
                ? try await events.requestFullAccessToEvents()
                : try await events.requestFullAccessToReminders()
        }
        return try await events.requestAccess(to: type)
    }

    private func addEvent(_ a: Arguments) async throws -> String {
        guard try await calendarAccess(.event) else { throw JarvisError("Takvim izni verilmedi.") }
        guard let calendar = events.defaultCalendarForNewEvents else { throw JarvisError("Varsayılan takvim yok.") }
        let event = EKEvent(eventStore: events)
        event.title = try a.required("baslik")
        event.startDate = try a.date("baslangic")
        event.endDate = event.startDate.addingTimeInterval(Double(max(1, a.int("sure_dakika") ?? 60)) * 60)
        event.location = a.string("yer")
        event.calendar = calendar
        event.addAlarm(EKAlarm(relativeOffset: -15 * 60))
        try events.save(event, span: .thisEvent)
        return "Eklendi: \(event.title ?? ""), \(Dates.spoken(event.startDate)). 15 dakika önce uyarı var."
    }

    private func listEvents(_ a: Arguments) async throws -> String {
        guard try await calendarAccess(.event) else { throw JarvisError("Takvim izni verilmedi.") }
        let start = try a.date("baslangic"), end = try a.date("bitis")
        guard end > start else { throw JarvisError("Bitiş, başlangıçtan sonra olmalı.") }
        let found = events.events(matching: events.predicateForEvents(withStart: start, end: end, calendars: nil))
        if found.isEmpty { return "Etkinlik yok." }
        return found.prefix(25).map { event in
            let place = event.location.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
            return "\(Dates.spoken(event.startDate))\(event.isAllDay ? " tüm gün" : ""): \(event.title ?? "Adsız")\(place)"
        }.joined(separator: "\n")
    }

    private func addReminder(_ a: Arguments) async throws -> String {
        guard try await calendarAccess(.reminder) else { throw JarvisError("Anımsatıcı izni verilmedi.") }
        guard let calendar = events.defaultCalendarForNewReminders() else { throw JarvisError("Anımsatıcı listesi yok.") }
        let reminder = EKReminder(eventStore: events)
        reminder.title = try a.required("baslik")
        reminder.calendar = calendar
        var when = ""
        if a.string("zaman") != nil {
            let date = try a.date("zaman")
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            reminder.addAlarm(EKAlarm(absoluteDate: date))
            when = ", \(Dates.spoken(date))"
        }
        try events.save(reminder, commit: true)
        return "Hatırlatıcı eklendi: \(reminder.title ?? "")\(when)."
    }

    private func listReminders() async throws -> String {
        guard try await calendarAccess(.reminder) else { throw JarvisError("Anımsatıcı izni verilmedi.") }
        let predicate = events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let store = events
        let lines: [String] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: (reminders ?? []).prefix(25).map { item in
                    let due = item.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                    return (item.title ?? "Adsız") + (due.map { ", " + Dates.spoken($0) } ?? "")
                })
            }
        }
        return lines.isEmpty ? "Bekleyen hatırlatıcı yok." : lines.joined(separator: "\n")
    }

    private func setTimer(_ a: Arguments) async throws -> String {
        guard let seconds = a.int("saniye"), seconds > 0 else { throw JarvisError("Süre geçersiz.") }
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else {
            throw JarvisError("Bildirim izni verilmedi.")
        }
        let content = UNMutableNotificationContent()
        content.title = "Süre doldu"
        content.body = a.string("etiket") ?? "Zamanlayıcı tamamlandı."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Double(seconds), repeats: false)
        try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger))
        return "Zamanlayıcı kuruldu, bitiş \(Dates.spoken(Date().addingTimeInterval(Double(seconds))))."
    }

    // MARK: Konum, yol, hava

    private func currentAddress() async throws -> String {
        let location = try await locator.current()
        let place = try await CLGeocoder().reverseGeocodeLocation(location).first
        let parts = [place?.thoroughfare, place?.subThoroughfare, place?.subLocality, place?.locality, place?.administrativeArea]
        let address = parts.compactMap { $0 }.joined(separator: ", ")
        return address.isEmpty ? "Adres bulunamadı." : address
    }

    private func search(_ query: String, near location: CLLocation, meters: Double) async throws -> [MKMapItem] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: location.coordinate, latitudinalMeters: meters, longitudinalMeters: meters)
        do { return try await MKLocalSearch(request: request).start().mapItems } catch {
            throw JarvisError("\"\(query)\" için sonuç bulunamadı.")
        }
    }

    private func nearby(_ a: Arguments) async throws -> String {
        let here = try await locator.current()
        let items = try await search(a.required("aranan"), near: here, meters: 5000)
        let sorted = items
            .map { ($0, $0.placemark.location?.distance(from: here) ?? .greatestFiniteMagnitude) }
            .filter { $0.1 < 50_000 }
            .sorted { $0.1 < $1.1 }
        if sorted.isEmpty { return "Yakında sonuç yok." }
        return sorted.prefix(5).map { item, distance in
            "\(item.name ?? "Adsız"), \(Dates.distance(distance)), \(item.placemark.title ?? "")"
        }.joined(separator: "\n")
    }

    private func route(_ a: Arguments) async throws -> String {
        let here = try await locator.current()
        let query = try a.required("hedef")
        guard let target = try await search(query, near: here, meters: 50_000).first else {
            throw JarvisError("\(query) bulunamadı.")
        }
        let mode = a.string("ulasim") ?? "araba"
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: here.coordinate))
        request.destination = target
        request.transportType = mode == "yuruyus" ? .walking : mode == "toplu_tasima" ? .transit : .automobile

        let c = target.placemark.coordinate
        let point = "\(c.latitude),\(c.longitude)"
        switch settings.maps {
        case .apple:
            let flag = mode == "yuruyus" ? "w" : mode == "toplu_tasima" ? "r" : "d"
            try queue("https://maps.apple.com/?daddr=\(point)&dirflg=\(flag)")
        case .google:
            let flag = mode == "yuruyus" ? "walking" : mode == "toplu_tasima" ? "transit" : "driving"
            try queue("https://www.google.com/maps/dir/?api=1&destination=\(point)&travelmode=\(flag)")
        }

        let destination = "\(target.name ?? query), \(target.placemark.title ?? "")"
        // Süre alınamasa da harita açılır.
        if let eta = try? await MKDirections(request: request).calculateETA() {
            let minutes = max(1, Int(eta.expectedTravelTime / 60))
            return "Hedef: \(destination). Mesafe \(Dates.distance(eta.distance)), yaklaşık \(minutes) dakika. Harita açılacak."
        }
        return "Hedef: \(destination). Süre hesaplanamadı. Harita açılacak."
    }

    private func weather(_ a: Arguments) async throws -> String {
        let place: String, location: CLLocation
        if let city = a.string("sehir") {
            guard let found = try await CLGeocoder().geocodeAddressString(city).first?.location else {
                throw JarvisError("\(city) bulunamadı.")
            }
            (place, location) = (city, found)
        } else {
            (place, location) = ("Bulunulan konum", try await locator.current())
        }
        // Hava için yaklaşık konum yeterli; iki ondalık basamak yaklaşık 1 km'dir.
        let lat = String(format: "%.2f", location.coordinate.latitude)
        let lon = String(format: "%.2f", location.coordinate.longitude)
        guard let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)"
            + "&current=temperature_2m,apparent_temperature,weather_code,wind_speed_10m"
            + "&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"
            + "&timezone=auto&forecast_days=3") else { throw JarvisError("Hava durumu adresi oluşturulamadı.") }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw JarvisError("Hava durumu servisi yanıt vermedi.") }
        return "\(place). Birimler °C ve km/sa; weather_code WMO kodudur. \(String(decoding: data, as: UTF8.self))"
    }

    // MARK: İletişim, müzik, kestirmeler

    private func findContact(_ name: String) async throws -> (name: String, number: String) {
        let store = CNContactStore()
        guard try await store.requestAccess(for: .contacts) else { throw JarvisError("Rehber izni verilmedi.") }
        let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                    CNContactPhoneNumbersKey as CNKeyDescriptor]
        let matches = try store
            .unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)
            .filter { !$0.phoneNumbers.isEmpty }
            .map { (contact: $0, name: CNContactFormatter.string(from: $0, style: .fullName) ?? name) }
        let turkish = Locale(identifier: "tr_TR")
        let exact = matches.filter { $0.name.compare(name, options: .caseInsensitive, range: nil, locale: turkish) == .orderedSame }
        let candidates = exact.isEmpty ? matches : exact
        guard let first = candidates.first else { throw JarvisError("Rehberde numarası olan \(name) bulunamadı.") }
        guard candidates.count == 1 else {
            let names = candidates.prefix(6).map { $0.name }.joined(separator: ", ")
            throw JarvisError("Birden çok kişi var, hangisi olduğunu sor: \(names)")
        }
        let phones = first.contact.phoneNumbers
        let phone = phones.first { $0.label == CNLabelPhoneNumberMobile || $0.label == CNLabelPhoneNumberiPhone } ?? phones[0]
        let digits = phone.value.stringValue.filter { ("0"..."9").contains($0) || $0 == "+" }
        return (first.name, digits)
    }

    private func message(_ a: Arguments) async throws -> String {
        let person = try await findContact(a.required("kisi"))
        let text = encode(try a.required("metin"))
        if a.string("uygulama") == "sms" {
            try queue("sms:\(person.number)&body=\(text)")
        } else {
            try queue("https://wa.me/\(Self.international(person.number))?text=\(text)")
        }
        return "\(person.name) için mesaj taslağı açılacak; kullanıcı Gönder'e basmalı."
    }

    /// WhatsApp ülke kodlu numara ister; yerel yazılmış numaralar Türkiye kabul edilir.
    static func international(_ number: String) -> String {
        if number.hasPrefix("+") { return String(number.dropFirst()) }
        if number.hasPrefix("00") { return String(number.dropFirst(2)) }
        if number.hasPrefix("0") { return "90" + number.dropFirst() }
        return number.count == 10 ? "90" + number : number
    }

    private func music(_ a: Arguments) throws -> String {
        let query = encode(try a.required("aranan"))
        switch settings.music {
        case .spotify: try queue("spotify:search:\(query)")
        case .apple: try queue("https://music.apple.com/tr/search?term=\(query)")
        case .youtube: try queue("https://www.youtube.com/results?search_query=\(query)")
        }
        return "\(settings.music.rawValue) arama sonucu açılacak; çalmak için kullanıcı şarkıya dokunmalı."
    }

    private func runShortcut(_ a: Arguments) throws -> String {
        let wanted = try a.required("ad")
        let turkish = Locale(identifier: "tr_TR")
        guard let name = settings.shortcuts.first(where: {
            $0.compare(wanted, options: .caseInsensitive, range: nil, locale: turkish) == .orderedSame
        }) else { throw JarvisError("\(wanted) adlı kestirme Jarvis ayarlarında yok.") }
        try queue("shortcuts://run-shortcut?name=\(encode(name))")
        return "\(name) kestirmesi başlatılacak."
    }
}

// MARK: - Yardımcılar

struct Arguments {
    let values: JSON

    func string(_ key: String) -> String? {
        guard let text = (values[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    func required(_ key: String) throws -> String {
        guard let text = string(key) else { throw JarvisError("\(key) bilgisi eksik.") }
        return text
    }

    func int(_ key: String) -> Int? {
        if let number = values[key] as? NSNumber { return number.intValue }
        return string(key).flatMap { Int($0) }
    }

    func date(_ key: String) throws -> Date {
        let text = try required(key)
        guard let date = Dates.parse(text) else { throw JarvisError("\(key) tarihi anlaşılamadı: \(text)") }
        return date
    }
}

enum Dates {
    static func parse(_ text: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func spoken(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.dateFormat = "d MMMM EEEE HH:mm"
        return formatter.string(from: date)
    }

    static func distance(_ meters: Double) -> String {
        meters < 1000 ? "\(Int(meters)) metre" : String(format: "%.1f kilometre", locale: Locale(identifier: "tr_TR"), meters / 1000)
    }
}

/// Apple Notlar uygulaması dışarıdan erişime izin vermez; notlar telefonda, Jarvis'in içinde tutulur.
@MainActor
final class NoteStore {
    struct Note: Codable, Identifiable {
        var id = UUID()
        let date: Date
        let text: String
    }

    private let file = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("notlar.json")

    func load() -> [Note] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Note].self, from: data)) ?? []
    }

    func save(_ notes: [Note]) throws {
        try JSONEncoder().encode(notes).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func add(_ text: String) throws {
        try save(load() + [Note(date: Date(), text: text)])
    }

    func list(matching query: String?) -> String {
        let found = load().reversed().filter { note in
            guard let query else { return true }
            return note.text.range(of: query, options: .caseInsensitive, locale: Locale(identifier: "tr_TR")) != nil
        }
        if found.isEmpty { return "Not bulunamadı." }
        return found.prefix(20).map { "\(Dates.spoken($0.date)): \($0.text)" }.joined(separator: "\n")
    }
}

@MainActor
final class Locator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func current() async throws -> CLLocation {
        if let last = manager.location, -last.timestamp.timeIntervalSinceNow < 60, last.horizontalAccuracy < 200 { return last }
        guard continuation == nil else { throw JarvisError("Konum zaten aranıyor.") }
        return try await withCheckedThrowingContinuation {
            continuation = $0
            proceed()
        }
    }

    private func proceed() {
        guard continuation != nil else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        default: finish(.failure(JarvisError("Konum izni kapalı. iPhone Ayarları'ndan Jarvis için aç.")))
        }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        let waiting = continuation
        continuation = nil
        waiting?.resume(with: result)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.manager.authorizationStatus != .notDetermined { self.proceed() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.finish(.success(last)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(JarvisError("Konum alınamadı."))) }
    }
}
