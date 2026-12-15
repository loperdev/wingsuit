import AppKit
import SQLite3

// The pulse: Wingsuit keeps the user posted wherever they are. Started, needs you, done, stuck, a
// summary when they come back, and now and then an invitation when something is waiting. One
// message per thing, batched while they're away, quiet at night, answerable in words. Today the
// channel off the Mac is iMessage to the user's own number; the phone app will carry the same
// messages later. Standing rules apply ("never update me about Slack").
@MainActor
final class Pulse {
    static let shared = Pulse()

    enum Kind: String { case started, needsYou, done, stuck, summary, invitation }
    struct Item {
        let kind: Kind
        let text: String
        let at = Date()
    }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "pulseOn") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "pulseOn") }
    }
    // The user's own iMessage handle: a number or the email their iMessage uses.
    static var handle: String {
        get { Self.canonical(UserDefaults.standard.string(forKey: "pulseHandle") ?? "") }
        set { UserDefaults.standard.set(Self.canonical(newValue), forKey: "pulseHandle") }
    }
    // Messages knows a number without spaces, dashes or brackets ("+447…"); an email as typed.
    // A handle with a space in it is a different, unreachable participant to Messages.
    static func canonical(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains("@") { return t.lowercased() }
        let digits = t.filter { $0.isNumber }
        guard !digits.isEmpty else { return t }
        return (t.hasPrefix("+") ? "+" : "") + digits
    }
    static var invitations: Bool {
        get { UserDefaults.standard.object(forKey: "pulseInvite") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "pulseInvite") }
    }
    static var quietFrom: Int { get { UserDefaults.standard.object(forKey: "pulseQuietFrom") as? Int ?? 23 } set { UserDefaults.standard.set(newValue, forKey: "pulseQuietFrom") } }
    static var quietTo: Int { get { UserDefaults.standard.object(forKey: "pulseQuietTo") as? Int ?? 7 } set { UserDefaults.standard.set(newValue, forKey: "pulseQuietTo") } }
    static var awayAfter: TimeInterval = 180

    // Set by the app.
    var working: () -> Bool = { false }          // is a request still being worked on?
    var reply: (String) -> Void = { _ in }       // a text the user sent back
    var speak: (String) -> Void = { _ in }       // the welcome-back summary, out loud at the Mac
    var onChange: () -> Void = {}

    private(set) var sent: [Item] = []            // recent deliveries, for the window
    private var pending: [Item] = []              // batched while away
    private var lastFlush = Date.distantPast
    private var lastInvitation = Date.distantPast
    private var lastPoll = Date()
    private var awaySince: Date?
    private var ownTexts: [String] = []           // what Wingsuit texted, so its own lines aren't read as replies
    private var startedTimer: Timer?
    private var timer: Timer?
    // The last request came by text: the reply goes back by text whatever the register says.
    private(set) var lastRequestByText = false
    private var textRequestPending = false
    var onceWhenDone = false
    private(set) var status = ""

    private init() {}

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in MainActor.assumeIsolated { Pulse.shared.tick() } }
    }

    // MARK: Where the user is

    static var away: Bool { InputGuard.screenLocked || VoiceRegister.idleSeconds() > awayAfter }
    static var quiet: Bool {
        let h = Calendar.current.component(.hour, from: Date())
        return quietFrom > quietTo ? (h >= quietFrom || h < quietTo) : (h >= quietFrom && h < quietTo)
    }
    static var ready: Bool { enabled && !handle.isEmpty }

    // MARK: Events, called by the app

    // A request began: if it's still going in half a minute and the user is away, say so.
    func started(_ request: String) {
        lastRequestByText = textRequestPending
        textRequestPending = false
        startedTimer?.invalidate()
        let goal = String(request.prefix(120))
        startedTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard Pulse.shared.working(), Self.away || Pulse.shared.lastRequestByText else { return }
                Pulse.shared.add(.started, "Working on it: \(goal)")
            }
        }
    }

    func needsYou(_ question: String) {
        startedTimer?.invalidate()
        guard Self.away || lastRequestByText else { return }
        add(.needsYou, "Needs you: \(question) (reply yes, no, always or never)")
    }

    // A reply the user would otherwise have heard at the Mac.
    func done(_ reply: String) {
        startedTimer?.invalidate()
        let spoken = reply.components(separatedBy: "\n---").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? reply
        guard !spoken.isEmpty, spoken != "Stopped." else { return }
        let stuck = spoken.range(of: "couldn't|can't|blocked|refused|not allowed|failed|gave up", options: [.regularExpression, .caseInsensitive]) != nil
        let want = Self.away || lastRequestByText || onceWhenDone
        onceWhenDone = false
        guard want else { return }
        add(stuck ? .stuck : .done, spoken)
    }

    func summary(_ text: String) { add(.summary, text) }

    private func add(_ kind: Kind, _ text: String) {
        let item = Item(kind: kind, text: redactSecrets(String(text.prefix(600))))
        Memory.shared.record("pulse", "\(kind.rawValue): \(item.text.prefix(200))")
        guard Self.ready else { return }
        // Needs-you and anything the user asked for by text go straight out; the rest waits for
        // the next batch so a busy half hour is one message, not ten.
        if kind == .needsYou || lastRequestByText || kind == .summary || kind == .invitation {
            Task { await deliver([item]) }
        } else {
            pending.append(item)
        }
    }

    // MARK: Delivery

    private func allowed(_ item: Item) async -> Bool {
        if Self.quiet, item.kind != .needsYou { return false }
        if case .deny = await Rules.verdict(for: "send the user an update about: \(item.text)") { return false }
        return true
    }

    private func deliver(_ items: [Item]) async {
        var lines: [String] = []
        for i in items where await allowed(i) { lines.append(i.text) }
        guard !lines.isEmpty else { return }
        let text = lines.count == 1 ? lines[0] : "While you were away:\n" + lines.map { "• " + $0 }.joined(separator: "\n")
        if send(text) {
            sent.append(contentsOf: items)
            if sent.count > 40 { sent.removeFirst(sent.count - 40) }
            onChange()
        }
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        guard !Self.handle.isEmpty else { return false }
        ownTexts.append(text)
        if ownTexts.count > 60 { ownTexts.removeFirst() }
        // Into the existing conversation first: on macOS 26 a send to a participant of the iMessage
        // service is accepted and then fails (error 22 in Messages' database), while a send into the
        // chat itself goes through. The participant form is kept for a number with no chat yet.
        let (_, err) = Chrome.run("""
        tell application "Messages"
          try
            send "\(esc(text))" to chat id "any;-;\(esc(Self.handle))"
          on error
            set s to 1st account whose service type = iMessage
            send "\(esc(text))" to participant "\(esc(Self.handle))" of s
          end try
        end tell
        """)
        if let err {
            status = "Couldn't text you: \(err)"
            log("pulse: send failed: \(err)")
            onChange()
            return false
        }
        status = "Last update \(Knowledge.when.string(from: Date()))"
        log("pulse: sent \(text.prefix(80))")
        return true
    }

    // MARK: The clock

    private func tick() {
        let away = Self.away
        if away, awaySince == nil { awaySince = Date().addingTimeInterval(-Self.awayAfter) }
        if !away, let since = awaySince {
            awaySince = nil
            // Back after a long while: what happened, out loud, once.
            if Date().timeIntervalSince(since) > 45 * 60, !pending.isEmpty || !sentSince(since).isEmpty {
                let items = pending + sentSince(since)
                pending = []
                let lines = items.filter { $0.kind != .invitation && $0.kind != .started }.map(\.text)
                if !lines.isEmpty { speak("While you were away: " + lines.prefix(4).joined(separator: ". ") + (lines.count > 4 ? ". And \(lines.count - 4) more in the window." : "")) }
            }
        }
        guard Self.ready else { return }
        // The batch: every ten minutes while away, anything that piled up.
        if away, !pending.isEmpty, Date().timeIntervalSince(lastFlush) > 600 {
            let items = pending
            pending = []
            lastFlush = Date()
            Task { await deliver(items) }
        }
        // An invitation: away half an hour or more, nothing running, and a reason to ask.
        if away, Self.invitations, let since = awaySince, Date().timeIntervalSince(since) > 30 * 60,
           Date().timeIntervalSince(lastInvitation) > 4 * 3600, !working(), !Self.quiet {
            var reasons: [String] = []
            let cards = Knowledge.shared.fresh.count
            if cards > 0 { reasons.append("\(cards) card\(cards == 1 ? "" : "s") waiting for a yes") }
            let attention = Knowledge.Source.allCases.compactMap { Knowledge.shared.read($0) }.flatMap { Knowledge.sectionLines($0, "Needs attention") }.filter { $0.hasPrefix("-") }.count
            if attention > 0 { reasons.append("\(attention) thing\(attention == 1 ? "" : "s") that need attention in what I read") }
            if !Routines.shared.skippedWhileAway.isEmpty { reasons.append("routines I skipped while you were away") }
            if !reasons.isEmpty {
                lastInvitation = Date()
                add(.invitation, "I'm free. There's \(reasons.joined(separator: ", ")). Anything you want me to look at or do? Just text me.")
            }
        }
        pollReplies()
    }

    private func sentSince(_ d: Date) -> [Item] { sent.filter { $0.at > d } }

    // MARK: Replies by text

    // Messages the user sent to their own chat since the last look, read straight from the
    // Messages database (Full Disk Access). Wingsuit's own lines are skipped.
    private func pollReplies() {
        guard Knowledge.fullDiskAccess else { return }
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        let sql = """
        SELECT m.date, m.text, m.attributedBody, c.chat_identifier, h.id FROM message m
        LEFT JOIN chat_message_join j ON j.message_id = m.ROWID LEFT JOIN chat c ON c.ROWID = j.chat_id
        LEFT JOIN handle h ON h.ROWID = m.handle_id WHERE m.date > ? ORDER BY m.date ASC LIMIT 40
        """
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, Int64(lastPoll.timeIntervalSinceReferenceDate * 1e9))
        let me = Self.handle.lowercased()
        let myDigits = String(me.filter(\.isNumber).suffix(9))
        var found: [String] = []
        var newest = lastPoll
        while sqlite3_step(st) == SQLITE_ROW {
            let at = Date(timeIntervalSinceReferenceDate: Double(sqlite3_column_int64(st, 0)) / 1e9)
            if at > newest { newest = at }
            var text = sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
            if text.isEmpty, let p = sqlite3_column_blob(st, 2) { text = Knowledge.messageText(Data(bytes: p, count: Int(sqlite3_column_bytes(st, 2)))) ?? "" }
            let chat = (sqlite3_column_text(st, 3).map { String(cString: $0) } ?? "").lowercased()
            let who = (sqlite3_column_text(st, 4).map { String(cString: $0) } ?? "").lowercased()
            let mine = [chat, who].contains { h in h == me || (!myDigits.isEmpty && h.filter(\.isNumber).hasSuffix(myDigits)) }
            guard mine, !text.isEmpty, !ownTexts.contains(text) else { continue }
            found.append(text)
        }
        lastPoll = newest
        for text in found {
            log("pulse: reply by text: \(text.prefix(80))")
            Memory.shared.record("heard", "(by text) \(text)")
            textRequestPending = true
            reply(text)
        }
    }

    func contextLine() -> String? {
        guard Self.ready else { return nil }
        var s = "Pulse: Wingsuit texts the user updates at \(Self.handle) when they're away (started, needs you, done, a summary when they're back)."
        if lastRequestByText { s += " The current request came by text: they can't see the screen or anything after ---, so the spoken part must carry the whole answer; their next text is their reply." }
        return s
    }
}

private func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
