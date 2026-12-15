import AVFoundation

let VOICES: [(name: String, id: String)] = [
    ("James · English butler", "xru6qZB94sJdkyqP12qN"),
    ("Julian · deep, rich, mature", "7p1Ofvcwsv7UBPoFNcpI"),
    ("Hayes · calm British assistant", "sIivXWc5MTlPIP3kJXhg"),
    ("Joe · calm, authoritative", "qxePw1S1QmBgjlU3GIy5"),
    ("Artaius · calm, neutral British", "b7MDAvO8w5EIC2H7xdXI"),
    ("Daniel · broadcaster", "onwK4e9ZLuTAKqWW03F9"),
    ("Alice · British, clear (female)", "Xb7hH8MSUJpSbSDYk0k2"),
    ("George · natural British, free, on this Mac", "george"),
    ("Mac voice (offline)", "system"),
]

// Multilingual v2 sounds far more human than Flash for ~0.6 s per sentence (sentences overlap
// with playback, so it barely shows); v3 is richer still but ~2.6 s, too slow to converse.
let TTS_MODEL = "eleven_multilingual_v2"

// Which voice speaks. ElevenLabs lets free accounts use only some voices, and retires others, so
// the chosen one is tried with the user's key and swapped for one that works if it's refused.
enum Voices {
    enum Engine: Equatable { case eleven, george, mac }
    // With nothing chosen: ElevenLabs if there's a key, else George if he's here, else the Mac.
    static func engine(_ chosen: String, key: Bool, george: Bool) -> Engine {
        if chosen == "system" { return .mac }
        if chosen != "george", key { return .eleven }
        return george ? .george : .mac
    }
    // The id to show as picked in Settings.
    @MainActor static var shown: String {
        let c = UserDefaults.standard.string(forKey: "voiceId") ?? VOICES[0].id
        switch engine(c, key: envValue("ELEVENLABS_API_KEY") != nil, george: George.shared.ready) { case .eleven: return c; case .george: return "george"; case .mac: return "system" }
    }

    struct Found: Equatable { let id: String; let name: String; let british: Bool }

    // The best voice already on this Mac: a natural one in any English before a basic British one.
    static func mac(_ all: [AVSpeechSynthesisVoice] = AVSpeechSynthesisVoice.speechVoices()) -> AVSpeechSynthesisVoice? {
        all.filter { $0.language.hasPrefix("en") && !$0.identifier.contains("eloquence") && !$0.identifier.contains("speech.synthesis") }
            .max { score($0) < score($1) } ?? AVSpeechSynthesisVoice(language: "en-GB")
    }
    static func score(quality: Int, language: String) -> Int { quality * 10 + (language == "en-GB" ? 1 : 0) }
    private static func score(_ v: AVSpeechSynthesisVoice) -> Int { score(quality: v.quality.rawValue, language: v.language) }
    static var macIsBasic: Bool { mac()?.quality == .default }

    static func parse(_ json: [String: Any]) -> [Found] {
        (json["voices"] as? [[String: Any]] ?? []).compactMap { v in
            guard let id = v["voice_id"] as? String, let name = v["name"] as? String else { return nil }
            let accent = (v["labels"] as? [String: Any])?["accent"] as? String ?? ""
            return Found(id: id, name: name.components(separatedBy: " - ").first ?? name, british: accent.lowercased().contains("british"))
        }
    }
    // The chosen voice first, then British ones, then the rest; a handful at most.
    static func order(chosen: String, _ found: [Found]) -> [Found] {
        let rest = found.filter { $0.id != chosen }
        return Array(([Found(id: chosen, name: "", british: false)] + rest.filter(\.british) + rest.filter { !$0.british }).prefix(8))
    }

    enum Outcome: Equatable { case works, refused, badKey, noCredit, offline }
    static func read(status: Int, body: String) -> Outcome {
        if status == 200 { return .works }
        if body.contains("quota_exceeded") { return .noCredit }
        if status == 401 { return .badKey }
        return status == 0 || status == 429 || status >= 500 ? .offline : .refused
    }

    private static func get(_ path: String, _ key: String, body: [String: Any]? = nil) async -> (Int, Data) {
        guard let url = URL(string: "https://api.elevenlabs.io/v1/\(path)") else { return (0, Data()) }
        var r = URLRequest(url: url)
        r.timeoutInterval = 8
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "content-type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (d, resp) = try? await URLSession.shared.data(for: r) else { return (0, Data()) }
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
    }
    private static func attempt(_ id: String, _ key: String) async -> Outcome {
        let (s, d) = await get("text-to-speech/\(id)", key, body: ["text": "Hi", "model_id": TTS_MODEL])
        return read(status: s, body: s == 200 ? "" : String(decoding: d.prefix(2000), as: UTF8.self))
    }

    // Finds a voice this key may use and keeps it. ok is false when ElevenLabs can't be used at all.
    @MainActor static func settle() async -> (ok: Bool, changed: Bool, said: String) {
        guard let key = envValue("ELEVENLABS_API_KEY") else { return (false, false, "There's no ElevenLabs key saved yet.") }
        let d = UserDefaults.standard
        let chosen = d.string(forKey: "voiceId") ?? VOICES[0].id
        guard chosen != "system", chosen != "george" else { return (true, false, "Saved. Pick a voice in Settings to use it.") }
        var first = await attempt(chosen, key)
        if first == .offline { first = await attempt(chosen, key) }
        switch first {
        case .works: return (true, false, "It works.")
        case .badKey: return (false, false, "ElevenLabs didn't accept that key. Check it, and that it's allowed to use text to speech.")
        case .noCredit: return (false, false, "That ElevenLabs account has no credits left this month, so you'll hear the Mac voice.")
        case .offline: return (false, false, "Couldn't reach ElevenLabs just now. The key is saved.")
        case .refused: break
        }
        let (_, data) = await get("voices", key)
        let found = parse((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        for v in order(chosen: chosen, found).dropFirst() where await attempt(v.id, key) == .works {
            d.set(v.id, forKey: "voiceId")
            d.set(v.name, forKey: "voiceName")
            log("voice: \(chosen) refused, using \(v.id)")
            return (true, true, "It works. Your ElevenLabs plan doesn't include the usual voice, so I'll use \(v.name).")
        }
        return (false, false, "The key works, but that account has no voice Wingsuit can use. You'll hear the Mac voice.")
    }
}
