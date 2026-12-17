import AppKit
import SQLite3

// One Claude call with no tools, for write-ups and distillation.
func askClaude(system: String, user: String, maxTokens: Int = 800, model: String = MODEL) async -> String? {
    guard let key = apiKey() else { return nil }
    if !LLM.native {
        let msg = try? await LLM.complete(["model": model, "max_tokens": maxTokens, "system": system, "messages": [["role": "user", "content": user]]])
        return (msg?["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
    req.httpMethod = "POST"
    req.timeoutInterval = 60
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.setValue(key, forHTTPHeaderField: "x-api-key")
    req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
    let body: [String: Any] = ["model": model, "max_tokens": maxTokens, "system": system, "thinking": ["type": "disabled"],
                               "messages": [["role": "user", "content": user]]]
    req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let content = json["content"] as? [[String: Any]] else { return nil }
    return content.compactMap { $0["text"] as? String }.joined(separator: "\n")
}

// Wingsuit's memory: a local timeline of what was said, done and on screen, in SQLite with full-text
// search, under ~/Library/Application Support/Wingsuit. Nothing leaves the Mac unless Claude is
// asked to recall something, and then only the matching lines go into that request.
@MainActor
final class Memory {
    static let shared = Memory()
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/memory.sqlite")

    struct Event {
        let at: Date
        let kind: String
        let text: String
    }

    private var db: OpaquePointer?
    private var lastTrail = ""

    init() { open() }

    private func open() {
        try? FileManager.default.createDirectory(at: Memory.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(Memory.url.path, &db) == SQLITE_OK else {
            log("memory: couldn't open \(Memory.url.path)")
            db = nil
            return
        }
        exec("""
        CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY, at REAL NOT NULL, kind TEXT NOT NULL, text TEXT NOT NULL, meta TEXT);
        CREATE INDEX IF NOT EXISTS events_at ON events(at);
        CREATE VIRTUAL TABLE IF NOT EXISTS events_fts USING fts5(text, content='events', content_rowid='id', tokenize='porter unicode61');
        CREATE TRIGGER IF NOT EXISTS events_ai AFTER INSERT ON events BEGIN
          INSERT INTO events_fts(rowid, text) VALUES (new.id, new.text);
        END;
        """)
    }

    private func exec(_ sql: String) {
        guard let db else { return }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            log("memory: \(err.map { String(cString: $0) } ?? "sql error")")
            sqlite3_free(err)
        }
    }

    // MARK: Writing

    // kind: heard (the user), said (Wingsuit), tool (something Wingsuit did), receipt, screen (what was
    // in front), note.
    // Off: nothing new is written; what's there stays until the user forgets it.
    nonisolated static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "memoryOn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "memoryOn") }
    }

    func record(_ kind: String, _ text: String, meta: String? = nil) {
        guard let db, Memory.enabled else { return }
        let clean = redactSecrets(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO events(at, kind, text, meta) VALUES (?, ?, ?, ?)", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
        sqlite3_bind_text(stmt, 2, kind, -1, transient)
        sqlite3_bind_text(stmt, 3, String(clean.prefix(4000)), -1, transient)
        if let meta { sqlite3_bind_text(stmt, 4, meta, -1, transient) } else { sqlite3_bind_null(stmt, 4) }
        if sqlite3_step(stmt) != SQLITE_DONE { log("memory: insert failed") }
    }

    // What's in front right now, written only when it changes: a trail of the day.
    // Off until asked for: it's a record of the whole day, not just of what was said to Wingsuit.
    nonisolated static var keepsTrail: Bool {
        get { UserDefaults.standard.bool(forKey: "trailOn") }
        set { UserDefaults.standard.set(newValue, forKey: "trailOn") }
    }

    func trail() {
        guard Memory.keepsTrail else { return }
        let front = NSWorkspace.shared.frontmostApplication
        guard let app = front?.localizedName, front?.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        var line = app
        if AXIsProcessTrusted(), let pid = front?.processIdentifier {
            var win: AnyObject?
            if AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString, &win) == .success, let w = win {
                var title: AnyObject?
                if AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success, let t = title as? String, !t.isEmpty {
                    line += " — \(t)"
                }
            }
        }
        if front?.bundleIdentifier == "com.google.Chrome", Browser.shared.connected {
            Task { [weak self] in
                guard let self else { return }
                var l = line
                let tabs = await Browser.shared.allTabs()
                if let t = tabs.first(where: { $0["front"] as? Bool == true }) ?? tabs.first(where: { $0["active"] as? Bool == true }) {
                    l = "Chrome — \(t["title"] ?? "") (\(t["url"] ?? ""))"
                }
                self.writeTrail(l)
            }
        } else {
            writeTrail(line)
        }
    }

    private func writeTrail(_ line: String) {
        guard line != lastTrail else { return }
        lastTrail = line
        record("screen", line)
    }

    // MARK: Reading

    private func rows(_ sql: String, _ binds: [Any]) -> [Event] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            log("memory: bad query: \(String(cString: sqlite3_errmsg(db)))")
            return []
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, b) in binds.enumerated() {
            switch b {
            case let d as Double: sqlite3_bind_double(stmt, Int32(i + 1), d)
            case let n as Int: sqlite3_bind_int64(stmt, Int32(i + 1), Int64(n))
            case let s as String: sqlite3_bind_text(stmt, Int32(i + 1), s, -1, transient)
            default: break
            }
        }
        var out: [Event] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let at = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            let kind = String(cString: sqlite3_column_text(stmt, 1))
            let text = String(cString: sqlite3_column_text(stmt, 2))
            out.append(Event(at: at, kind: kind, text: text))
        }
        return out
    }

    func search(_ query: String, from: Date, to: Date, limit: Int = 25) -> [Event] {
        let terms = query.lowercased().replacingOccurrences(of: "[^a-z0-9' ]", with: " ", options: .regularExpression)
            .split(separator: " ").map { "\"\($0)\"" }
        guard !terms.isEmpty else { return recent(from: from, to: to, limit: limit) }
        let sql = "SELECT e.at, e.kind, e.text FROM events_fts f JOIN events e ON e.id = f.rowid WHERE events_fts MATCH ? AND e.at BETWEEN ? AND ? ORDER BY e.at DESC LIMIT ?"
        var hits = rows(sql, [terms.joined(separator: " AND "), from.timeIntervalSince1970, to.timeIntervalSince1970, limit])
        if hits.isEmpty, terms.count > 1 {
            hits = rows(sql, [terms.joined(separator: " OR "), from.timeIntervalSince1970, to.timeIntervalSince1970, limit])
        }
        return hits
    }

    func recent(from: Date, to: Date, limit: Int = 40, kinds: [String]? = nil) -> [Event] {
        var sql = "SELECT at, kind, text FROM events WHERE at BETWEEN ? AND ?"
        var binds: [Any] = [from.timeIntervalSince1970, to.timeIntervalSince1970]
        if let kinds, !kinds.isEmpty {
            sql += " AND kind IN (" + kinds.map { _ in "?" }.joined(separator: ",") + ")"
            binds += kinds
        }
        sql += " ORDER BY at DESC LIMIT ?"
        binds.append(limit)
        return rows(sql, binds)
    }

    func count() -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM events", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    func deleteSince(_ date: Date) {
        exec("DELETE FROM events_fts WHERE rowid IN (SELECT id FROM events WHERE at >= \(date.timeIntervalSince1970)); DELETE FROM events WHERE at >= \(date.timeIntervalSince1970);")
        lastTrail = ""
    }

    // The last few things the user was doing, for the context snapshot.
    func recentActivity() -> String {
        let events = recent(from: Date().addingTimeInterval(-3600), to: Date(), limit: 4, kinds: ["screen"])
        guard !events.isEmpty else { return "" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return events.reversed().map { "\(f.string(from: $0.at)) \($0.text)" }.joined(separator: "; ")
    }

    // MARK: What Wingsuit knows about the user

    // A short standing profile: durable preferences and facts, one per line, kept in plain text
    // so the user can read and edit it. Distilled from sessions, and added to on request.
    static let profileURL = url.deletingLastPathComponent().appendingPathComponent("profile.md")

    func profile() -> String {
        (try? String(contentsOf: Memory.profileURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func writeProfile(_ text: String) {
        try? text.write(to: Memory.profileURL, atomically: true, encoding: .utf8)
    }

    func writeProfileLines(_ lines: [String]) {
        writeProfile(lines.map { "- " + $0.trimmingCharacters(in: CharacterSet(charactersIn: "- ")) }.joined(separator: "\n"))
    }

    // Facts another assistant listed about the user, distilled and merged into the profile.
    func importProfile(_ text: String) async -> Int {
        let existing = profile()
        let reply = await askClaude(system: """
        You merge what another AI assistant remembered about a person into a short profile. From the pasted text, extract lasting facts and preferences about the user (who they are, where they live, their people, work, habits, preferences, recurring plans). One fact per line, under 20 words, starting with "- ". Skip anything already in the existing profile, anything about the other assistant itself, and anything sensitive (passwords, card numbers, health details they'd not want kept). At most 25 lines. Output only the lines.
        """, user: "Existing profile:\n\(existing.isEmpty ? "(empty)" : existing)\n\nPasted text:\n\(String(text.prefix(12000)))", maxTokens: 900) ?? ""
        let have = Set(existing.split(separator: "\n").map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "- ")) })
        let fresh = reply.split(separator: "\n").map { redactSecrets(String($0)).trimmingCharacters(in: CharacterSet(charactersIn: "- ").union(.whitespaces)) }
            .filter { $0.count > 3 && $0.count < 300 && !have.contains($0.lowercased()) }
        guard !fresh.isEmpty else { return 0 }
        var lines = existing.split(separator: "\n").map(String.init)
        lines.append(contentsOf: fresh.map { "- " + $0 })
        writeProfile(lines.joined(separator: "\n"))
        record("note", "Imported \(fresh.count) facts from another assistant")
        return fresh.count
    }

    // Facts learnt elsewhere (the nightly knowledge run), added when not already known.
    @discardableResult
    func mergeProfile(_ facts: [String]) -> Int {
        var lines = profile().split(separator: "\n").map(String.init)
        var have = Set(lines.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "- ")) })
        var n = 0
        for f in facts {
            let clean = redactSecrets(f).trimmingCharacters(in: CharacterSet(charactersIn: "-* ").union(.whitespacesAndNewlines))
            guard clean.count > 3, clean.count < 300, !have.contains(clean.lowercased()) else { continue }
            lines.append("- " + clean)
            have.insert(clean.lowercased())
            n += 1
        }
        guard n > 0 else { return 0 }
        writeProfile(lines.suffix(80).joined(separator: "\n"))
        return n
    }

    func remember(_ fact: String) -> String {
        let clean = redactSecrets(fact).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count < 300 else { return "That's too long to keep as a single fact." }
        var lines = profile().split(separator: "\n").map(String.init)
        guard !lines.contains(where: { $0.lowercased() == clean.lowercased() }) else { return "I already had that." }
        lines.append("- " + clean.trimmingCharacters(in: CharacterSet(charactersIn: "- ")))
        writeProfile(lines.joined(separator: "\n"))
        record("note", "Remembered: \(clean)")
        return "Remembered."
    }

    func forget(_ what: String) -> String {
        let words = Set(what.lowercased().split(separator: " ").map(String.init).filter { $0.count > 3 })
        var lines = profile().split(separator: "\n").map(String.init)
        let before = lines.count
        lines.removeAll { line in
            let l = line.lowercased()
            return !words.isEmpty && words.filter { l.contains($0) }.count >= max(1, words.count / 2)
        }
        guard lines.count < before else { return "I couldn't find that in what I know about you." }
        writeProfile(lines.joined(separator: "\n"))
        return "Forgotten."
    }

    var onLearnt: (String) -> Void = { _ in }

    // The one new thing worth telling the user, in words to them. A reworded line isn't news.
    nonisolated static func news(from old: String, to new: String) -> String? {
        func words(_ s: Substring) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 }) }
        let had = old.split(separator: "\n").map(words)
        let fresh = new.split(separator: "\n").filter { l in
            let w = words(l)
            return w.count >= 2 && !had.contains { !$0.isEmpty && Double($0.intersection(w).count) >= Double(min(w.count, $0.count)) * 0.6 }
        }
        guard let first = fresh.first else { return nil }
        return "Noted: " + first.trimmingCharacters(in: CharacterSet(charactersIn: "- ")) + (fresh.count > 1 ? " (and \(fresh.count - 1) more, in Settings under Memory)" : "")
    }

    // After a session: fold what was learnt into the profile. Runs in the background.
    func distil(since: Date) {
        let events = recent(from: since, to: Date(), limit: 120, kinds: ["heard", "said", "tool", "receipt"])
        guard events.filter({ $0.kind == "heard" }).count >= 2 else { return }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let session = events.reversed().map { "\(f.string(from: $0.at)) \($0.kind): \($0.text.prefix(300))" }.joined(separator: "\n")
        let current = profile()
        Task {
            let system = """
            You maintain a short profile of the user for their personal assistant. Output ONLY the updated profile: one fact or preference per line, each starting with "- ", at most 40 lines. Keep what's durable (where they live and fly from, family, work, tools they use, standing preferences like "prefers direct flights", "window seat", "business class only over 8 hours", names of people they deal with and who they are). Drop one-off requests, guesses, and anything about today's weather or time. Never include passwords, card numbers, codes or other secrets. Keep the existing lines unless today's session contradicts or refines them. If nothing new was learnt, output the existing profile unchanged.
            """
            let user = "Existing profile:\n\(current.isEmpty ? "(empty)" : current)\n\nToday's session:\n\(session)"
            guard let out = await askClaude(system: system, user: user, maxTokens: 900) else { return }
            let lines = out.split(separator: "\n").map(String.init).filter { $0.hasPrefix("- ") }
            guard lines.count >= 1, lines.count <= 40 else { return }
            await MainActor.run {
                let text = lines.joined(separator: "\n")
                if text != current {
                    self.writeProfile(text)
                    if let news = Memory.news(from: current, to: text) { self.onLearnt(news) }
                    log("profile: updated (\(lines.count) lines)")
                }
            }
        }
    }

    // MARK: The recall tool

    // period: today, yesterday, this week, last week, or a date YYYY-MM-DD; "" means the last 7 days.
    static func period(_ p: String) -> (Date, Date) {
        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        switch p.lowercased().trimmingCharacters(in: .whitespaces) {
        case "today": return (today, now)
        case "yesterday": return (cal.date(byAdding: .day, value: -1, to: today)!, today)
        case "this week": return (cal.date(byAdding: .day, value: -7, to: today)!, now)
        case "last week": return (cal.date(byAdding: .day, value: -14, to: today)!, cal.date(byAdding: .day, value: -7, to: today)!)
        case "": return (cal.date(byAdding: .day, value: -7, to: today)!, now)
        default:
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            if let d = f.date(from: p) { return (d, cal.date(byAdding: .day, value: 1, to: d)!) }
            return (cal.date(byAdding: .day, value: -7, to: today)!, now)
        }
    }

    func recall(query: String, period p: String) -> String {
        let (from, to) = Memory.period(p)
        let events = query.trimmingCharacters(in: .whitespaces).isEmpty
            ? recent(from: from, to: to, limit: 40)
            : search(query, from: from, to: to)
        guard !events.isEmpty else { return "Nothing in memory for that." }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE d MMM HH:mm"
        let labels = ["heard": "You said", "said": "Wingsuit said", "tool": "Wingsuit did", "receipt": "Receipt", "screen": "On screen", "note": "Note"]
        return events.reversed().map { "\(f.string(from: $0.at)) · \(labels[$0.kind] ?? $0.kind): \($0.text.prefix(220))" }.joined(separator: "\n")
    }
}
