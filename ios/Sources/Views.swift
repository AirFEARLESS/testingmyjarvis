import AVFoundation
import SwiftUI

// Hologram teması
let hudCyan = Color(red: 0.25, green: 0.85, blue: 1.0)
let hudAmber = Color(red: 1.0, green: 0.70, blue: 0.25)
private let accent = hudCyan
private let backdrop = Color(red: 0.01, green: 0.03, blue: 0.06)
private let mono = Font.system(.caption, design: .monospaced)

struct MainView: View {
    @EnvironmentObject private var jarvis: Assistant
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var link: PCLink
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @State private var showSettings = false
    @State private var showNotes = false
    @State private var pairingCode: String?
    @State private var pairingFailed = false
    @FocusState private var typing: Bool

    private var pairingAsked: Binding<Bool> {
        Binding(get: { pairingCode != nil }, set: { if !$0 { pairingCode = nil } })
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 10) {
                Readouts(link: link)
                conversation
                if !typing {
                    Button { jarvis.micTapped() } label: {
                        HUD(phase: jarvis.phase, level: CGFloat(jarvis.level))
                            .frame(width: 230, height: 230)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(jarvis.phase == .idle ? "Konuş" : "Durdur")
                    Text(status.uppercased(with: Locale(identifier: "tr_TR")))
                        .font(mono).tracking(2)
                        .foregroundColor(jarvis.phase == .thinking ? hudAmber : hudCyan.opacity(0.8))
                }
                inputBar
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .background(HUDBackground().ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("J A R V I S").font(.system(.headline, design: .monospaced)).foregroundColor(hudCyan)
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    IconButton(title: "Notlar", icon: "note.text") { showNotes = true }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    IconButton(title: "Bilgisayarı ara", icon: "phone.fill") { CallManager.shared.dialPC() }
                        .disabled(!link.isPaired)
                    IconButton(title: "Sohbeti temizle", icon: "trash") { jarvis.clear() }
                        .disabled(jarvis.messages.isEmpty)
                    IconButton(title: "Ayarlar", icon: "gearshape") { showSettings = true }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showNotes) { NotesView() }
            .alert("Bilgisayara bağlansın mı?", isPresented: pairingAsked) {
                Button("Bağlan") {
                    if let code = pairingCode, !link.pair(code) { pairingFailed = true }
                    pairingCode = nil
                }
                Button("Vazgeç", role: .cancel) { pairingCode = nil }
            } message: {
                Text("Yalnızca kendi bilgisayarındaki Jarvis'in karekodunu okuttuysan onayla.")
            }
        }
        .navigationViewStyle(.stack)
        .alert("Eşleştirme kodu geçersiz", isPresented: $pairingFailed) { Button("Tamam") {} }
        .tint(accent)
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            if !settings.hasAPIKey { showSettings = true }
            jarvis.appBecameActive()
        }
        .onOpenURL { url in
            if url.host == "dinle" { jarvis.requestListening() }
            if url.host == "esles" {
                let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "kod" }?.value
                // Açık sayfa kapanmadan onay penceresi gösterilemez.
                let delay = showSettings || showNotes ? 0.8 : 0
                showSettings = false
                showNotes = false
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { pairingCode = code }
            }
        }
        .onChange(of: settings.wakeWord) { _ in jarvis.refreshWakeWord() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { jarvis.appBecameActive() }
            if phase == .background { jarvis.appWentToBackground() }
        }
    }

    private func submit() {
        jarvis.send(draft)
        draft = ""
        typing = false
    }

    private var status: String {
        switch jarvis.phase {
        case .idle: return jarvis.waitingForWakeWord ? "\"Hey Jarvis\" deyin ya da dokunun" : "Emrinizdeyim · dokunun"
        case .listening: return "Dinliyorum"
        case .thinking: return "İşleniyor"
        case .speaking: return "Susturmak için dokunun"
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if jarvis.messages.isEmpty && jarvis.partial.isEmpty {
                        Text(settings.userName.isEmpty ? "Emrinizdeyim efendim." : "Emrinizdeyim, \(settings.userName) efendim.")
                            .font(.system(.title3, design: .monospaced))
                            .foregroundColor(hudCyan)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 30)
                    }
                    ForEach(jarvis.messages) { Panel(role: $0.role, text: $0.text) }
                    if !jarvis.partial.isEmpty { Panel(role: .user, text: jarvis.partial).opacity(0.6) }
                    Color.clear.frame(height: 1).id("son")
                }
                .padding(.vertical, 4)
            }
            .onChange(of: jarvis.messages.count) { _ in withAnimation { proxy.scrollTo("son") } }
            .onChange(of: jarvis.partial) { _ in proxy.scrollTo("son") }
        }
    }

    private var inputBar: some View {
        HStack {
            TextField("Komut yazın…", text: $draft)
                .font(.system(.body, design: .monospaced))
                .submitLabel(.send)
                .onSubmit { submit() }
                .focused($typing)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(hudCyan.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(hudCyan.opacity(0.35), lineWidth: 1))
            Button { submit() } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
            }
            .accessibilityLabel("Gönder")
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

private struct IconButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: icon) }.accessibilityLabel(title)
    }
}

/// Üst kısımdaki durum göstergeleri: saat, tarih, pil, bilgisayar bağlantısı.
private struct Readouts: View {
    @ObservedObject var link: PCLink

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { timeline in
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SİSTEM · ÇEVRİMİÇİ").foregroundColor(hudCyan)
                    Text(Self.format(timeline.date, "d MMM yyyy · EEE").uppercased(with: Locale(identifier: "tr_TR")))
                }
                Spacer()
                Text(Self.format(timeline.date, "HH:mm:ss"))
                    .font(.system(.title3, design: .monospaced)).foregroundColor(hudCyan)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(battery)
                    HStack(spacing: 4) {
                        Circle().fill(pcColor).frame(width: 6, height: 6)
                        Text(link.isPaired ? (link.status.hasPrefix("Bağlı") ? "PC BAĞLI" : "PC BEKLİYOR") : "PC YOK")
                    }
                }
            }
            .font(mono)
            .foregroundColor(hudCyan.opacity(0.6))
        }
    }

    private var battery: String {
        let level = UIDevice.current.batteryLevel
        return level < 0 ? "GÜÇ · --" : "GÜÇ · %\(Int(level * 100))"
    }

    private var pcColor: Color {
        guard link.isPaired else { return .gray }
        return link.status.hasPrefix("Bağlı") ? .green : hudAmber
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

private struct Panel: View {
    let role: ChatMessage.Role
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(color).frame(width: 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(.caption2, design: .monospaced)).tracking(2).foregroundColor(color)
                Text(text).textSelection(.enabled).foregroundColor(.white.opacity(0.92))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.trailing, 8)
        .background(color.opacity(0.06))
    }

    private var label: String {
        switch role {
        case .user: return "SİZ"
        case .jarvis: return "JARVIS"
        case .error: return "UYARI"
        }
    }

    private var color: Color {
        switch role {
        case .user: return hudAmber
        case .jarvis: return hudCyan
        case .error: return .red
        }
    }
}

/// Izgara ve köşe kararması: bir kez çizilir.
private struct HUDBackground: View {
    var body: some View {
        ZStack {
            backdrop
            Canvas { context, size in
                var grid = Path()
                let step: CGFloat = 26
                var x: CGFloat = 0
                while x < size.width { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height)); x += step }
                var y: CGFloat = 0
                while y < size.height { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y)); y += step }
                context.stroke(grid, with: .color(hudCyan.opacity(0.05)), lineWidth: 0.5)
            }
            RadialGradient(colors: [hudCyan.opacity(0.10), .clear], center: .center, startRadius: 10, endRadius: 420)
        }
    }
}

/// Dönen halkalı hologram göstergesi. Dinlerken sese, düşünürken taramaya, konuşurken nabza göre hareket eder.
struct HUD: View {
    let phase: Assistant.Phase
    let level: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            Canvas { context, size in
                draw(&context, size: size, t: t)
            }
            .overlay(
                VStack(spacing: 2) {
                    Text("JARVIS").font(.system(size: 17, weight: .semibold, design: .monospaced)).tracking(4)
                    Text(code).font(.system(size: 9, design: .monospaced)).tracking(2).opacity(0.7)
                }
                .foregroundColor(.white)
            )
        }
        .contentShape(Circle())
    }

    private var code: String {
        switch phase {
        case .idle: return "HAZIR"
        case .listening: return "SES GİRİŞİ"
        case .thinking: return "ANALİZ"
        case .speaking: return "YANIT"
        }
    }

    private var color: Color { phase == .thinking ? hudAmber : hudCyan }

    private func arc(_ center: CGPoint, _ radius: CGFloat, from: Double, length: Double) -> Path {
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(from), endAngle: .degrees(from + length), clockwise: false)
        return path
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, t: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let r = min(size.width, size.height) / 2
        let busy = phase == .thinking ? 4.0 : 1.0
        let pulse = phase == .speaking ? CGFloat(0.5 + 0.5 * sin(t * 9)) : 0
        let voice: CGFloat = phase == .listening ? min(1, level) : pulse * 0.6

        // 1. Dış ölçek: 120 çentik, yavaşça döner.
        var ticks = Path()
        let spin = t * 6 * busy
        for i in 0..<120 {
            let a = (Double(i) * 3 + spin) * .pi / 180
            let long = i % 10 == 0
            let inner = r * (long ? 0.88 : 0.92)
            ticks.move(to: CGPoint(x: c.x + CGFloat(cos(a)) * inner, y: c.y + CGFloat(sin(a)) * inner))
            ticks.addLine(to: CGPoint(x: c.x + CGFloat(cos(a)) * r * 0.97, y: c.y + CGFloat(sin(a)) * r * 0.97))
        }
        context.stroke(ticks, with: .color(color.opacity(0.45)), lineWidth: 1)

        // 2. Parçalı halka, ters yönde döner.
        for k in 0..<3 {
            let start = Double(k) * 120 - t * 22 * busy
            context.stroke(arc(c, r * 0.83, from: start, length: 78), with: .color(color.opacity(0.9)), lineWidth: 3)
            context.stroke(arc(c, r * 0.83, from: start + 84, length: 8), with: .color(color.opacity(0.5)), lineWidth: 3)
        }

        // 3. İnce tam çember ve kesik kesik iç halka.
        context.stroke(Path(ellipseIn: CGRect(x: c.x - r * 0.76, y: c.y - r * 0.76, width: r * 1.52, height: r * 1.52)),
                       with: .color(color.opacity(0.25)), lineWidth: 1)
        for k in 0..<24 {
            context.stroke(arc(c, r * 0.47, from: Double(k) * 15 + t * 30 * busy, length: 7), with: .color(color.opacity(0.55)), lineWidth: 2)
        }

        // 4. Ses çubukları.
        var bars = Path()
        for i in 0..<64 {
            let a = Double(i) / 64 * 2 * .pi
            let wave = CGFloat(0.5 + 0.5 * sin(a * 5 + t * 7) * sin(a * 3 - t * 4))
            let length = r * (0.03 + (0.02 + voice * 0.16) * wave)
            let inner = r * 0.53
            bars.move(to: CGPoint(x: c.x + CGFloat(cos(a)) * inner, y: c.y + CGFloat(sin(a)) * inner))
            bars.addLine(to: CGPoint(x: c.x + CGFloat(cos(a)) * (inner + length), y: c.y + CGFloat(sin(a)) * (inner + length)))
        }
        context.stroke(bars, with: .color(color.opacity(0.8)), lineWidth: 2)

        // 5. Düşünürken tarama yayı.
        if phase == .thinking {
            let start = t * 260
            context.stroke(arc(c, r * 0.66, from: start, length: 50), with: .color(hudAmber), lineWidth: 4)
            context.stroke(arc(c, r * 0.66, from: start - 30, length: 30), with: .color(hudAmber.opacity(0.35)), lineWidth: 4)
        }

        // 6. Parlayan çekirdek.
        let core = r * (0.36 + 0.04 * voice + 0.015 * CGFloat(sin(t * 2)))
        let rect = CGRect(x: c.x - core, y: c.y - core, width: core * 2, height: core * 2)
        context.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(colors: [color.opacity(0.55), color.opacity(0.12), .clear]),
            center: c, startRadius: 0, endRadius: core))
        context.stroke(Path(ellipseIn: rect.insetBy(dx: r * 0.03, dy: r * 0.03)), with: .color(color.opacity(0.7)), lineWidth: 1.5)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var jarvis: Assistant
    @EnvironmentObject private var link: PCLink
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var keyStatus = ""
    @State private var testing = false
    @State private var newShortcut = ""
    @State private var pairing = ""
    @State private var pairingError = false

    var body: some View {
        NavigationView {
            Form {
                Section {
                    SecureField(settings.hasAPIKey ? "Kayıtlı (değiştirmek için yapıştır)" : "API anahtarı", text: $key)
                    Button(testing ? "Deneniyor…" : "Kaydet ve dene") { Task { await saveAndTest() } }
                        .disabled(testing || (key.isEmpty && !settings.hasAPIKey))
                    if !keyStatus.isEmpty { Text(keyStatus).font(.footnote) }
                    if let url = URL(string: "https://aistudio.google.com/apikey") {
                        Link("Ücretsiz anahtar al", destination: url)
                    }
                } header: { Text("Gemini anahtarı") } footer: {
                    Text("Ücretsiz katmanda Google, gönderilen içeriği ürünlerini geliştirmek için kullanabilir. Hassas bilgi paylaşma.")
                }

                Section {
                    TextField("Adın", text: $settings.userName)
                    Toggle("Doğal erkek sesi (Gemini)", isOn: $settings.naturalVoice)
                    if settings.naturalVoice {
                        Picker("Erkek sesi", selection: $settings.geminiVoice) {
                            ForEach(GeminiVoice.voices, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Picker("Yedek telefon sesi", selection: $settings.voiceID) {
                        Text("Otomatik").tag("")
                        ForEach(SpeechOutput.turkishVoices, id: \.identifier) { Text($0.name).tag($0.identifier) }
                    }
                    Button("Sesi dene") { Assistant.shared.previewVoice() }
                    if !jarvis.voiceNote.isEmpty { Text("Kullanılan: \(jarvis.voiceNote)").font(.footnote) }
                    Toggle("Açılışta selamla", isOn: $settings.greet)
                    Toggle("Yanıttan sonra yeniden dinle", isOn: $settings.keepListening)
                    Toggle("\"Hey Jarvis\" deyince dinle", isOn: $settings.wakeWord)
                } header: { Text("Sen ve ses") } footer: {
                    Text("Doğal ses internet ister ve yanıtı 1-2 saniye geciktirir; ücretsiz sınır dolunca telefonun sesi kalınlaştırılarak kullanılır. \"Hey Jarvis\" yalnızca Jarvis ekrandayken çalışır. Bu sırada mikrofon açıktır ve ses, yazıya çevrilmek için Apple'a gönderilebilir. Pil kullanımı artar.")
                }

                Section {
                    if link.isPaired {
                        Text(link.status)
                        Toggle("Bilgisayar beni arayabilsin", isOn: $link.enabled)
                        Button("Eşleştirmeyi kaldır", role: .destructive) { link.unpair() }
                    } else {
                        TextField("Eşleştirme kodu", text: $pairing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Bağlan") { pairingError = !link.pair(pairing) }.disabled(pairing.isEmpty)
                        if pairingError { Text("Kod geçersiz.").font(.footnote) }
                    }
                } header: { Text("Bilgisayar") } footer: {
                    Text("Bilgisayardaki Jarvis'te Telefon sayfasını aç, karekodu iPhone kamerasıyla okut. Aramaların gelmesi için Jarvis arka planda açık kalmalı; uygulama değiştiriciden yukarı kaydırıp kapatma. Pil kullanımı artar.")
                }

                Section("Uygulamalar") {
                    Picker("Harita", selection: $settings.maps) {
                        ForEach(MapsApp.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Müzik", selection: $settings.music) {
                        ForEach(MusicApp.allCases) { Text($0.rawValue).tag($0) }
                    }
                }

                Section {
                    ForEach(settings.shortcuts, id: \.self) { Text($0) }
                        .onDelete { settings.shortcuts.remove(atOffsets: $0) }
                    HStack {
                        TextField("Kestirme adı", text: $newShortcut)
                        Button("Ekle") { addShortcut() }.disabled(newShortcut.isEmpty)
                    }
                } header: { Text("Akıllı ev ve kestirmeler") } footer: {
                    Text("Kestirmeler uygulamasında \"Salon Işığını Aç\" gibi bir kestirme oluştur, adını buraya aynen yaz. Jarvis yalnızca buradakileri çalıştırabilir.")
                }

                Section("Gelişmiş") {
                    TextField("Model", text: $settings.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Varsayılan modele dön") { settings.model = AppSettings.defaultModel }
                }
            }
            .navigationTitle("Ayarlar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Bitti") { dismiss() } } }
        }
        .tint(accent)
    }

    private func addShortcut() {
        let name = newShortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && !settings.shortcuts.contains(name) { settings.shortcuts.append(name) }
        newShortcut = ""
    }

    private func saveAndTest() async {
        testing = true
        defer { testing = false }
        if !key.isEmpty {
            guard settings.saveAPIKey(key) else {
                keyStatus = "Anahtar telefona kaydedilemedi."
                return
            }
            key = ""
        }
        guard let saved = settings.apiKey else { return }
        do {
            _ = try await GeminiClient(apiKey: saved, model: settings.model).generate(
                contents: [["role": "user", "parts": [["text": "Yalnızca tamam yaz."]]]],
                system: "Kısa yanıt ver.", tools: [])
            keyStatus = "Bağlantı çalışıyor."
        } catch {
            keyStatus = error.localizedDescription
        }
    }
}

struct NotesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var notes: [NoteStore.Note] = []
    @State private var failed = false
    private let store = NoteStore()

    var body: some View {
        NavigationView {
            List {
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(note.text).textSelection(.enabled)
                        Text(note.date, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    notes.remove(atOffsets: offsets)
                    do { try store.save(notes.reversed()) } catch { failed = true }
                }
            }
            .overlay {
                if notes.isEmpty {
                    Text("Henüz not yok. \"Not al: süt bitti\" demeyi dene.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
            .navigationTitle("Notlar")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Bitti") { dismiss() } } }
            .alert("Değişiklik kaydedilemedi", isPresented: $failed) { Button("Tamam") {} }
        }
        .onAppear { notes = store.load().reversed() }
    }
}
