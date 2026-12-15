import Foundation

// ElevenLabs Scribe v2 Realtime over a WebSocket: far more robust than on-device recognition at a
// distance and in noise. Opened only for a request the user started (hotkey, orb, follow-up window)
// and closed as soon as it's sent; on-device recognition takes over if it fails.
final class CloudEars {
    var onText: (String) -> Void = { _ in }
    var onFail: (String) -> Void = { _ in }
    private let queue = DispatchQueue(label: "wingsuit.cloud-ears")
    private var task: URLSessionWebSocketTask?
    private var pending = Data()
    private var committed = ""
    private var generation = 0
    private(set) var open = false

    // Names the recogniser should expect; add your own.
    static let keyterms = ["Wilco", "Wingsuit", "Slack", "Chrome", "YouTube", "WhatsApp", "Finder", "Outlook", "Notion", "Jira", "Confluence"]

    func start(preroll: [Int16]) {
        queue.async { [self] in
            closeNow()
            guard let key = envValue("ELEVENLABS_API_KEY") else { return }
            var c = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime")!
            c.queryItems = [
                URLQueryItem(name: "model_id", value: "scribe_v2_realtime"),
                URLQueryItem(name: "audio_format", value: "pcm_16000"),
                URLQueryItem(name: "commit_strategy", value: "vad"),
                URLQueryItem(name: "vad_silence_threshold_secs", value: "0.7"),
                URLQueryItem(name: "language_code", value: "en"),
            ] + CloudEars.keyterms.map { URLQueryItem(name: "keyterms", value: $0) }
            var req = URLRequest(url: c.url!)
            req.setValue(key, forHTTPHeaderField: "xi-api-key")
            let t = URLSession.shared.webSocketTask(with: req)
            task = t
            generation += 1
            committed = ""
            open = true
            pending = preroll.withUnsafeBufferPointer { Data(buffer: $0) }
            t.resume()
            receive(t, generation)
            flush()
            log("cloud ears: open")
        }
    }

    // 16 kHz, 16-bit mono; sent in ~100 ms chunks.
    func feed(_ samples: UnsafeBufferPointer<Int16>) {
        let data = Data(buffer: samples)
        queue.async { [self] in
            guard open else { return }
            pending.append(data)
            if pending.count >= 3200 { flush() }
        }
    }

    func close() { queue.async { [self] in closeNow() } }

    private func closeNow() {
        guard let t = task else { return }
        open = false
        task = nil
        t.cancel(with: .normalClosure, reason: nil)
        log("cloud ears: closed")
    }

    private func flush() {
        guard let t = task, !pending.isEmpty else { return }
        let msg: [String: Any] = ["message_type": "input_audio_chunk", "audio_base_64": pending.base64EncodedString(), "commit": false, "sample_rate": 16000]
        pending = Data()
        guard let json = try? JSONSerialization.data(withJSONObject: msg), let s = String(data: json, encoding: .utf8) else { return }
        t.send(.string(s)) { _ in }
    }

    private func receive(_ t: URLSessionWebSocketTask, _ gen: Int) {
        t.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard gen == self.generation, self.open else { return }
                switch result {
                case .failure(let error):
                    self.open = false
                    self.onFail(error.localizedDescription)
                case .success(let message):
                    if case .string(let s) = message { self.handle(s) }
                    self.receive(t, gen)
                }
            }
        }
    }

    private func handle(_ s: String) {
        guard let m = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any], let type = m["message_type"] as? String else { return }
        let text = (m["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        switch type {
        case "partial_transcript":
            if !text.isEmpty { onText([committed, text].filter { !$0.isEmpty }.joined(separator: " ")) }
        case "committed_transcript":
            if !text.isEmpty {
                committed = [committed, text].filter { !$0.isEmpty }.joined(separator: " ")
                onText(committed)
            }
        case "session_started", "warning", "committed_transcript_with_timestamps", "edited_transcript":
            break
        default:
            if let error = m["error"] as? String {
                open = false
                onFail("\(type): \(error)")
            }
        }
    }
}
