import AVFoundation
import SwiftUI

private let accent = Color(red: 1.0, green: 0.62, blue: 0.26)
private let backdrop = Color(red: 0.05, green: 0.06, blue: 0.09)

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
            VStack(spacing: 12) {
                conversation
                if !typing {
                    Button { jarvis.micTapped() } label: {
                        Orb(phase: jarvis.phase, level: CGFloat(jarvis.level))
                            .frame(width: 170, height: 170)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(jarvis.phase == .idle ? "Konuş" : "Durdur")
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                    Text("Bilgisayar: \(link.isPaired ? link.status : "eşleştirilmedi")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                inputBar
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .background(backdrop.ignoresSafeArea())
            .navigationTitle("Jarvis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
        .onAppear { if !settings.hasAPIKey { showSettings = true } }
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
        case .idle: return jarvis.waitingForWakeWord ? "\"Hey Jarvis\" de ya da dokun" : "Konuşmak için dokun"
        case .listening: return "Dinliyorum…"
        case .thinking: return "Düşünüyorum…"
        case .speaking: return "Susturmak için dokun"
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if jarvis.messages.isEmpty && jarvis.partial.isEmpty {
                        Text(settings.userName.isEmpty ? "Nasıl yardımcı olayım?" : "Merhaba \(settings.userName), nasıl yardımcı olayım?")
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .padding(.top, 60)
                    }
                    ForEach(jarvis.messages) { Bubble(role: $0.role, text: $0.text) }
                    if !jarvis.partial.isEmpty { Bubble(role: .user, text: jarvis.partial).opacity(0.6) }
                    Color.clear.frame(height: 1).id("son")
                }
                .padding(.vertical)
            }
            .onChange(of: jarvis.messages.count) { _ in withAnimation { proxy.scrollTo("son") } }
            .onChange(of: jarvis.partial) { _ in proxy.scrollTo("son") }
        }
    }

    private var inputBar: some View {
        HStack {
            TextField("Ya da yaz…", text: $draft)
                .submitLabel(.send)
                .onSubmit { submit() }
                .focused($typing)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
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

private struct Bubble: View {
    let role: ChatMessage.Role
    let text: String

    var body: some View {
        HStack {
            if role == .user { Spacer(minLength: 40) }
            Text(text)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(fill, in: RoundedRectangle(cornerRadius: 18))
            if role != .user { Spacer(minLength: 40) }
        }
    }

    private var fill: Color {
        switch role {
        case .user: return accent.opacity(0.28)
        case .jarvis: return .white.opacity(0.08)
        case .error: return .red.opacity(0.28)
        }
    }
}

/// Dalgalanan ses küresi: dinlerken sese, diğer durumlarda ritme göre hareket eder.
private struct Orb: View {
    let phase: Assistant.Phase
    let level: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let base = size.width * 0.30
                for layer in 0..<4 {
                    let l = Double(layer)
                    var path = Path()
                    for step in 0...90 {
                        let angle: Double = Double(step) / 90 * 2 * Double.pi
                        let wave: Double = sin(angle * (3 + l) + time * speed * (1 + l * 0.25))
                        let radius: CGFloat = base + CGFloat(l) * 6 + CGFloat(wave) * amplitude
                        let point = CGPoint(x: center.x + CGFloat(cos(angle)) * radius,
                                            y: center.y + CGFloat(sin(angle)) * radius)
                        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    path.closeSubpath()
                    if layer == 0 { context.fill(path, with: .color(color.opacity(0.25))) }
                    context.stroke(path, with: .color(color.opacity(0.95 - l * 0.22)), lineWidth: 2)
                }
            }
        }
        .contentShape(Circle())
    }

    private var amplitude: CGFloat {
        switch phase {
        case .idle: return 2
        case .listening: return 3 + level * 14
        case .thinking: return 4
        case .speaking: return 8
        }
    }

    private var speed: Double {
        switch phase {
        case .idle: return 0.8
        case .listening: return 2
        case .thinking: return 5
        case .speaking: return 3
        }
    }

    private var color: Color {
        switch phase {
        case .idle, .speaking: return accent
        case .listening: return Color(red: 0.35, green: 0.85, blue: 0.62)
        case .thinking: return Color(red: 0.72, green: 0.60, blue: 1.0)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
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
                    Picker("Ses", selection: $settings.voiceID) {
                        Text("Otomatik").tag("")
                        ForEach(SpeechOutput.turkishVoices, id: \.identifier) { Text($0.name).tag($0.identifier) }
                    }
                    Toggle("Yanıttan sonra yeniden dinle", isOn: $settings.keepListening)
                    Toggle("\"Hey Jarvis\" deyince dinle", isOn: $settings.wakeWord)
                } header: { Text("Sen ve ses") } footer: {
                    Text("\"Hey Jarvis\" yalnızca Jarvis ekrandayken çalışır. Bu sırada mikrofon açıktır ve ses, yazıya çevrilmek için Apple'a gönderilebilir. Pil kullanımı artar.")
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
