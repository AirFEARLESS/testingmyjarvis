import Foundation

typealias JSON = [String: Any]

struct JarvisError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct GeminiClient {
    let apiKey: String
    let model: String

    /// Seçilen modelin kotası dolduğunda veya model kaldırıldığında sırayla denenir.
    private static let fallbacks = ["gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite"]

    /// Modelin "content" nesnesini olduğu gibi döndürür. Gemini, araç çağrılarındaki
    /// düşünce imzalarının değiştirilmeden geri gönderilmesini ister.
    func generate(contents: [JSON], system: String, tools: [JSON]) async throws -> JSON {
        var body: JSON = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": contents
        ]
        if !tools.isEmpty { body["tools"] = [["functionDeclarations": tools]] }
        let data = try JSONSerialization.data(withJSONObject: body)

        var lastError = JarvisError("Yapay zekâ servisine ulaşılamadı.")
        for name in [model] + Self.fallbacks.filter({ $0 != model }) {
            let (status, json) = try await post(data, model: name)
            if status == 200 {
                guard let candidate = (json["candidates"] as? [JSON])?.first,
                      let content = candidate["content"] as? JSON,
                      let parts = content["parts"] as? [JSON], !parts.isEmpty else {
                    throw JarvisError("Yapay zekâ boş yanıt verdi. Farklı bir şekilde sorabilirsin.")
                }
                return content
            }
            let detail = (json["error"] as? JSON)?["message"] as? String ?? "Kod \(status)"
            switch status {
            case 429: lastError = JarvisError("Ücretsiz kullanım sınırı doldu. Biraz bekleyip tekrar dene.")
            case 404: lastError = JarvisError("\(name) modeli bulunamadı. Ayarlardan model adını değiştir.")
            case 500...599: lastError = JarvisError("Yapay zekâ servisi şu an yoğun. Tekrar dene.")
            default: throw JarvisError("Gemini hatası: \(detail)")
            }
        }
        throw lastError
    }

    private func post(_ data: Data, model: String) async throws -> (Int, JSON) {
        guard let safe = model.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._"))),
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(safe):generateContent") else {
            throw JarvisError("Model adı geçersiz.")
        }
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = data
        let (reply, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: reply)) as? JSON ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, json)
    }
}
