import Foundation

// Recurring work Wingsuit does on its own: a morning briefing, an inbox summary, a status check.
// Each routine is a self-contained prompt and a schedule; a run starts fresh, like a request the
// user made at that moment, and the result is spoken, shown and kept in the activity log.
struct Routine: Codable, Identifiable, Equatable {
    enum Schedule: Codable, Equatable {
        case daily(hour: Int, minute: Int)
        case weekdays(hour: Int, minute: Int)
        case weekly(weekday: Int, hour: Int, minute: Int)   // Calendar weekdays: 1 Sunday … 7 Saturday
        case every(minutes: Int)
        case once(Date)

        private static let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        private static let clock: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "HH:mm"; return f }()
        private static let stamp: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "EEE d MMM HH:mm"; return f }()

        var text: String {
            func hm(_ h: Int, _ m: Int) -> String { String(format: "%02d:%02d", h, m) }
            switch self {
            case .daily(let h, let m): return "every day at \(hm(h, m))"
            case .weekdays(let h, let m): return "weekdays at \(hm(h, m))"
            case .weekly(let d, let h, let m): return "every \(Calendar.current.weekdaySymbols[max(0, min(6, d - 1))] ) at \(hm(h, m))"
            case .every(let n): return n % 60 == 0 ? (n == 60 ? "every hour" : "every \(n / 60) hours") : "every \(n) minutes"
            case .once(let d): return "once, \(Self.stamp.string(from: d))"
            }
        }

        // The first time this schedule fires after `d`.
        func next(after d: Date) -> Date? {
            let cal = Calendar.current
            func at(_ h: Int, _ m: Int, from day: Date) -> Date {
                cal.date(bySettingHour: h, minute: m, second: 0, of: day) ?? day
            }
            switch self {
            case .daily(let h, let m):
                let today = at(h, m, from: d)
                return today > d ? today : at(h, m, from: cal.date(byAdding: .day, value: 1, to: d)!)
            case .weekdays(let h, let m):
                var day = d
                for _ in 0..<8 {
                    let t = at(h, m, from: day)
                    let wd = cal.component(.weekday, from: t)
                    if t > d, wd != 1, wd != 7 { return t }
                    day = cal.date(byAdding: .day, value: 1, to: day)!
                }
                return nil
            case .weekly(let wd, let h, let m):
                var day = d
                for _ in 0..<8 {
                    let t = at(h, m, from: day)
                    if t > d, cal.component(.weekday, from: t) == wd { return t }
                    day = cal.date(byAdding: .day, value: 1, to: day)!
                }
                return nil
            case .every(let n):
                return d.addingTimeInterval(Double(max(5, n)) * 60)
            case .once(let when):
                return when > d ? when : nil
            }
        }

        // "daily 09:00", "weekdays 8:30", "monday 09:00", "every 30 minutes", "every 2 hours",
        // "hourly", "once 2026-11-10 14:00". Hours may carry am/pm.
        static func parse(_ raw: String) -> Schedule? {
            let s = raw.lowercased().replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            func time(_ h: String, _ m: String?, _ ap: String?) -> (Int, Int)? {
                guard var hour = Int(h) else { return nil }
                let minute = Int(m ?? "0") ?? 0
                if ap == "pm", hour < 12 { hour += 12 }
                if ap == "am", hour == 12 { hour = 0 }
                guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
                return (hour, minute)
            }
            func groups(_ pattern: String) -> [String?]? {
                guard let re = try? NSRegularExpression(pattern: pattern), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
                return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
            }
            let t = "(\\d{1,2})(?::(\\d{2}))? ?(am|pm)?"
            if let g = groups("^(?:daily|every day|each day)(?: at)? \(t)$"), let (h, m) = time(g[0]!, g[1], g[2]) { return .daily(hour: h, minute: m) }
            if let g = groups("^(?:weekdays|every weekday|each weekday|mon(?:day)?-fri(?:day)?)(?: at)? \(t)$"), let (h, m) = time(g[0]!, g[1], g[2]) { return .weekdays(hour: h, minute: m) }
            if let g = groups("^(?:weekly |every |each )?(sun|mon|tue|wed|thu|fri|sat)[a-z]*(?: at)? \(t)$"), let d = days.firstIndex(of: g[0]!), let (h, m) = time(g[1]!, g[2], g[3]) { return .weekly(weekday: d + 1, hour: h, minute: m) }
            if s == "hourly" || s == "every hour" { return .every(minutes: 60) }
            if let g = groups("^every (\\d+) ?(m|min|mins|minute|minutes|h|hr|hrs|hour|hours)$"), let n = Int(g[0]!) {
                return .every(minutes: g[1]!.hasPrefix("h") ? n * 60 : n)
            }
            if let g = groups("^(?:once|at|on) (\\d{4}-\\d{2}-\\d{2})[ t](\\d{1,2}):(\\d{2})$") {
                let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "yyyy-MM-dd HH:mm"
                if let d = f.date(from: "\(g[0]!) \(g[1]!.count == 1 ? "0" + g[1]! : g[1]!):\(g[2]!)") { return .once(d) }
            }
            return nil
        }
    }

    var id = UUID()
    var title: String
    var prompt: String
    var schedule: Schedule
    var enabled = true
    var notify = true
    var created = Date()
    var lastRun: Date?
    var lastResult: String?
    var nextRun: Date?
    var runs = 0
}

@MainActor
final class Routines {
    static let shared = Routines()
    private let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/routines.json")
    private(set) var all: [Routine] = []
    // Set by the app: runs a routine's prompt through the brain and reports the reply.
    var runner: (Routine, @escaping (String) -> Void) -> Void = { _, done in done("Routines aren't wired up.") }
    // Set by the app: false while the user is mid-conversation or Wingsuit is busy; the run waits.
    var canRunNow: () -> Bool = { true }
    var onChange: () -> Void = {}
    private var timer: Timer?
    private(set) var running: UUID?
    // Timed routines don't run while the user has been away for hours; they're listed instead,
    // so coming back to the Mac doesn't mean paying for a night of status checks.
    private(set) var skippedWhileAway: [String] = []
    static let awayAfter: TimeInterval = 8 * 3600

    private init() { load() }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in MainActor.assumeIsolated { Routines.shared.tick() } }
        tick()
    }

    private func load() {
        guard let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([Routine].self, from: data) else { return }
        all = list
    }
    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) }
        onChange()
    }

    private static let when: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "EEE d MMM HH:mm"; return f }()
    static func describe(_ d: Date?) -> String { d.map { when.string(from: $0) } ?? "—" }

    @discardableResult
    func add(_ routine: Routine) -> Routine {
        var r = routine
        r.nextRun = r.schedule.next(after: Date())
        all.removeAll { $0.title.caseInsensitiveCompare(r.title) == .orderedSame }
        all.append(r)
        save()
        return r
    }
    func remove(_ id: UUID) { all.removeAll { $0.id == id }; save() }
    func find(_ words: String) -> Routine? {
        let w = Rules.words(words)
        guard !w.isEmpty else { return nil }
        return all.first { r in let rw = Set(Rules.words(r.title)); return w.allSatisfy { x in rw.contains { $0.hasPrefix(x) || x.hasPrefix($0) } } }
    }
    func setEnabled(_ id: UUID, _ on: Bool) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].enabled = on
        if on { all[i].nextRun = all[i].schedule.next(after: Date()) }
        save()
    }
    func clearSkipped() { skippedWhileAway = [] }

    func runNow(_ id: UUID) -> Bool {
        guard running == nil, let r = all.first(where: { $0.id == id }) else { return false }
        run(r)
        return true
    }

    private func tick() {
        guard running == nil else { return }
        let now = Date()
        let away = VoiceRegister.idleSeconds() > Self.awayAfter
        var changed = false
        for i in all.indices where all[i].enabled {
            guard let due = all[i].nextRun else { all[i].nextRun = all[i].schedule.next(after: now); changed = true; continue }
            guard due <= now else { continue }
            // Hours overdue (the Mac was asleep): a stale briefing isn't wanted; wait for the next one.
            if now.timeIntervalSince(due) > 6 * 3600 {
                all[i].nextRun = all[i].schedule.next(after: now); changed = true; continue
            }
            if away, case .every = all[i].schedule {
                if !skippedWhileAway.contains(all[i].title) { skippedWhileAway.append(all[i].title) }
                all[i].nextRun = all[i].schedule.next(after: now); changed = true; continue
            }
            guard canRunNow() else { break }
            if changed { save() }
            run(all[i])
            return
        }
        if changed { save() }
    }

    private func run(_ r: Routine) {
        running = r.id
        log("routine: \(r.title)")
        runner(r) { [weak self] reply in
            guard let self, let i = self.all.firstIndex(where: { $0.id == r.id }) else { self?.running = nil; return }
            self.all[i].lastRun = Date()
            self.all[i].lastResult = String(reply.prefix(400))
            self.all[i].runs += 1
            if case .once = self.all[i].schedule { self.all[i].enabled = false; self.all[i].nextRun = nil }
            else { self.all[i].nextRun = self.all[i].schedule.next(after: Date()) }
            self.running = nil
            self.save()
        }
    }

    // One line for the context, so the model can talk about them.
    func summary() -> String {
        var parts: [String] = []
        let live = all.filter(\.enabled)
        if !live.isEmpty { parts.append("Routines: " + live.map { "\($0.title) (\($0.schedule.text), next \(Self.describe($0.nextRun)))" }.joined(separator: "; ")) }
        if !skippedWhileAway.isEmpty { parts.append("Routines skipped while the user was away: \(skippedWhileAway.joined(separator: ", ")) (offer to run them now, once).") }
        return parts.joined(separator: "\n")
    }
}
