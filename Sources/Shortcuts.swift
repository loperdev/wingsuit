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
        // Asked for and done the same way how many times: once is a guess, twice is a habit.
        var proof: Int? = 1
        var ready: Bool { (proof ?? 2) >= Shortcuts.enough }
    }

    // Tools whose effect is the same every time and whose outcome is in the reply, not in data.
    nonisolated private static let replayable: Set<String> = ["open_app", "open_url", "chrome_switch_tab", "media", "open_file"]
    nonisolated static let enough = 2
    // Unused this long, a shortcut is forgotten: it's quicker to learn again than to be wrong.
    nonisolated static let staleAfter: TimeInterval = 30 * 86_400
    private static let fillers = ["hey wilco", "wilco", "wingsuit", "please", "can you", "could you", "would you", "um", "uh", "erm", "ok", "okay", "now", "just", "mate", "hey", "great", "right", "cool", "perfect"]

    private(set) var all: [Shortcut] = []

    init() { load() }

    private func load() {
        guard let data = try? Data(contentsOf: Shortcuts.url), let list = try? JSONDecoder().decode([Shortcut].self, from: data) else { return }
        // Ones learnt under looser rules go too.
        all = list.filter { Shortcuts.repeatable($0.key, $0.tools.map { ($0.name, $0.inputDict) }) && Date().timeIntervalSince($0.at) < Shortcuts.staleAfter }
        if all.count < list.count { log("shortcuts: forgot \(list.count - all.count) that were too vague or not used for a month"); save() }
    }

    // Will the same words mean the same thing next time? Only if every step is named in them:
    // "open Wikipedia" says where it goes, "open the page" and "yes, full size" don't.
    nonisolated static func repeatable(_ key: String, _ tools: [(String, [String: Any])]) -> Bool {
        let vague: Set<String> = ["open", "close", "switch", "show", "page", "tab", "window", "screen", "file", "folder", "document", "website", "site", "link", "email", "mail", "account", "chrome", "google", "http", "https", "with", "from", "into", "full", "size", "make", "please"]
        if key.range(of: "^(yes|yeah|yep|no|nope|and|so|then|also|sure|go ahead|do)\\b", options: .regularExpression) != nil { return false }
        let said = key.split(separator: " ").map(String.init)
        return !tools.isEmpty && tools.allSatisfy { name, input in
            guard replayable.contains(name) else { return false }
            if name == "media" { return true }
            let target = ["name", "url", "query", "path"].compactMap { input[$0] as? String }.joined(separator: " ").lowercased()
            // A tab's number changes as tabs open and close.
            if name == "chrome_switch_tab", target.range(of: "^\\s*[0-9]+\\.[0-9]+", options: .regularExpression) != nil { return false }
            if name == "open_app" { return said.contains { $0.count >= 3 && target.contains($0) } }
            return said.contains { $0.count >= 4 && !vague.contains($0) && target.contains($0) }
        }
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
        return all.first { $0.key == key && $0.ready }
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
        guard Shortcuts.repeatable(key, tools) else { return }
        let steps = tools.compactMap { name, input -> Step? in
            guard let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]), let json = String(data: data, encoding: .utf8) else { return nil }
            return Step(name: name, input: json)
        }
        guard steps.count == tools.count else { return }
        // The same words done another way this time: what it thought it knew was wrong, so it starts again.
        let proof = all.first { $0.key == key }.map { Shortcuts.same($0.tools, steps) ? ($0.proof ?? 1) + 1 : 1 } ?? 1
        all.removeAll { $0.key == key }
        all.append(Shortcut(key: key, text: text, tools: steps, reply: reply, uses: 0, at: Date(), proof: proof))
        if all.count > 200 { all.removeFirst(all.count - 200) }
        save()
        guard proof >= Shortcuts.enough else { return log("shortcut noticed: [\(key)]; learnt if it's done the same way again") }
        log("shortcut learnt: [\(key)] → \(tools.map(\.0).joined(separator: ", "))")
    }

    nonisolated static func same(_ a: [Step], _ b: [Step]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            guard x.name == y.name else { return false }
            let keep = { (d: [String: Any]) in d.filter { !["last", "new_tab"].contains($0.key) } as NSDictionary }
            return keep(x.inputDict) == keep(y.inputDict)
        }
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
