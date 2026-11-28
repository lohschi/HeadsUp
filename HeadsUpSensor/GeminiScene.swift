import AVFoundation
import Foundation

/// What Gemini heard in one clip: every sound, what was said, and whether a vehicle is running.
struct SceneReport: Codable, Equatable {
    struct Sound: Codable, Equatable, Hashable {
        /// Two to four words, for example "Water running" or "People talking".
        var label: String
        /// One of `GeminiScene.categories`.
        var category: String
        /// "faint", "clear" or "loud".
        var loudness: String
        /// "near", "far" or "unknown".
        var distance: String
        /// A HeadsUp `SoundKind` raw value when the sound is one of those (siren, horn, …), otherwise "none".
        var kind: String
    }

    struct Speech: Codable, Equatable {
        var present: Bool
        /// Language of the words, for example "German" or "English".
        var language: String
        /// The words as spoken, not translated. Empty without speech.
        var transcript: String
    }

    var sounds: [Sound]
    var speech: Speech
    /// A running engine, or the road noise of a moving vehicle.
    var engineOrRoadNoise: Bool
    /// One short sentence about the scene.
    var summary: String

    enum CodingKeys: String, CodingKey {
        case sounds, speech, summary
        case engineOrRoadNoise = "engine_or_road_noise"
    }
}

/// Asks Gemini to describe everything audible in a short clip from the sensor box: all sounds (background too),
/// a transcript of any speech, and whether an engine or road noise is there (for "Driving").
///
/// Same request style as HeadsUpMac/GeminiJudge.swift: the stable `generateContent` REST endpoint, the clip as inline
/// 16 kHz mono WAV, a JSON schema for the answer, and the key only in the `x-goog-api-key` header, never in the URL.
/// Note: this sends audio to Google. The sensor's screen says so while a key is set.
final class GeminiScene {
    /// Flash-lite answers a 3 s clip in about 1.3 s, a 6 s clip in about 1.5 s. (gemini-3.5-flash timed out after 20 s in a test: a thinking
    /// model, too slow for a clip every few seconds.)
    static let models = ["gemini-3.5-flash-lite"]
    static let defaultModel = models[0]
    static let categories = ["engine", "road", "vehicle", "siren_alarm", "horn", "speech", "music", "water", "wind_weather",
                             "animal", "nature", "household", "machine_tool", "impact", "electronic", "other"]
    private static let endpoint = "https://generativelanguage.googleapis.com/v1beta/models/"

    enum Failure: LocalizedError {
        case http(Int, String)
        case badResponse(String)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .http(let code, let message): return "HTTP \(code): \(message)"
            case .badResponse(let text): return "Unexpected answer: \(text)"
            case .network(let message): return message
            }
        }

        /// The key was refused, as opposed to a busy server or a network problem.
        var isKeyProblem: Bool {
            guard case .http(let code, let message) = self else { return false }
            return code == 401 || code == 403 || (code == 400 && message.localizedCaseInsensitiveContains("api key"))
        }

        var isRateLimit: Bool {
            if case .http(let code, _) = self { return code == 429 }
            return false
        }
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// A tiny text request, to check the key and the model.
    func check(key: String, model: String) async -> Result<Void, Failure> {
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": "Reply with the single word OK."]]]],
            "generationConfig": ["maxOutputTokens": 16, "temperature": 0],
        ]
        do {
            _ = try await post(body, key: key, model: model)
            return .success(())
        } catch let error as Failure {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    /// Describes one clip. `previous` is the last summary, so labels stay consistent from clip to clip.
    func analyze(samples: [Float], sampleRate: Double, previous: String?, key: String, model: String) async throws -> SceneReport {
        guard let wav = Self.wav16k(samples: samples, sampleRate: sampleRate) else { throw Failure.badResponse("could not encode audio") }
        let seconds = Double(samples.count) / sampleRate
        let body: [String: Any] = [
            "contents": [[
                "role": "user",
                "parts": [
                    ["text": Self.prompt(seconds: seconds, previous: previous)],
                    ["inline_data": ["mime_type": "audio/wav", "data": wav.base64EncodedString()]],
                ],
            ]],
            "generationConfig": [
                "responseMimeType": "application/json",
                "responseSchema": Self.schema,
                "temperature": 0,
                "maxOutputTokens": 2048,
            ],
        ]
        let json = try await post(body, key: key, model: model)
        guard let text = Self.text(in: json) else {
            let feedback = (json["promptFeedback"] as? [String: Any])?["blockReason"] as? String
            throw Failure.badResponse(feedback ?? "no text in the answer")
        }
        do {
            return try JSONDecoder().decode(SceneReport.self, from: Data(text.utf8))
        } catch {
            throw Failure.badResponse(String(text.prefix(200)))
        }
    }

    // MARK: Prompt and schema

    static func prompt(seconds: Double, previous: String?) -> String {
        var p = """
        This is a \(Int(seconds.rounded()))-second audio clip from a microphone placed in a car or a room. It is for a \
        deaf person who wants to know everything that can be heard around them.

        1. List every distinct sound you can hear, including quiet background sounds: engine, road or tyre noise, \
        traffic, sirens, horns, people talking, shouting, music, radio, water running, rain, wind, birds, dogs, doors, \
        footsteps, keyboard, beeps, and anything else. One entry per sound source. People speaking are an entry too \
        (for example "Woman speaking"). Continuous background noise counts as well: if you hear a hum, rumble, hiss or \
        drone, list it, with your best guess of its source (for example "Engine rumble" or "Low hum"). Do not invent \
        sounds; only if it is truly silent, return an empty list.
           - label: 2 to 4 words in English, for example "Water running" or "Two people talking".
           - category: the closest category.
           - loudness: faint, clear or loud.
           - distance: near, far or unknown.
           - kind: one of the listed values when the sound is exactly that (siren, train horn = train, screeching \
        tyres = screech, car horn = horn, reversing beeps = reversing, bicycle bell = bike, shout, people = a group of \
        people talking, turn signal = turnSignal, warning chime = chime, engine knocking = engineKnock, someone calling \
        for help = help), otherwise none.
        2. If anyone speaks, transcribe the words exactly as spoken, in the original language (do not translate), \
        and name the language in English (for example "German"). If speech is audible but the words can't be understood, write "(unclear)".
        3. engine_or_road_noise: true if a running engine or the road noise of a moving vehicle is audible.
        4. summary: one short sentence describing the scene.
        """
        if let previous, !previous.isEmpty {
            p += "\n\nThe previous clip, just before this one, was summarised as: \"\(previous)\". Use the same labels for the same sounds."
        }
        return p
    }

    static let schema: [String: Any] = [
        "type": "OBJECT",
        "properties": [
            "sounds": [
                "type": "ARRAY",
                "items": [
                    "type": "OBJECT",
                    "properties": [
                        "label": ["type": "STRING"],
                        "category": ["type": "STRING", "enum": categories],
                        "loudness": ["type": "STRING", "enum": ["faint", "clear", "loud"]],
                        "distance": ["type": "STRING", "enum": ["near", "far", "unknown"]],
                        "kind": ["type": "STRING", "enum": SoundKind.allCases.map(\.rawValue) + ["none"]],
                    ],
                    "required": ["label", "category", "loudness", "distance", "kind"],
                    "propertyOrdering": ["label", "category", "loudness", "distance", "kind"],
                ],
            ],
            "speech": [
                "type": "OBJECT",
                "properties": [
                    "present": ["type": "BOOLEAN"],
                    "language": ["type": "STRING"],
                    "transcript": ["type": "STRING"],
                ],
                "required": ["present", "language", "transcript"],
                "propertyOrdering": ["present", "language", "transcript"],
            ],
            "engine_or_road_noise": ["type": "BOOLEAN"],
            "summary": ["type": "STRING"],
        ],
        "required": ["sounds", "speech", "engine_or_road_noise", "summary"],
        "propertyOrdering": ["sounds", "speech", "engine_or_road_noise", "summary"],
    ]

    // MARK: Request

    private func post(_ body: [String: Any], key: String, model: String) async throws -> [String: Any] {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: Self.endpoint + (name.isEmpty ? Self.defaultModel : name) + ":generateContent") else {
            throw Failure.badResponse("bad model name")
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
            throw Failure.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            let err = json["error"] as? [String: Any]
            let message = (err?["message"] as? String) ?? String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw Failure.http(status, message)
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

    /// 16 kHz, 16-bit mono WAV (as GeminiJudge.wav16k). Gemini works at 16 kHz anyway, so requests stay small.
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

/// "Driving" from the engine flag of the last clips: on when an engine or road noise was heard in most of the last
/// two minutes, off after a minute without it. The sounds list keeps running either way.
struct DrivingDetector {
    /// How far back to look, how much of it must be covered by clips, and how much of that must have an engine.
    static let window: TimeInterval = 120
    static let minCoverage: TimeInterval = 100
    static let startShare = 0.6
    static let stopAfter: TimeInterval = 60

    private var samples: [(time: TimeInterval, engine: Bool)] = []
    private(set) var since: TimeInterval?

    var isDriving: Bool { since != nil }

    mutating func add(engine: Bool, at t: TimeInterval) {
        samples.append((t, engine))
        samples.removeAll { t - $0.time > Self.window }
        if since == nil {
            let covered = t - (samples.first?.time ?? t)
            if covered >= Self.minCoverage && engineShare >= Self.startShare {
                since = samples.first(where: \.engine)?.time ?? t
            }
        } else if let last = samples.last(where: \.engine)?.time, t - last <= Self.stopAfter {
            // still driving
        } else {
            since = nil
        }
    }

    /// Share of the clips in the window with an engine, 0…1.
    var engineShare: Double {
        samples.isEmpty ? 0 : Double(samples.filter(\.engine).count) / Double(samples.count)
    }

    /// Seconds of the window that clips covered so far (up to the window length).
    func covered(now: TimeInterval) -> TimeInterval { min(Self.window, now - (samples.first?.time ?? now)) }
}
