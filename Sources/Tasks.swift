import Foundation

// What Wingsuit did, kept on this Mac: one record per request with the steps it took, and receipts
// for anything booked, ordered or paid for. A stopped task can be picked up again from its record.
final class Ledger {
    static let shared = Ledger()

    struct Receipt: Codable {
        let id: String
        let when: Date
        let what: String
        let vendor: String
        let amount: String
        let reference: String
        let notes: String
    }

    struct TaskRecord: Codable {
        let id: String
        let started: Date
        let goal: String
        var steps: [String]
        var status: String
        var outcome: String
    }

    private let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit")
    private var receiptsURL: URL { dir.appendingPathComponent("receipts.json") }
    private var tasksURL: URL { dir.appendingPathComponent("tasks.jsonl") }
    private(set) var current: TaskRecord?
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    // MARK: Tasks

    func begin(_ goal: String) {
        if let c = current, c.status == "running" { finish(status: "superseded", outcome: "") }
        current = TaskRecord(id: UUID().uuidString.prefix(8).lowercased(), started: Date(), goal: goal, steps: [], status: "running", outcome: "")
    }

    func step(_ text: String) {
        guard current != nil else { return }
        current?.steps.append(String(text.prefix(200)))
        if current!.steps.count > 60 { current?.steps.removeFirst() }
    }

    func finish(status: String, outcome: String) {
        guard var t = current else { return }
        t.status = status
        t.outcome = String(outcome.prefix(400))
        current = nil
        // Only requests that did something are worth keeping.
        guard !t.steps.isEmpty else { return }
        if let data = try? encoder.encode(t), let line = String(data: data, encoding: .utf8) {
            append(line + "\n", to: tasksURL)
        }
    }

    func allTasks() -> [TaskRecord] {
        guard let text = try? String(contentsOf: tasksURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? decoder.decode(TaskRecord.self, from: Data($0.utf8)) }
    }

    // The most recent task that didn't finish, for "carry on with the flight".
    func lastUnfinished() -> TaskRecord? {
        guard let text = try? String(contentsOf: tasksURL, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n").reversed() {
            guard let t = try? decoder.decode(TaskRecord.self, from: Data(line.utf8)) else { continue }
            if t.status == "stopped" || t.status == "superseded" || t.status == "failed" { return t }
            if t.status == "done" { return nil }
        }
        return nil
    }

    // MARK: Receipts

    @discardableResult
    func addReceipt(what: String, vendor: String, amount: String, reference: String, notes: String) -> Receipt {
        var all = receipts()
        let r = Receipt(id: UUID().uuidString.prefix(8).lowercased(), when: Date(), what: what, vendor: vendor, amount: amount, reference: reference, notes: notes)
        all.append(r)
        if let data = try? encoder.encode(all) { try? data.write(to: receiptsURL, options: .atomic) }
        let line = "\(what) — \(vendor), \(amount), ref \(reference)\(notes.isEmpty ? "" : " (\(notes))")"
        Task { @MainActor in Memory.shared.record("receipt", line) }
        return r
    }

    func receipts() -> [Receipt] {
        guard let data = try? Data(contentsOf: receiptsURL), let all = try? decoder.decode([Receipt].self, from: data) else { return [] }
        return all
    }

    func recentReceipts(_ n: Int = 10) -> String {
        let all = receipts().suffix(n).reversed()
        guard !all.isEmpty else { return "No receipts yet: Wingsuit hasn't booked or paid for anything." }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE d MMM yyyy HH:mm"
        return all.map { r in
            var line = "\(f.string(from: r.when)) · \(r.what) · \(r.vendor) · \(r.amount)"
            if !r.reference.isEmpty { line += " · ref \(r.reference)" }
            if !r.notes.isEmpty { line += " · \(r.notes)" }
            return line
        }.joined(separator: "\n")
    }

    private func append(_ text: String, to url: URL) {
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
