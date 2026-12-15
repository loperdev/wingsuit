import Foundation

// Typed micro-decisions with calibrated probabilities ("System One" questions): state in, a choice
// or score out, never free text. Backed by Claude Haiku with structured outputs today; the shape
// matches TypeSafe's Jev (Choice / Score + probabilities + confidence) so a faster backend can be
// swapped in without touching callers. Every call has a hard timeout and returns nil on failure:
// callers must treat nil as "no opinion" and do the permissive thing.
struct Decision {
    let choice: String
    let probabilities: [String: Double]
    let confidence: Double
    func probability(of option: String) -> Double { probabilities[option] ?? (choice == option ? confidence : 0) }
}

final class Decide {
    static let shared = Decide()
    private var model: String { ProcessInfo.processInfo.environment["WINGSUIT_DECIDE_MODEL"] ?? LLM.provider.fast }
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 5
        return URLSession(configuration: c)
    }()

    // The API compiles a new answer format on first use (~1 s extra, cached for a day): do it at launch.
    func warmUp() {
        Task { _ = await choice(state: "warm-up", question: "Pick a.", options: ["a", "b"]) }
    }

    func choice(state: String, question: String, options: [String], timeout: TimeInterval = 4) async -> Decision? {
        guard let key = apiKey(), options.count >= 2 else { return nil }
        var probs: [String: Any] = [:]
        for o in options { probs[o] = ["type": "number"] }
        let schema: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["choice", "probabilities", "confidence"],
            "properties": [
                "choice": ["type": "string", "enum": options],
                "probabilities": ["type": "object", "additionalProperties": false, "required": options, "properties": probs],
                "confidence": ["type": "number"],
            ],
        ]
        let system = "You are a calibrated classifier. Answer the question about the state with one of the allowed options. probabilities must sum to 1 and reflect genuine uncertainty; confidence is the probability of your chosen option. No explanation."
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 200,
            "system": system,
            "messages": [["role": "user", "content": "[State]\n\(state)\n\n[Question]\n\(question)"]],
            "thinking": ["type": "disabled"],
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
        ]
        guard let json = await call(key: key, body: body, timeout: timeout),
              let choice = json["choice"] as? String, options.contains(choice) else { return nil }
        let p = (json["probabilities"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
        let conf = (json["confidence"] as? NSNumber)?.doubleValue ?? p[choice] ?? 0.5
        return Decision(choice: choice, probabilities: p, confidence: min(1, max(0, conf)))
    }

    // 0…1 answer to "how much is this …?" questions (risk, completeness).
    func score(state: String, question: String, timeout: TimeInterval = 4) async -> Double? {
        guard let key = apiKey() else { return nil }
        let schema: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["score"], "properties": ["score": ["type": "number"]]]
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 60,
            "system": "You are a calibrated scorer. Answer with a score from 0 to 1 as asked. No explanation.",
            "messages": [["role": "user", "content": "[State]\n\(state)\n\n[Question]\n\(question)"]],
            "thinking": ["type": "disabled"],
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
        ]
        guard let json = await call(key: key, body: body, timeout: timeout), let s = (json["score"] as? NSNumber)?.doubleValue else { return nil }
        return min(1, max(0, s))
    }

    private func call(key: String, body: [String: Any], timeout: TimeInterval) async -> [String: Any]? {
        if !LLM.native {
            var b = body
            let shape = ((body["output_config"] as? [String: Any])?["format"] as? [String: Any])?["schema"] ?? [:]
            let s = (try? JSONSerialization.data(withJSONObject: shape)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            b["system"] = "\(body["system"] ?? "") Reply with JSON only, matching this schema: \(s)"
            guard let msg = try? await LLM.complete(b, timeout: timeout), let t = (msg["content"] as? [[String: Any]])?.first?["text"] as? String,
                  let i = t.firstIndex(of: "{"), let j = t.lastIndex(of: "}") else { return nil }
            return try? JSONSerialization.jsonObject(with: Data(t[i...j].utf8)) as? [String: Any]
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let t0 = Date()
        guard let (data, resp) = try? await session.data(for: req) else {
            log("decide: timed out / failed")
            return nil
        }
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = (msg["content"] as? [[String: Any]])?.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            log("decide: bad response \(String(decoding: data.prefix(200), as: UTF8.self))")
            return nil
        }
        log(String(format: "decide %.2fs: %@", Date().timeIntervalSince(t0), text))
        return json
    }
}
