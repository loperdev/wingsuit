import Foundation

// Learned shortcuts: when a request was answered by a short run of safe, repeatable tools, the
// request text and those tools are kept. The next time the same words come in, the tools run
// again straight away, with no model in the loop.
@MainActor
final class Shortcuts {
    static let shared = Shortcuts()
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/shortcuts.json")

    struct Step: Codable {
        let name: String
        let input: String  // JSON
        var inputDict: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:] }
    }

    struct Shortcut: Codable {
        let key: String
        let text: String
        let tools: [Step]
        let reply: String
        var uses: Int
        var at: Date
    }

    // Tools whose effect is the same every time and whose outcome is in the reply, not in data.
    private static let replayable: Set<String> = ["open_app", "open_url", "chrome_switch_tab", "chrome_close_tab", "media", "press_keys", "open_file", "run_applescript"]
    private static let fillers = ["hey wilco", "wilco", "wingsuit", "please", "can you", "could you", "would you", "um", "uh", "erm", "ok", "okay", "now", "just"]

    private(set) var all: [Shortcut] = []

    init() { load() }

    private func load() {
        guard let data = try? Data(contentsOf: Shortcuts.url), let list = try? JSONDecoder().decode([Shortcut].self, from: data) else { return }
        all = list
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Shortcuts.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: Shortcuts.url, options: .atomic) }
    }

    static func normalize(_ s: String) -> String {
        var t = s.lowercased().replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
        for f in fillers { t = t.replacingOccurrences(of: "\\b\(f)\\b", with: " ", options: .regularExpression) }
        return t.split(separator: " ").joined(separator: " ")
    }

    func match(_ text: String) -> Shortcut? {
        let key = Shortcuts.normalize(text)
        guard key.count >= 4 else { return nil }
        return all.first { $0.key == key }
    }

    // Called when a turn finished: the user's words, the tools that ran, and what Wingsuit said.
    func record(text: String, tools: [(String, [String: Any])], reply: String) {
        let key = Shortcuts.normalize(text)
        guard !tools.isEmpty, tools.count <= 6, key.count >= 4, !reply.isEmpty else { return }
        // Questions and anything whose answer carries data (numbers) aren't commands to replay.
        if key.range(of: "^(what|when|where|which|who|how|why|is|are|do|does|did|can|tell me|show me|find|search|read)\\b", options: .regularExpression) != nil { return }
        // "Minimise it" means something else next time.
        if key.range(of: "\\b(it|this|that|these|those|one|here|there|first|second|last|next|other|again|same)\\b", options: .regularExpression) != nil { return }
        if reply.range(of: "[0-9]", options: .regularExpression) != nil || reply.split(separator: " ").count > 14 { return }
        for (name, input) in tools {
            guard Shortcuts.replayable.contains(name) else { return }
            if name == "run_applescript", case .safe = scriptRisk(input["script"] as? String ?? "") {} else if name == "run_applescript" { return }
        }
        let steps = tools.compactMap { name, input -> Step? in
            guard let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]), let json = String(data: data, encoding: .utf8) else { return nil }
            return Step(name: name, input: json)
        }
        guard steps.count == tools.count else { return }
        all.removeAll { $0.key == key }
        all.append(Shortcut(key: key, text: text, tools: steps, reply: reply, uses: 0, at: Date()))
        if all.count > 200 { all.removeFirst(all.count - 200) }
        save()
        log("shortcut learnt: [\(key)] → \(tools.map(\.0).joined(separator: ", "))")
    }

    func bump(_ key: String) {
        guard let i = all.firstIndex(where: { $0.key == key }) else { return }
        all[i].uses += 1
        all[i].at = Date()
        save()
    }

    func forget(_ key: String) {
        all.removeAll { $0.key == key }
        save()
    }
}
