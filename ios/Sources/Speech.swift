import AVFoundation
import Speech

@MainActor
enum AudioSession {
    /// Arama sırasında ses oturumunu CallKit yönetir; biz dokunmayız.
    static var callActive = false

    static func activate(quietly: Bool = false) throws {
        guard !callActive else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: quietly
                                    ? [.defaultToSpeaker, .allowBluetooth, .mixWithOthers]
                                    : [.defaultToSpeaker, .allowBluetooth, .duckOthers])
        try session.setActive(true)
    }

    static func deactivate() {
        guard !callActive else { return }
        KeepAlive.shared.rest()
    }
}

/// PC aramalarını alabilmek için uygulamayı arka planda açık tutar: duyulmayan bir ses çalar.
/// Ücretsiz Apple hesabında anlık bildirim (push) yetkisi olmadığı için gereklidir.
@MainActor
final class KeepAlive {
    static let shared = KeepAlive()
    var enabled = false { didSet { if enabled != oldValue { AudioSession.deactivate() } } }
    private var player: AVAudioPlayer?

    private init() {
        _ = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.ended.rawValue else { return }
            Task { @MainActor in KeepAlive.shared.reviveIfNeeded() }
        }
    }

    /// Ses oturumunu boşta durumuna getirir; açıksa sessiz sesi yeniden başlatır.
    func rest() {
        let session = AVAudioSession.sharedInstance()
        player?.pause()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        guard enabled else { player = nil; return }
        try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        try? session.setActive(true)
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence)
            player?.numberOfLoops = -1
        }
        player?.play()
    }

    func reviveIfNeeded() {
        guard enabled, !AudioSession.callActive, Assistant.shared.phase == .idle,
              !Assistant.shared.waitingForWakeWord, player?.isPlaying != true else { return }
        rest()
    }

    /// 1 saniyelik, 8 kHz, 16 bit, tek kanallı sessiz WAV.
    private static let silence: Data = {
        let bytes: UInt32 = 16_000
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); add(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); add(UInt32(16))
        add(UInt16(1)); add(UInt16(1)); add(UInt32(8000)); add(bytes); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); add(bytes)
        data.append(Data(count: Int(bytes)))
        return data
    }()
}

// MARK: - Dinleme

@MainActor
final class SpeechInput {
    private var engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: Task<Void, Never>?
    private var generation = 0
    private var text = ""
    private var onFinish: ((String) -> Void)?

    var onPartial: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?

    /// Konuşma bitince `onFinish` tam bir kez çağrılır; `cancel()` edilirse çağrılmaz.
    /// `wake` açıkken yalnızca "Jarvis" sözü beklenir: müzik kısılmaz, süre uzundur.
    func start(wake: Bool = false, onFinish: @escaping (String) -> Void) async throws {
        cancel()
        let current = generation
        guard await Self.requestSpeechPermission() else {
            throw JarvisError("Konuşma tanıma izni kapalı. iPhone Ayarları'ndan Jarvis için aç.")
        }
        guard await Self.requestMicrophonePermission() else {
            throw JarvisError("Mikrofon izni kapalı. iPhone Ayarları'ndan Jarvis için aç.")
        }
        guard current == generation else { return }
        guard let recognizer, recognizer.isAvailable else {
            throw JarvisError("Türkçe konuşma tanıma şu an kullanılamıyor.")
        }
        try AudioSession.activate(quietly: wake)
        // Hoparlör, Bluetooth ve arama arasında örnekleme hızı değişir; her seferinde yeni motor.
        engine = AVAudioEngine()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if #available(iOS 16, *) { request.addsPunctuation = true }
        if wake { request.contextualStrings = ["Jarvis", "Hey Jarvis"] }
        self.request = request
        self.onFinish = onFinish
        text = ""

        guard engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else {
            throw JarvisError("Mikrofon başka bir uygulama tarafından kullanılıyor.")
        }
        Self.installTap(on: engine.inputNode, request: request) { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                self.onLevel?(level)
            }
        }
        engine.prepare()
        do { try engine.start() } catch {
            cancel()
            throw error
        }

        task = Self.recognize(recognizer, request) { [weak self] partial, ended in
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                if let partial, !partial.isEmpty {
                    self.text = partial
                    self.onPartial?(partial)
                    self.finishAfterSilence(1.6)
                }
                if ended { self.finish() }
            }
        }
        // Apple tek bir tanımayı yaklaşık bir dakikayla sınırlar.
        finishAfterSilence(wake ? 50 : 7)
    }

    func finish() {
        let result = text
        let callback = onFinish
        cancel()
        callback?(result)
    }

    func cancel() {
        generation += 1
        onFinish = nil
        silence?.cancel()
        silence = nil
        if request != nil {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
    }

    private func finishAfterSilence(_ seconds: Double) {
        silence?.cancel()
        silence = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    // Aşağıdaki geri çağrılar ana iş parçacığında gelmez; bu yüzden aktörden bağımsızdır.

    private nonisolated static func requestSpeechPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    private nonisolated static func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
        }
    }

    private nonisolated static func installTap(on node: AVAudioInputNode,
                                               request: SFSpeechAudioBufferRecognitionRequest,
                                               level: @escaping @Sendable (Float) -> Void) {
        node.installTap(onBus: 0, bufferSize: 1024, format: node.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
            level(min(1, (sum / Float(buffer.frameLength)).squareRoot() * 12))
        }
    }

    private nonisolated static func recognize(
        _ recognizer: SFSpeechRecognizer,
        _ request: SFSpeechAudioBufferRecognitionRequest,
        handler: @escaping @Sendable (String?, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }
}

// MARK: - Konuşma

@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var token = UUID()
    private var waiting: (id: ObjectIdentifier, continuation: CheckedContinuation<Void, Never>)?
    /// Son konuşmada hangi sesin kullanıldığı (Ayarlar'daki deneme için).
    private(set) var lastSource = ""

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    static var turkishVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("tr") }
            .sorted { ($0.gender == .male ? 1 : 0, $0.quality.rawValue) > ($1.gender == .male ? 1 : 0, $1.quality.rawValue) }
    }

    /// Önce Gemini'nin doğal erkek sesini dener, olmazsa telefonun sesini kalınlaştırır.
    /// Konuşma bitene veya durdurulana kadar bekler.
    func speak(_ text: String) async {
        stop()
        let clean = text.replacingOccurrences(of: "[*_#`]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let current = UUID()
        token = current
        let settings = AppSettings.shared
        if settings.naturalVoice, let key = settings.apiKey {
            do {
                let wav = try await GeminiVoice.synthesize(clean, voice: settings.geminiVoice, key: key)
                guard token == current else { return }
                if await play(wav) {
                    lastSource = "Gemini · \(settings.geminiVoice)"
                    return
                }
            } catch {
                lastSource = "Telefon sesi (Gemini sesi alınamadı: \(error.localizedDescription))"
            }
            guard token == current else { return }
        } else {
            lastSource = "Telefon sesi"
        }
        await speakWithSystem(clean, voiceID: settings.voiceID)
    }

    private func play(_ data: Data) async -> Bool {
        try? AudioSession.activate()
        guard let player = try? AVAudioPlayer(data: data) else { return false }
        player.delegate = self
        self.player = player
        guard player.play() else { return false }
        await withCheckedContinuation { continuation in
            waiting = (ObjectIdentifier(player), continuation)
        }
        return true
    }

    private func speakWithSystem(_ text: String, voiceID: String) async {
        try? AudioSession.activate()
        let utterance = AVSpeechUtterance(string: text)
        let voice = AVSpeechSynthesisVoice(identifier: voiceID)
            ?? Self.turkishVoices.first
            ?? AVSpeechSynthesisVoice(language: "tr-TR")
        utterance.voice = voice
        // Türkçede yerleşik ses çoğunlukla kadın sesidir; kalınlaştırıp ağırlaştırınca erkeksi duyulur.
        if voice?.gender != .male {
            utterance.pitchMultiplier = 0.68
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        }
        await withCheckedContinuation { continuation in
            waiting = (ObjectIdentifier(utterance), continuation)
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        token = UUID()
        synthesizer.stopSpeaking(at: .immediate)
        player?.stop()
        player = nil
        let pending = waiting
        waiting = nil
        pending?.continuation.resume()
    }

    private func finished(_ id: ObjectIdentifier) {
        guard let pending = waiting, pending.id == id else { return }
        waiting = nil
        pending.continuation.resume()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.finished(id) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.finished(id) }
    }
}

/// Gemini'nin metinden sese modelleri. Yanıt biçimi değişse de sesi bulur.
enum GeminiVoice {
    static let voices = ["Charon", "Orus", "Iapetus", "Algenib", "Rasalgethi", "Alnilam"]
    private static let models = ["gemini-3.8-flash-tts", "gemini-3.8-flash-lite-tts", "gemini-3.1-flash-tts-preview"]
    private static let style = "Sakin, ölçülü, resmi ve kendinden emin; zarif bir uşak gibi, hafif esprili. Türkçe."
    /// Kota dolunca bir süre denenmez; her yanıtta beklememek için.
    @MainActor private static var pausedUntil = Date.distantPast

    @MainActor
    static func synthesize(_ text: String, voice: String, key: String) async throws -> Data {
        guard Date() > pausedUntil else { throw JarvisError("ücretsiz ses sınırı doldu") }
        let base = "https://generativelanguage.googleapis.com/v1beta"
        var problem = "ses modeli bulunamadı"
        for model in models {
            let interaction: JSON = [
                "model": model,
                "input": [["type": "user_input", "content": [[
                    "type": "text", "text": text,
                    "annotations": [["type": "speech_metadata", "style": style]]
                ]]]],
                "response_format": ["type": "audio"],
                "generation_config": ["speech_config": [["voice": voice]]]
            ]
            let classic: JSON = [
                "contents": [["parts": [["text": "\(style) Şunu oku: \(text)"]]]],
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]]
                ]
            ]
            for (address, body) in [("\(base)/interactions", interaction), ("\(base)/models/\(model):generateContent", classic)] {
                guard let url = URL(string: address) else { continue }
                var request = URLRequest(url: url, timeoutInterval: 25)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200, let json = try? JSONSerialization.jsonObject(with: data),
                   let (base64, mime) = findAudio(in: json), let audio = Data(base64Encoded: base64) {
                    return wav(audio, mime: mime)
                }
                if status == 429 {
                    pausedUntil = Date().addingTimeInterval(600)
                    throw JarvisError("ücretsiz ses sınırı doldu")
                }
                if status == 401 || status == 403 { throw JarvisError("anahtar ses modeline erişemiyor") }
                problem = "kod \(status)"
            }
        }
        pausedUntil = Date().addingTimeInterval(600)
        throw JarvisError(problem)
    }

    /// JSON içinde base64 ses verisini arar: {"type":"audio","data":…} veya {"inlineData":{"mimeType","data"}}.
    static func findAudio(in value: Any) -> (String, String)? {
        if let dict = value as? JSON {
            if let inline = (dict["inlineData"] ?? dict["inline_data"]) as? JSON, let data = inline["data"] as? String {
                return (data, (inline["mimeType"] ?? inline["mime_type"]) as? String ?? "")
            }
            if dict["type"] as? String == "audio", let data = dict["data"] as? String {
                return (data, (dict["mime_type"] ?? dict["mimeType"]) as? String ?? "")
            }
            for item in dict.values { if let found = findAudio(in: item) { return found } }
        } else if let list = value as? [Any] {
            for item in list { if let found = findAudio(in: item) { return found } }
        }
        return nil
    }

    /// Başlıksız 16 bit PCM gelirse WAV başlığı ekler.
    static func wav(_ audio: Data, mime: String) -> Data {
        if audio.prefix(4) == Data("RIFF".utf8) { return audio }
        let rate = UInt32(mime.range(of: "rate=(\\d+)", options: .regularExpression)
            .flatMap { Int(mime[$0].dropFirst(5)) } ?? 24_000)
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); add(UInt32(36 + audio.count))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); add(UInt32(16))
        add(UInt16(1)); add(UInt16(1)); add(rate); add(rate * 2); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); add(UInt32(audio.count))
        data.append(audio)
        return data
    }
}
