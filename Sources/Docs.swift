import AppKit

// Google Docs in the user's own Chrome. A document's text is a drawing, not a page, so it's worked
// the way a person would: copied out to read, pasted in (with headings, lists and tables) to write,
// and read again to check. Shares its careful key presses and clipboard with Sheets.
@MainActor
enum Docs {
    nonisolated static func isDoc(_ url: String) -> Bool { url.contains("docs.google.com/document/d/") }

    private static func front() throws {
        guard let tab = Browser.frontTab(), isDoc(tab.url) else { throw Sheets.Problem("There's no Google Doc in the front tab. Open or switch to it first.") }
        try Sheets.check()
    }

    // MARK: Text

    // The Markdown people and models write, as HTML that Docs turns into real headings, lists and tables.
    nonisolated static func html(_ markdown: String) -> String {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
        func inline(_ s: String) -> String {
            var t = esc(s)
            for (p, r) in [("\\[([^\\]]+)\\]\\((https?://[^)\\s]+)\\)", "<a href=\"$2\">$1</a>"), ("\\*\\*(.+?)\\*\\*", "<b>$1</b>"), ("(?<![*\\w])\\*([^*\\s][^*]*?)\\*(?![*\\w])", "<i>$1</i>"), ("`([^`]+)`", "<code>$1</code>")] {
                t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
            }
            return t
        }
        func cells(_ l: String) -> [String] {
            var t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|") { t.removeLast() }
            return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out = "", list = "", i = 0
        func close() { if !list.isEmpty { out += "</\(list)>"; list = "" } }
        while i < lines.count {
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            if l.isEmpty { close() }
            else if let m = l.range(of: "^#{1,6} ", options: .regularExpression) {
                close()
                let n = l[m].count - 1
                out += "<h\(n)>\(inline(String(l[m.upperBound...])))</h\(n)>"
            } else if l.contains("|"), i + 1 < lines.count, lines[i + 1].range(of: "^\\s*\\|?\\s*:?-{2,}:?\\s*(\\|\\s*:?-{2,}:?\\s*)*\\|?\\s*$", options: .regularExpression) != nil {
                close()
                out += "<table border=\"1\"><tr>" + cells(l).map { "<td><b>\(inline($0))</b></td>" }.joined() + "</tr>"
                i += 2
                while i < lines.count, lines[i].contains("|") { out += "<tr>" + cells(lines[i]).map { "<td>\(inline($0))</td>" }.joined() + "</tr>"; i += 1 }
                out += "</table>"
                continue
            } else if let m = l.range(of: "^([-*•]|[0-9]+[.)]) ", options: .regularExpression) {
                let kind = l.first!.isNumber ? "ol" : "ul"
                if list != kind { close(); out += "<\(kind)>"; list = kind }
                out += "<li>\(inline(String(l[m.upperBound...])))</li>"
            } else if l.range(of: "^(-{3,}|\\*{3,})$", options: .regularExpression) != nil { close(); out += "<hr>" }
            else { close(); out += "<p>\(inline(l))</p>" }
            i += 1
        }
        close()
        return "<meta charset=\"utf-8\">" + out
    }
    // Letters and numbers only, for checking that what went in is there.
    nonisolated static func bare(_ s: String) -> String {
        s.replacingOccurrences(of: "\\]\\(https?://[^)]*\\)", with: "", options: .regularExpression).lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // Lines of `markdown` that aren't in `text`. List numbers and table bars are drawn, not written.
    nonisolated static func missing(_ markdown: String, in text: String) -> [String] {
        let there = bare(text)
        return markdown.components(separatedBy: "\n").flatMap { l -> [String] in
            let t = l.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "^([-*•]|[0-9]+[.)]|#{1,6}) ", with: "", options: .regularExpression)
            return t.hasPrefix("|") ? t.components(separatedBy: "|") : [t]
        }.filter { !bare($0).isEmpty && !there.contains(bare($0)) }
    }

    private static func paste(_ markdown: String) async throws {
        let board = NSPasteboard.general
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(html(markdown), forType: .html)
        item.setString(markdown, forType: .string)
        board.writeObjects([item])
        try await Sheets.press("cmd+v", 1.0)
    }
    private static func all() async throws -> String {
        try await Sheets.press("cmd+a", 0.3)
        return try await Sheets.copy()
    }

    // MARK: Actions

    static func read() async throws -> String {
        try await Sheets.borrowingClipboard {
            try front()
            let text = try await all()
            // Let go of the selection, so a stray key can't replace the whole document.
            try await Sheets.press("right", 0.1)
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "The document is empty." : String(t.prefix(20000)) + (t.count > 20000 ? "\n… (\(t.count - 20000) more characters)" : "")
        }
    }

    // place: end, start, or all (the whole document is replaced).
    static func write(_ markdown: String, at place: String) async throws -> String {
        try await Sheets.borrowingClipboard {
            try front()
            let old = (try? await all()) ?? ""
            let before = bare(old)
            was = old
            switch place {
            case "all": break
            case "start": try await Sheets.press("cmd+up", 0.2)
            default:
                try await Sheets.press("cmd+down", 0.2)
                if !before.isEmpty, !old.hasSuffix("\n") { try await Sheets.press("enter", 0.2) }
            }
            try await paste(markdown)
            let now = try await all()
            let after = bare(now)
            try await Sheets.press("right", 0.1)
            let lost = missing(markdown, in: now)
            guard lost.isEmpty else { throw Sheets.Problem("Not all of that went in. Missing: \(lost.prefix(3).map { "“\($0.prefix(60))”" }.joined(separator: ", ")). Read the document before trying again, so nothing is added twice.") }
            if place != "all", !before.isEmpty, !after.contains(before.prefix(200)) { throw Sheets.Problem("The new text is in, but some of what was there has changed. Press cmd+z to take it back, then read the document.") }
            return "Written and checked: \(markdown.split(separator: "\n").count) lines \(place == "all" ? "replacing the whole document" : "at the \(place == "start" ? "start" : "end")")."
        }
    }

    // The document before the last change, and the way back to it: the document's own undo, pressed
    // until it reads as it did.
    private static var was = ""
    static func takeBack(url: String) -> @MainActor () async -> String? {
        let before = was
        return { await Sheets.takeBack(url: url, from: { try await Sheets.borrowingClipboard { let t = try await all(); try await Sheets.press("right", 0.1); return t } }, to: before) }
    }

    // A new document with this in it. Waits for the page to be ready for typing.
    static func create(_ title: String, _ markdown: String) async throws -> String {
        var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-_.~")
        let name = title.addingPercentEncoding(withAllowedCharacters: ok) ?? "Untitled"
        let (_, err) = Chrome.run("tell application \"Google Chrome\"\nif (count windows) = 0 then make new window\ntell front window to make new tab with properties {URL:\"https://docs.google.com/document/create?title=\(name)\"}\nactivate\nend tell")
        if let err { throw Sheets.Problem(err) }
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 400_000_000)
            if let t = Browser.frontTab(), isDoc(t.url), Screen.shared.focused().description.contains("Document content") { break }
        }
        guard let t = Browser.frontTab(), isDoc(t.url) else { throw Sheets.Problem("The new document didn't open.") }
        try await Task.sleep(nanoseconds: 600_000_000)
        return try await write(markdown, at: "end")
    }

    // Every place the words appear, through the document's own Find and replace.
    static func replace(_ old: String, with new: String) async throws -> String {
        try await Sheets.borrowingClipboard {
            try front()
            let before = try await all()
            was = before
            try await Sheets.press("right", 0.1)
            let count = before.components(separatedBy: old).count - 1
            guard count > 0 else { throw Sheets.Problem("“\(old)” isn't in the document, letter for letter. Read it and copy the exact words.") }
            try await Sheets.press("cmd+shift+h", 0.9)
            try await field(old)
            try await Sheets.press("tab", 0.4)
            try await field(new)
            let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first
            let button = chrome == nil ? nil : try await Vision.shared.words(of: chrome!).first { $0.text.lowercased().replacingOccurrences(of: " ", with: "") == "replaceall" }
            guard let button else { try? await Sheets.press("escape"); throw Sheets.Problem("Find and replace didn't open.") }
            try Sheets.check()
            _ = await Vision.shared.run("left_click", ["coordinate": [NSNumber(value: Double(button.at.x)), NSNumber(value: Double(button.at.y))]])
            try await Task.sleep(nanoseconds: 700_000_000)
            try await Sheets.press("escape", 0.4)
            let after = try await all()
            try await Sheets.press("right", 0.1)
            let left = after.components(separatedBy: old).count - 1
            guard left < count || new.contains(old) else { throw Sheets.Problem("Nothing was replaced.") }
            return "Replaced “\(old)” with “\(new)” in \(count) place\(count == 1 ? "" : "s")."
        }
    }
    // Into a box in a dialog, and only a box: typed anywhere else it would change the document.
    private static func field(_ text: String) async throws {
        guard Screen.shared.focused().description.hasPrefix("textfield") || Screen.shared.focused().description.hasPrefix("search") else { try? await Sheets.press("escape"); throw Sheets.Problem("Find and replace didn't open.") }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        try await Sheets.press("cmd+a", 0.1)
        if text.isEmpty { try await Sheets.press("delete", 0.1) } else { try await Sheets.press("cmd+v", 0.3) }
    }

    static func menu(_ command: String) async throws -> String {
        try front()
        try await Sheets.run(command)
        return "Ran “\(command)”."
    }
}
