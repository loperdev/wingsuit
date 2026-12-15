import Foundation

// Which model does the thinking. Claude is spoken to natively; everything else (OpenAI, OpenRouter,
// Groq, a model on this Mac through Ollama or LM Studio…) through the OpenAI chat format, with
// requests and replies translated here so the rest of Wingsuit only knows one shape.
enum LLM {
    struct Provider {
        let name: String
        let base: String
        let keyName: String   // "" needs none
        let title: String
        let fast: String
        let strong: String
    }

    static let all: [Provider] = [
        Provider(name: "anthropic", base: "https://api.anthropic.com/v1", keyName: "ANTHROPIC_API_KEY", title: "Claude", fast: "claude-haiku-5-5", strong: "claude-haiku-5-5"),
        Provider(name: "openai", base: "https://api.openai.com/v1", keyName: "OPENAI_API_KEY", title: "OpenAI", fast: "gpt-6.2-sol", strong: "gpt-6.2-sol"),
        Provider(name: "openrouter", base: "https://openrouter.ai/api/v1", keyName: "OPENROUTER_API_KEY", title: "OpenRouter", fast: "openai/gpt-6.2-sol", strong: "openai/gpt-6.2-sol"),
        Provider(name: "ollama", base: "http://localhost:11434/v1", keyName: "", title: "Ollama", fast: "qwen3", strong: "qwen3"),
        Provider(name: "lmstudio", base: "http://localhost:1234/v1", keyName: "", title: "LM Studio", fast: "local-model", strong: "local-model"),
        Provider(name: "custom", base: "", keyName: "WINGSUIT_API_KEY", title: "Another service", fast: "", strong: ""),
    ]

    private static func setting(_ env: String, _ key: String) -> String? {
        envValue(env) ?? UserDefaults.standard.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
    }

    // Named outright, else the first one there is a key for.
    private static var cached: Provider?
    static var provider: Provider {
        if let cached { return cached }
        let p = resolve()
        cached = p
        return p
    }
    static func reload() { cached = nil }

    private static func resolve() -> Provider {
        let chosen = setting("WINGSUIT_PROVIDER", "provider")
        let p = all.first { $0.name == chosen } ?? all.first { !$0.keyName.isEmpty && envValue($0.keyName) != nil } ?? all[0]
        return Provider(name: p.name, base: setting("WINGSUIT_BASE_URL", "baseURL") ?? p.base, keyName: p.keyName, title: p.title,
                        fast: setting("WINGSUIT_MODEL", "fastModel") ?? p.fast, strong: setting("WINGSUIT_ACT_MODEL", "strongModel") ?? p.strong)
    }

    // One tiny request, to say whether the key and model work. nil means they do.
    static func test() async -> String? {
        guard key != nil else { return "There's no key saved for this yet." }
        if native {
            guard let out = await askClaude(system: "Reply with OK.", user: "OK?", maxTokens: 20) else { return "Claude didn't accept that. Check the key, and that the account has credit." }
            return out.isEmpty ? "Claude gave an empty reply." : nil
        }
        do { _ = try await complete(["model": provider.fast, "max_tokens": 200, "system": "Reply with OK.", "messages": [["role": "user", "content": "OK?"]]], timeout: 25); return nil }
        catch { return error.localizedDescription }
    }
    static var native: Bool { provider.name == "anthropic" }
    // "" when the provider needs no key; nil when one is missing.
    static var key: String? { provider.keyName.isEmpty ? "" : envValue(provider.keyName) ?? (provider.name == "custom" ? "" : nil) }

    // Claude's computer toolset, spelled out for models that only know functions.
    private static let computer: [(String, String, [String: Any], [String])] = {
        let xy: [String: Any] = ["type": "array", "items": ["type": "integer"], "description": "[x, y] in the last screenshot's pixels"]
        let str: [String: Any] = ["type": "string"], num: [String: Any] = ["type": "number"]
        return [
            ("screenshot", "See the screen, with the front app's controls numbered.", [:], []),
            ("left_click", "Click a point. Only for things without a number.", ["coordinate": xy], ["coordinate"]),
            ("double_click", "Double-click a point.", ["coordinate": xy], ["coordinate"]),
            ("right_click", "Right-click a point.", ["coordinate": xy], ["coordinate"]),
            ("type", "Type text with the keyboard into what has focus.", ["text": str], ["text"]),
            ("key", "Press a key or shortcut, e.g. Return, cmd+s.", ["text": str], ["text"]),
            ("scroll", "Scroll at a point.", ["coordinate": xy, "scroll_direction": ["type": "string", "enum": ["up", "down", "left", "right"]], "scroll_amount": num], ["coordinate", "scroll_direction", "scroll_amount"]),
            ("wait", "Wait for the screen to settle.", ["duration": num], ["duration"]),
        ]
    }()
    static let computerNames = Set(computer.map(\.0))

    static func functions(_ tools: [[String: Any]]) -> [[String: Any]] {
        func f(_ n: String, _ d: String, _ p: Any) -> [String: Any] { ["type": "function", "function": ["name": n, "description": d, "parameters": p]] }
        return tools.flatMap { t -> [[String: Any]] in
            if let n = t["name"] as? String, let schema = t["input_schema"] { return [f(n, t["description"] as? String ?? "", schema)] }
            guard (t["type"] as? String)?.hasPrefix("computer_toolset") == true else { return [] }
            return computer.map { f($0.0, $0.1, ["type": "object", "properties": $0.2, "required": $0.3]) }
        }
    }

    private static func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        return (v as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    private static func images(_ v: Any?) -> [[String: Any]] {
        (v as? [[String: Any]] ?? []).compactMap { b in
            guard b["type"] as? String == "image", let s = b["source"] as? [String: Any], let d = s["data"] as? String else { return nil }
            return ["type": "image_url", "image_url": ["url": "data:\(s["media_type"] as? String ?? "image/jpeg");base64,\(d)"]]
        }
    }

    static func messages(_ history: [[String: Any]], system: String) -> [[String: Any]] {
        var out: [[String: Any]] = [["role": "system", "content": system]]
        for m in history {
            let blocks = m["content"] as? [[String: Any]]
            if m["role"] as? String == "assistant" {
                var a: [String: Any] = ["role": "assistant", "content": text(m["content"])]
                let calls = (blocks ?? []).filter { $0["type"] as? String == "tool_use" }.map { b -> [String: Any] in
                    let args = (try? JSONSerialization.data(withJSONObject: b["input"] ?? [:], options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    return ["id": b["id"] ?? "", "type": "function", "function": ["name": b["name"] ?? "", "arguments": args]]
                }
                if !calls.isEmpty { a["tool_calls"] = calls }
                out.append(a)
                continue
            }
            // Tool results can't carry pictures here, so a screenshot follows as the user's next message.
            var pictures: [[String: Any]] = []
            for b in blocks ?? [] where b["type"] as? String == "tool_result" {
                let t = text(b["content"])
                pictures += images(b["content"])
                out.append(["role": "tool", "tool_call_id": b["tool_use_id"] ?? "", "content": t.isEmpty ? (images(b["content"]).isEmpty ? "OK" : "The picture follows.") : t])
            }
            let words = blocks == nil ? text(m["content"]) : text(blocks!.filter { $0["type"] as? String == "text" })
            pictures += images(m["content"])
            if pictures.isEmpty { if !words.isEmpty { out.append(["role": "user", "content": words]) } }
            else { out.append(["role": "user", "content": [["type": "text", "text": words.isEmpty ? "The screen now:" : words]] + pictures]) }
        }
        return out
    }

    // Takes a Claude-shaped request, returns a Claude-shaped message.
    static func complete(_ body: [String: Any], timeout: TimeInterval = 60) async throws -> [String: Any] {
        func fail(_ s: String, _ code: Int = 0) -> NSError { NSError(domain: "Wingsuit", code: code, userInfo: [NSLocalizedDescriptionKey: s]) }
        guard let key, let url = URL(string: provider.base + "/chat/completions") else { throw fail("I need a key for \(provider.name) first.") }
        var req: [String: Any] = [
            "model": body["model"] ?? provider.fast,
            "messages": messages(body["messages"] as? [[String: Any]] ?? [], system: text(body["system"])),
            provider.name == "openai" ? "max_completion_tokens" : "max_tokens": body["max_tokens"] ?? 2048,
        ]
        let tools = functions(body["tools"] as? [[String: Any]] ?? [])
        if !tools.isEmpty { req["tools"] = tools }
        if provider.name == "openai" { req["reasoning_effort"] = "low" }
        if provider.name == "openrouter" { req["reasoning"] = ["effort": "low"] }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.timeoutInterval = timeout
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
        r.httpBody = try JSONSerialization.data(withJSONObject: req, options: [.sortedKeys])
        let (data, resp) = try await URLSession.shared.data(for: r)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200, let msg = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] else {
            let why = (json["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
            throw fail(status == 401 ? "\(provider.name) rejected the key." : status == 429 ? "\(provider.name) is busy, try again in a moment." : "\(provider.name): \(why)", status)
        }
        var content: [[String: Any]] = []
        if let t = msg["content"] as? String, !t.isEmpty { content.append(["type": "text", "text": t]) }
        for c in msg["tool_calls"] as? [[String: Any]] ?? [] {
            guard let f = c["function"] as? [String: Any], let n = f["name"] as? String else { continue }
            let input = (try? JSONSerialization.jsonObject(with: Data((f["arguments"] as? String ?? "{}").utf8))) as? [String: Any] ?? [:]
            var b: [String: Any] = ["type": "tool_use", "id": c["id"] as? String ?? UUID().uuidString, "name": n, "input": input]
            if computerNames.contains(n) { b["toolset_name"] = "computer" }
            content.append(b)
        }
        let u = json["usage"] as? [String: Any] ?? [:]
        let cached = (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
        return ["content": content, "stop_reason": content.contains { $0["type"] as? String == "tool_use" } ? "tool_use" : "end_turn",
                "usage": ["input_tokens": (u["prompt_tokens"] as? Int ?? 0) - cached, "output_tokens": u["completion_tokens"] ?? 0, "cache_read_input_tokens": cached]]
    }
}
