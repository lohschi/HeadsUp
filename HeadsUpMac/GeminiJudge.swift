import AVFoundation
import Foundation

/// Gemini's answer for one short clip.
struct GeminiVerdict: Codable, Equatable {
    /// Should the person be told at all?
    var relevant: Bool
    /// One of SoundCategory's raw values.
    var category: String
    /// Two to four words for the overlay, for example "Doorbell" or "Smoke alarm".
    var label: String
    /// "info", "important" or "urgent".
    var urgency: String
    /// "near", "in the room", "another room", "outside" or "unknown".
    var distance: String
    var confidence: Double
    /// One short sentence, shown in the menu only.
    var reason: String
}

enum GeminiError: LocalizedError {
    case noKey
    case http(Int, String)
    case badResponse(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .noKey: return "No API key"
        case .http(let code, let message): return "HTTP \(code): \(message)"
        case .badResponse(let text): return "Unexpected answer: \(text)"
        case .network(let message): return message
        }
    }

    /// The key itself was refused (as opposed to a busy server or a network problem).
    var isKeyProblem: Bool {
        if case .http(let code, let message) = self {
            return code == 401 || code == 403 || (code == 400 && message.localizedCaseInsensitiveContains("api key"))
        }
        return false
    }

    var isRateLimit: Bool {
        if case .http(let code, _) = self { return code == 429 }
        return false
    }
}

/// Asks Gemini what a short clip of audio is and whether a deaf or hard-of-hearing person at the Mac should be told.
///
/// Uses the stable `generateContent` REST endpoint with the clip as inline 16 kHz mono WAV (about 100 KB for
/// 3 seconds, roughly 100 audio tokens) and a JSON schema for the answer. The key is sent in the `x-goog-api-key`
/// header, never in the URL.
final class GeminiJudge {
    static let defaultModel = "gemini-3.5-flash-lite"
    private static let endpoint = "https://generativelanguage.googleapis.com/v1beta/models/"

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Sends a tiny text request, to check the key and the model name.
    func check(key: String, model: String) async -> Result<String, GeminiError> {
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": "Reply with the single word OK."]]]],
            "generationConfig": ["maxOutputTokens": 64, "temperature": 0],
        ]
        do {
            let json = try await post(body, key: key, model: model)
            return .success(Self.text(in: json)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "OK")
        } catch let error as GeminiError {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    func judge(samples: [Float], sampleRate: Double, localHint: String?, outputPlaying: Bool, scene: String? = nil,
               key: String, model: String) async throws -> GeminiVerdict {
        guard let wav = Self.wav16k(samples: samples, sampleRate: sampleRate) else { throw GeminiError.badResponse("could not encode audio") }
        let body: [String: Any] = [
            "contents": [[
                "role": "user",
                "parts": [
                    ["text": Self.prompt(localHint: localHint, outputPlaying: outputPlaying, scene: scene)],
                    ["inline_data": ["mime_type": "audio/wav", "data": wav.base64EncodedString()]],
                ],
            ]],
            "generationConfig": [
                "responseMimeType": "application/json",
                "responseSchema": Self.schema,
                "temperature": 0,
                "maxOutputTokens": 1024,
            ],
        ]
        let json = try await post(body, key: key, model: model)
        guard let text = Self.text(in: json) else {
            let feedback = (json["promptFeedback"] as? [String: Any])?["blockReason"] as? String
            throw GeminiError.badResponse(feedback ?? "no text in the answer")
        }
        return try Self.decodeVerdict(text)
    }

    // MARK: Request

    private func post(_ body: [String: Any], key: String, model: String) async throws -> [String: Any] {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: Self.endpoint + (trimmedModel.isEmpty ? Self.defaultModel : trimmedModel) + ":generateContent") else {
            throw GeminiError.badResponse("bad model name")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw GeminiError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            let err = json["error"] as? [String: Any]
            let message = (err?["message"] as? String) ?? String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw GeminiError.http(status, message)
        }
        return json
    }

    private static func text(in json: [String: Any]) -> String? {
        guard let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return nil }
        // Skip thought summaries if the model sends any; the answer is the last text part.
        return parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.last
    }

    static func decodeVerdict(_ text: String) throws -> GeminiVerdict {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Tolerate a fenced or chatty answer: take the outermost {...}.
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}") { body = String(body[start...end]) }
        guard let data = body.data(using: .utf8), let verdict = try? JSONDecoder().decode(GeminiVerdict.self, from: data) else {
            throw GeminiError.badResponse(String(text.prefix(120)))
        }
        return verdict
    }

    // MARK: Prompt and schema

    static func prompt(localHint: String?, outputPlaying: Bool, scene: String? = nil) -> String {
        var lines = [
            "You are the ears of a deaf or hard-of-hearing person who is working at a computer.",
            "Listen to this short clip from the computer's microphone and decide whether they should get a small on-screen notice.",
            "",
            "Tell them about (relevant = true): doorbell; knocking; a door opening or slamming nearby; alarms (smoke, CO, alarm clock, timer); a phone ringing;",
            "someone speaking to them or calling out; screaming; a baby crying; a dog barking; a cat meowing loudly; appliance beeps (kettle, microwave, washing machine, oven);",
            "sirens; car horns; glass breaking; a loud bang, crash or fall; water left running.",
            "Do NOT tell them about (relevant = false): keyboard typing, mouse clicks, their own movements, coughing or breathing, fans, air conditioning, hum,",
            "steady traffic, rain, rustling, quiet background chatter far away, and music, videos, podcasts, games or calls coming out of the computer's speakers.",
            "If it is unclear, answer relevant = false, unless it could be an emergency (alarm, scream, glass, crash, siren).",
            "",
            "category: the best match from the list. label: 2 to 4 plain words for the notice, e.g. \"Doorbell\", \"Smoke alarm\", \"Someone calling you\", \"Kettle beeping\".",
            "urgency: urgent for possible emergencies, important for things they should react to soon, info otherwise.",
            "distance: your best guess from loudness and echo: near, in the room, another room, outside, or unknown.",
            "reason: one short sentence on what you heard.",
        ]
        if let localHint { lines.append("The on-device detector suggested: \(localHint).") }
        if let scene { lines.append(scene) }
        lines.append(outputPlaying
            ? "Note: the computer is playing audio right now, so media sounds are likely in the clip."
            : "The computer is not playing any audio right now.")
        return lines.joined(separator: "\n")
    }

    static let schema: [String: Any] = [
        "type": "OBJECT",
        "properties": [
            "relevant": ["type": "BOOLEAN"],
            // Fire, CO and battery alarms come only from the beep-pattern detector, never from Gemini alone.
            "category": ["type": "STRING", "enum": SoundCategory.allCases.filter { !$0.patternOnly }.map(\.rawValue)],
            "label": ["type": "STRING"],
            // Emergency is set by the app (alarm pattern), not by Gemini.
            "urgency": ["type": "STRING", "enum": [Urgency.info, .important, .urgent].map(\.rawValue)],
            "distance": ["type": "STRING", "enum": ["near", "in the room", "another room", "outside", "unknown"]],
            "confidence": ["type": "NUMBER"],
            "reason": ["type": "STRING"],
        ],
        "required": ["relevant", "category", "label", "urgency", "distance", "confidence", "reason"],
        "propertyOrdering": ["relevant", "category", "label", "urgency", "distance", "confidence", "reason"],
    ]

    // MARK: Audio encoding

    /// 16 kHz, 16-bit mono WAV. Gemini downsamples to 16 kHz anyway, so this keeps requests small.
    static func wav16k(samples: [Float], sampleRate: Double) -> Data? {
        guard !samples.isEmpty,
              let inFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }

        let capacity = AVAudioFrameCount(Double(samples.count) * 16000 / sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, let pcm = output.int16ChannelData else { return nil }
        let count = Int(output.frameLength)

        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(UInt32(count * 2))
        data.append(Data(bytes: pcm[0], count: count * 2))
        return data
    }
}
