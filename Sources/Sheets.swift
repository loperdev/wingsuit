import AppKit

// Google Sheets in the user's own Chrome, worked the way a quick person would: jump to a range by
// name, paste a block, copy it back to check, and run menu commands from the sheet's own search box.
// Every step first checks that the sheet is still in front, so nothing lands anywhere else.
@MainActor
enum Sheets {
    struct Problem: Error { let text: String; init(_ t: String) { text = t } }

    nonisolated static func isSheet(_ url: String) -> Bool { url.contains("docs.google.com/spreadsheets/d/") }

    static func check() throws {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.google.Chrome" else { throw Problem("Stopped: the user moved to another app.") }
        guard !InputGuard.screenLocked, !InputGuard.secureInput else { throw Problem("Stopped: the screen is locked or a password box is open.") }
    }
    static func press(_ keys: String, _ wait: Double = 0.15) async throws {
        try check()
        InputGuard.noteOwnInput(2)
        _ = Keyboard.shortcut(keys)
        try await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }

    // MARK: Ranges

    // "B3" or "b3:e6" or "18:18" → tidy form; nil for anything else.
    nonisolated static func tidy(_ range: String) -> String? {
        let r = range.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: " ", with: "").uppercased()
        return r.range(of: "^([A-Z]{1,3}[0-9]{1,6}(:[A-Z]{1,3}[0-9]{1,6})?|[0-9]{1,6}:[0-9]{1,6}|[A-Z]{1,3}:[A-Z]{1,3})$", options: .regularExpression) == nil ? nil : r
    }
    nonisolated static func column(_ n: Int) -> String {
        var n = n, s = ""
        repeat { s = String(UnicodeScalar(UInt8(65 + n % 26))) + s; n = n / 26 - 1 } while n >= 0
        return s
    }
    nonisolated static func corner(_ range: String) -> (col: Int, row: Int) {
        let first = range.split(separator: ":").first.map(String.init) ?? range
        let letters = first.prefix { $0.isLetter }
        let col = letters.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 }
        return (max(0, col - 1), max(1, Int(first.dropFirst(letters.count)) ?? 1))
    }
    // Rows and columns in a range with two corners; nil when it's open-ended or a single cell.
    nonisolated static func size(_ range: String) -> (Int, Int)? {
        let ends = range.split(separator: ":").map(String.init)
        guard ends.count == 2, ends.allSatisfy({ $0.first?.isLetter == true && $0.last?.isNumber == true }) else { return nil }
        let a = corner(ends[0]), b = corner(ends[1])
        return (abs(b.row - a.row) + 1, abs(b.col - a.col) + 1)
    }
    nonisolated static func block(from cell: String, rows: Int, columns: Int) -> String {
        let c = corner(cell)
        return "\(column(c.col))\(c.row):\(column(c.col + max(1, columns) - 1))\(c.row + max(1, rows) - 1)"
    }

    private static var jumps = Int(Date().timeIntervalSince1970) % 100_000
    private static func go(_ range: String) async throws {
        guard let tab = Browser.frontTab(), isSheet(tab.url) else { throw Problem("There's no Google Sheet in the front tab. Open or switch to it first.") }
        try check()
        let parts = tab.url.components(separatedBy: "#")
        let gid = tab.url.range(of: "gid=[0-9]+", options: [.regularExpression, .backwards]).map { String(tab.url[$0]) } ?? "gid=0"
        // Only the part after # changes, so the page stays as it is and the selection moves. The count
        // keeps every address different: going to the one it's already on would reload the page.
        jumps += 1
        let (_, err) = Chrome.run("tell application \"Google Chrome\" to set URL of active tab of front window to \"\(parts[0].replacingOccurrences(of: "\"", with: ""))#\(gid)&range=\(range)&n=\(jumps)\"")
        if let err { throw Problem(err) }
        try await Task.sleep(nanoseconds: 400_000_000)
    }

    // MARK: Clipboard

    // The user's clipboard is put back as it was, whatever it held.
    static func borrowingClipboard<T>(_ work: () async throws -> T) async rethrows -> T {
        let board = NSPasteboard.general
        let kept = (board.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        func restore() {
            board.clearContents()
            let items = kept.map { pairs in let i = NSPasteboardItem(); pairs.forEach { i.setData($0.1, forType: $0.0) }; return i }
            if !items.isEmpty { board.writeObjects(items) }
        }
        do { let r = try await work(); restore(); return r } catch { restore(); throw error }
    }
    private static func paste(_ text: String) async throws {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        try await press("cmd+v", 0.6)
    }
    static func copy() async throws -> String {
        let board = NSPasteboard.general
        board.clearContents()
        let before = board.changeCount
        try await press("cmd+c", 0.2)
        for _ in 0..<40 {
            if board.changeCount != before, let s = board.string(forType: .string) { return s }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw Problem("Nothing could be copied from the page.")
    }

    // MARK: Text

    // Rows of cells, as copied: a cell holding a line break or tab comes in quotes.
    nonisolated static func split(_ text: String) -> [[String]] {
        var rows: [[String]] = [[]], cell = "", quoted = false
        let c = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        var i = 0
        while i < c.count {
            if quoted {
                if c[i] == "\"" { if i + 1 < c.count, c[i + 1] == "\"" { cell.append("\""); i += 1 } else { quoted = false } } else { cell.append(c[i]) }
            } else if c[i] == "\"", cell.isEmpty { quoted = true }
            else if c[i] == "\t" { rows[rows.count - 1].append(cell); cell = "" }
            else if c[i] == "\n" { rows[rows.count - 1].append(cell); cell = ""; rows.append([]) }
            else { cell.append(c[i]) }
            i += 1
        }
        rows[rows.count - 1].append(cell)
        return rows
    }
    nonisolated static func join(_ rows: [[String]]) -> String {
        rows.map { $0.map { $0.contains("\n") || $0.contains("\t") || $0.hasPrefix("\"") ? "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : $0 }.joined(separator: "\t") }.joined(separator: "\n")
    }
    // "12: B=Design, C=2" for every row with something in it.
    nonisolated static func describe(_ rows: [[String]], from range: String) -> String {
        let c = corner(range)
        return rows.enumerated().compactMap { r, cells in
            let full = cells.enumerated().compactMap { n, v in v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "\(column(c.col + n))=\(v.prefix(80).replacingOccurrences(of: "\n", with: "⏎"))" }
            return full.isEmpty ? nil : "\(c.row + r): \(full.joined(separator: " | "))"
        }.joined(separator: "\n")
    }

    // MARK: Actions

    // Select All takes the block around the cell first and the whole sheet next, but with nothing
    // around the cell it takes the sheet at once and then lets go of it. So: both, and the bigger.
    private static func everything() async throws -> String {
        try await press("cmd+a", 0.25)
        let one = try await copy()
        try await press("cmd+a", 0.25)
        let two = try await copy()
        return split(two).joined().count > split(one).joined().count ? two : one
    }

    // Every cell as it is now, for undoing back to.
    static func everythingNow() async throws -> String {
        try await borrowingClipboard { try await go("A1"); let t = try await everything(); try await go("A1"); return t }
    }
    static func takeBack(url: String, to before: String) -> @MainActor () async -> String? {
        { await takeBack(url: url, from: { try await everythingNow() }, to: before) }
    }
    // The file's own undo, pressed until it reads as it did before.
    static func takeBack(url: String, from now: @MainActor () async throws -> String, to before: String) async -> String? {
        func id(_ u: String) -> String { u.components(separatedBy: "/d/").last?.components(separatedBy: CharacterSet(charactersIn: "/#?")).first ?? u }
        func same(_ a: String, _ b: String) -> Bool { a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines) }
        if id(Browser.frontTab()?.url ?? "") != id(url) { _ = Chrome.focus(id(url)); try? await Task.sleep(nanoseconds: 600_000_000) }
        guard id(Browser.frontTab()?.url ?? "") == id(url) else { return "its tab isn't open any more" }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first, !app.isActive { app.activate(); try? await Task.sleep(nanoseconds: 600_000_000) }
        do {
            for _ in 0..<8 {
                try await press("cmd+z", 0.5)
                if same(try await now(), before) { return nil }
            }
            return "it doesn't read quite as it did before; check it, and use Edit › Undo or the version history"
        } catch { return (error as? Problem)?.text ?? error.localizedDescription }
    }

    static func read(_ range: String, formulas: Bool) async throws -> String {
        let r = range.isEmpty ? "A1" : range
        return try await borrowingClipboard {
            try await go(r)
            if formulas { try await press("ctrl+`", 0.8) }
            let text: String
            do { text = range.isEmpty ? try await everything() : try await copy() } catch { if formulas { try? await press("ctrl+`", 0.3) }; throw error }
            try await press("escape", 0.1)
            if formulas { try await press("ctrl+`", 0.5) }
            let cells = split(text)
            // A range past the edge of the sheet isn't selected at all, so what came back is something else.
            if let want = size(r), cells.count < want.0 || (cells.map(\.count).max() ?? 0) < want.1 {
                throw Problem("\(r) isn't all on this sheet. Read with no range to see how far it goes.")
            }
            let out = describe(cells, from: r)
            return out.isEmpty ? (range.isEmpty ? "The sheet is empty." : "Nothing in \(r).") : out
        }
    }

    static func write(_ cell: String, _ rows: [[String]]) async throws -> String {
        let width = rows.map(\.count).max() ?? 0
        guard width > 0 else { throw Problem("write needs rows.") }
        let full = rows.map { $0 + Array(repeating: "", count: width - $0.count) }
        let area = block(from: cell, rows: full.count, columns: width)
        return try await borrowingClipboard {
            try await go(area)
            let old = split(try await copy())
            try await press("escape", 0.1)
            try await go(area)
            try await paste(join(full))
            try await go(area)
            let now = split(try await copy())
            try await press("escape", 0.1)
            // Anything asked for that isn't a formula and isn't there now means the paste missed.
            let missed = full.enumerated().contains { r, cells in cells.enumerated().contains { c, v in
                !v.isEmpty && !v.hasPrefix("=") && (now.indices.contains(r) && now[r].indices.contains(c) ? now[r][c].isEmpty : true) } }
            guard !missed else { throw Problem("That didn't go in. \(area) now holds:\n\(describe(now, from: area))") }
            let errors = now.joined().filter { $0.hasPrefix("#") && $0.range(of: "^#(VALUE|REF|NAME|DIV|N/A|ERROR|NUM)", options: .regularExpression) != nil }
            let before = describe(old, from: area)
            return "Written and checked. \(area) now shows:\n\(describe(now, from: area))" + (before.isEmpty ? "" : "\nIt held before:\n\(before)")
                + (errors.isEmpty ? "" : "\nSome cells show an error (\(Set(errors).sorted().joined(separator: ", "))): fix those before finishing.")
        }
    }

    nonisolated static func pattern(_ f: String) -> String {
        switch f.lowercased().trimmingCharacters(in: .whitespaces) {
        case "gbp", "pounds", "pound", "£": return "[$£]#,##0.00"
        case "usd", "dollars", "dollar", "$": return "[$$]#,##0.00"
        case "eur", "euros", "euro", "€": return "[$€]#,##0.00"
        case "inr", "rupees", "₹": return "[$₹]#,##0.00"
        case "percent", "%": return "0.##%"
        case "number": return "#,##0.00"
        case "date": return "dd/mm/yyyy"
        default: return f
        }
    }

    static func format(_ range: String, _ format: String) async throws -> String {
        try await borrowingClipboard {
            try await go(range)
            try await run("Custom number format")
            try await Task.sleep(nanoseconds: 700_000_000)
            // On to the box itself: pasted anywhere else, this would overwrite the cells.
            var ready = false
            for _ in 0..<5 {
                if Screen.shared.focused().description.hasPrefix("textfield") { ready = true; break }
                try await press("tab", 0.2)
            }
            guard ready else { try await press("escape"); throw Problem("The number format box didn't open.") }
            try await press("cmd+a", 0.1)
            try await paste(pattern(format))
            try await press("enter", 0.9)
            try await go(range)
            let now = split(try await copy())
            try await press("escape", 0.1)
            return "Formatted \(range). It now shows:\n\(describe(now, from: range))"
        }
    }

    // One command from the sheet's menus, through its "search the menus" box.
    static func run(_ command: String) async throws {
        try await press("alt+/", 0.5)
        try check()
        InputGuard.noteOwnInput(2)
        _ = Keyboard.type(command, enter: false)
        try await Task.sleep(nanoseconds: 500_000_000)
        // Enter runs the first result, so the command has to be on show: once as typed, once as a result.
        let want = letters(command)
        let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first
        var found = false
        for _ in 0..<4 where !found {
            let words = chrome == nil ? [] : (try? await Vision.shared.words(of: chrome!)) ?? []
            found = words.filter { letters($0.text).contains(want) }.count >= 2
            if !found { try await Task.sleep(nanoseconds: 300_000_000) }
        }
        guard found else {
            try await press("escape"); try await press("escape")
            throw Problem("The sheet has no menu command called “\(command)”. Try its exact name, such as “Insert 1 row above” or “Bold”.")
        }
        try await press("enter", 0.6)
    }
    private nonisolated static func letters(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    // New rows straight under the row of `cell`, looking like it, filled in from that column.
    static func insert(under cell: String, _ rows: [[String]]) async throws -> String {
        let c = corner(cell)
        guard !rows.isEmpty, rows.count <= 50 else { throw Problem("insert needs between 1 and 50 rows.") }
        for _ in rows { try await go("\(c.row):\(c.row)"); try await run("Insert 1 row below") }
        let out = try await write("\(column(c.col))\(c.row + 1)", rows)
        return "Added under row \(c.row). Everything that was below has moved down by \(rows.count). Sums lower down may not count the new row yet: rewrite the total if it should.\n\(out)"
    }

    static func menu(_ command: String, on range: String) async throws -> String {
        if !range.isEmpty { try await go(range) }
        try await run(command)
        return "Ran “\(command)”\(range.isEmpty ? "" : " on \(range)"). Read the cells again before using their addresses: rows may have moved."
    }
}
