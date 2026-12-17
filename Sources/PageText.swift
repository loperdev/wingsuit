import AppKit

// The article on a web page, without the menus, boxes and footers around it, and any stretch of it
// the user names: "from the History heading", "the first 50 lines", "up to References".
struct PageText {
    struct Block: Equatable {
        enum Kind: Equatable { case heading(Int), text, bullet, number, table, quote, code }
        var kind: Kind
        var text: String        // Markdown inside the block: **bold**, [links](…)
        var plain: String { text.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression).replacingOccurrences(of: "**", with: "") }
        var isHeading: Bool { if case .heading = kind { true } else { false } }
        // As lines of an ordinary page, about 95 characters each.
        var lines: Int { max(1, plain.split(separator: "\n").reduce(0) { $0 + max(1, Int((Double($1.count) / 95).rounded(.up))) }) }
        var markdown: String {
            switch kind {
            case .heading(let n): String(repeating: "#", count: n) + " " + plain
            case .bullet: "- " + text
            case .number: "1. " + text
            case .quote: "*" + plain + "*"
            case .text, .table, .code: text
            }
        }
    }
    var blocks: [Block] = []
    var headings: [String] { blocks.filter(\.isHeading).map(\.plain) }

    // MARK: Reading HTML

    private static let void: Set<String> = ["br", "img", "hr", "input", "meta", "link", "source", "wbr", "area", "base", "col", "embed", "track", "param"]
    private static let dropped: Set<String> = ["script", "style", "noscript", "nav", "header", "footer", "aside", "form", "button", "svg", "iframe", "select", "textarea", "template", "dialog", "figure", "video", "audio", "math"]
    private static let junk = "(^|[\\s_-])(navbox|infobox|sidebar|toc|reflist|references|editsection|hatnote|metadata|ambox|catlinks|breadcrumbs?|cookie|banner|advert|promo|newsletter|share|social|related|recommend\\w*|comments?|noprint|sr-only|visually-hidden|vector-(header|toc|menu|dropdown|sticky|page-toolbar|column|appearance|pinnable|sitenotice|user|main-menu|page-titlebar)|mw-indicators|mbox|box-\\w+|shortdescription|portal\\w*|sistersitebox|thumb|gallery|mw-jump-link|printfooter)([\\s_-]|$)"

    init(html: String, title: String = "") {
        struct Open { let tag: String; let drop: Bool; let main: Bool }
        let b = Array(html.utf8)
        var i = 0
        var stack: [Open] = [], dropping = 0, inMain = 0, sawMain = false
        var buffer = "", kind = Block.Kind.text, lists: [String] = [], bold = 0
        var link: (href: String, start: Int)?
        var row: [String] = [], rows: [[String]] = [], tables = 0, heading: Int?
        var out: [(block: Block, main: Bool)] = []

        func squeeze(_ s: String) -> String { s.replacingOccurrences(of: "[ \\t\\n\\r\u{00a0}]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        func flush() {
            let t = squeeze(buffer).replacingOccurrences(of: "****", with: "")
            buffer = ""; link = nil
            guard t.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            out.append((Block(kind: heading.map { .heading($0) } ?? kind, text: t), inMain > 0))
        }
        func name(_ from: Int) -> (String, Int) {
            var j = from
            while j < b.count, (b[j] >= 65 && b[j] <= 90) || (b[j] >= 97 && b[j] <= 122) || (b[j] >= 48 && b[j] <= 57) { j += 1 }
            return (String(decoding: b[from..<j], as: UTF8.self).lowercased(), j)
        }
        func attr(_ tag: String, _ key: String) -> String {
            guard let r = tag.range(of: "(?:^|\\s)\(key)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", options: [.regularExpression, .caseInsensitive]) else { return "" }
            let v = tag[r].drop { $0 != "=" }.dropFirst().trimmingCharacters(in: .whitespaces)
            return PageText.unescape(v.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))
        }
        func close(_ tag: String) {
            switch tag {
            case "h1", "h2", "h3", "h4", "h5", "h6": flush(); heading = nil
            case "p", "div", "section", "article", "main", "li", "blockquote", "pre", "dd", "dt":
                if tables == 0 { flush() } else { buffer += " " }
                if tag == "li" || tag == "blockquote" || tag == "pre" { kind = .text }
            case "ul", "ol": if tables == 0 { flush() }; if !lists.isEmpty { lists.removeLast() }; kind = .text
            case "b", "strong": if bold > 0 { bold -= 1; if bold == 0, tables == 0, heading == nil { buffer += "**" } }
            case "a":
                if let l = link, l.start <= buffer.count {
                    let words = String(buffer.dropFirst(l.start))
                    if !words.trimmingCharacters(in: .whitespaces).isEmpty, !words.contains("["), !words.contains("**") { buffer = String(buffer.prefix(l.start)) + "[\(words)](\(l.href))" }
                }
                link = nil
            case "td", "th": if tables > 0 { row.append(squeeze(buffer).replacingOccurrences(of: "|", with: "/")); buffer = "" }
            case "tr": if tables > 0, !row.isEmpty { rows.append(row); row = [] }
            case "table":
                tables = max(0, tables - 1)
                if tables == 0 {
                    let width = rows.map(\.count).max() ?? 0
                    if width > 1, rows.count > 1 {
                        let full = rows.map { "| " + ($0 + Array(repeating: "", count: width - $0.count)).joined(separator: " | ") + " |" }
                        out.append((Block(kind: .table, text: ([full[0], "|" + String(repeating: "---|", count: width)] + full.dropFirst()).joined(separator: "\n")), inMain > 0))
                    }
                    rows = []; row = []; buffer = ""
                }
            default: break
            }
        }

        while i < b.count {
            if b[i] != 60 {   // text up to the next <
                var j = i
                while j < b.count, b[j] != 60 { j += 1 }
                if dropping == 0 { buffer += PageText.unescape(String(decoding: b[i..<j], as: UTF8.self)) }
                i = j
                continue
            }
            if i + 3 < b.count, b[i + 1] == 33, b[i + 2] == 45, b[i + 3] == 45 {   // <!-- -->
                var j = i + 4
                while j + 2 < b.count, !(b[j] == 45 && b[j + 1] == 45 && b[j + 2] == 62) { j += 1 }
                i = min(b.count, j + 3)
                continue
            }
            let closing = i + 1 < b.count && b[i + 1] == 47
            let (tag, after) = name(i + (closing ? 2 : 1))
            guard !tag.isEmpty else { if i + 1 < b.count, b[i + 1] == 33 || b[i + 1] == 63 { while i < b.count, b[i] != 62 { i += 1 } } else if dropping == 0 { buffer += "<" }; i += 1; continue }
            var j = after, quote: UInt8 = 0
            while j < b.count { if quote != 0 { if b[j] == quote { quote = 0 } } else if b[j] == 34 || b[j] == 39 { quote = b[j] } else if b[j] == 62 { break }; j += 1 }
            let inside = after < j ? String(decoding: b[after..<j], as: UTF8.self) : ""
            i = min(b.count, j + 1)

            if closing {
                // Pages leave tags open; close up to the one that matches, if there is one.
                guard let at = stack.lastIndex(where: { $0.tag == tag }) else { continue }
                while stack.count > at {
                    let o = stack.removeLast()
                    if dropping == 0 { close(o.tag) }
                    if o.drop { dropping -= 1 }
                    if o.main { inMain -= 1 }
                }
                continue
            }
            if tag == "br" { if dropping == 0 { if tables > 0 || heading != nil { buffer += " " } else { flush() } }; continue }
            if ["script", "style"].contains(tag) {   // what's inside isn't HTML
                let end = Array("</\(tag)".utf8)
                while i + end.count <= b.count, !zip(b[i..<(i + end.count)], end).allSatisfy({ $0 | 32 == $1 | 32 }) { i += 1 }
                while i < b.count, b[i] != 62 { i += 1 }
                i += 1
                continue
            }
            if PageText.void.contains(tag) || inside.hasSuffix("/") && tag != "a" { continue }
            if tag == "p" || tag == "li", let last = stack.last, last.tag == tag { stack.removeLast(); if dropping == 0 { close(tag) }; if last.drop { dropping -= 1 }; if last.main { inMain -= 1 } }
            let marks = attr(inside, "class") + " " + attr(inside, "id"), role = attr(inside, "role")
            let main = tag == "article" || tag == "main" || role == "main" || marks.contains("mw-parser-output")
            let citation = tag == "sup" && (marks.contains("reference") || marks.contains("noprint"))
            // Chrome writes computed styles into what it copies, so hidden things say so.
            let hidden = attr(inside, "aria-hidden") == "true" && tag != "span" || inside.range(of: "display:\\s*none", options: .regularExpression) != nil
            let drop = PageText.dropped.contains(tag) && !(tag == "header" && inMain > 0) || citation || hidden || ["navigation", "banner", "contentinfo", "complementary", "search", "dialog"].contains(role)
                || (!main && tag != "body" && tag != "html" && marks.range(of: PageText.junk, options: [.regularExpression, .caseInsensitive]) != nil)
            stack.append(Open(tag: tag, drop: drop, main: main))
            if drop { if dropping == 0 { if tables == 0, !["sup", "span", "button", "svg"].contains(tag) { flush() } }; dropping += 1 }
            if main { if dropping == 0 { flush() }; inMain += 1; sawMain = true }
            guard dropping == 0 else { continue }
            switch tag {
            case "h1", "h2", "h3", "h4", "h5", "h6": flush(); heading = Int(tag.dropFirst())
            case "p", "div", "section", "dd", "dt": if tables == 0, lists.isEmpty || !buffer.trimmingCharacters(in: .whitespaces).isEmpty { flush() }
            case "ul", "ol": if tables == 0 { flush() }; lists.append(tag)
            case "li": if tables == 0 { flush(); kind = lists.last == "ol" ? .number : .bullet }
            case "blockquote": flush(); kind = .quote
            case "pre": flush(); kind = .code
            case "b", "strong": if bold == 0, tables == 0, heading == nil { buffer += "**" }; bold += 1
            case "a": let h = attr(inside, "href"); if tables == 0, heading == nil, h.hasPrefix("http") { link = (h.replacingOccurrences(of: ")", with: "%29"), buffer.count) }
            case "table": if tables == 0 { flush(); rows = []; row = [] }; tables += 1
            default: break
            }
        }
        flush()
        // The marked article if there is a real one; else everything from the page's own title on.
        let inside = out.filter(\.main).map(\.block)
        var all = sawMain && inside.reduce(0) { $0 + $1.text.count } > 400 ? inside : out.map(\.block)
        if let h = out.firstIndex(where: { $0.block.kind == .heading(1) }) {
            if all.first(where: \.isHeading)?.kind != .heading(1) { all.insert(out[h].block, at: 0) }
            else if all.count == out.count { all = Array(all[h...]) }
        }
        if !title.isEmpty, all.first(where: \.isHeading)?.kind != .heading(1) { all.insert(Block(kind: .heading(1), text: title), at: 0) }
        // Lists of notes and links at the bottom, which nobody means by "the article".
        backMatter = all.indices.first { i in
            guard i > all.count * 3 / 5, case .heading(let n) = all[i].kind else { return false }
            return n <= 2 && PageText.back.contains(PageText.bare(all[i].plain))
        }
        blocks = all
    }
    private(set) var backMatter: Int?
    private static let back: Set<String> = ["references", "externallinks", "notes", "footnotes", "seealso", "citations", "bibliography", "furtherreading", "sources", "explanatorynotes"]

    init(plain: String) { blocks = plain.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { Block(kind: .text, text: $0) } }

    static func bare(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&ndash;", "–"), ("&mdash;", "—"), ("&hellip;", "…"), ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&ldquo;", "“"), ("&rdquo;", "”"), ("&pound;", "£"), ("&euro;", "€")] { t = t.replacingOccurrences(of: a, with: b) }
        while let r = t.range(of: "&#(x[0-9a-fA-F]+|[0-9]+);", options: .regularExpression) {
            let code = t[r].dropFirst(2).dropLast()
            let n = code.first == "x" ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
            t.replaceSubrange(r, with: n.flatMap(UnicodeScalar.init).map(String.init) ?? "")
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Choosing a stretch

    // Where the user's words are: a heading first, then the text. A spoken phrase rarely matches letter for letter.
    func find(_ words: String, from start: Int = 0) -> Int? {
        let want = PageText.bare(words.replacingOccurrences(of: "\\b(the|a|an|section|heading|paragraph|part|title|bit|chapter)\\b", with: " ", options: [.regularExpression, .caseInsensitive]))
        let exact = PageText.bare(words)
        guard !exact.isEmpty, start < blocks.count else { return nil }
        let ids = Array(blocks.indices[start...])
        func hit(_ test: (Block, String) -> Bool) -> Int? {
            for w in [exact, want] where !w.isEmpty { if let i = ids.first(where: { test(blocks[$0], w) }) { return i } }
            return nil
        }
        return hit { $0.isHeading && PageText.bare($0.plain) == $1 }
            ?? hit { $1.count >= 4 && $0.isHeading && PageText.bare($0.plain).contains($1) }
            ?? hit { $1.count >= 4 && PageText.bare($0.plain).contains($1) }
            ?? close(words, ids)
    }
    // Most of the words, for a phrase heard slightly wrong.
    private func close(_ words: String, _ ids: [Int]) -> Int? {
        let w = Set(words.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 })
        guard w.count >= 2 else { return nil }
        let best = ids.map { i in (i, w.filter { blocks[i].plain.lowercased().contains($0) }.count) }.max { $0.1 < $1.1 }
        return best.flatMap { Double($0.1) / Double(w.count) >= 0.7 ? $0.0 : nil }
    }

    enum Choice { case found([Block]), lost(String) }
    // section: one heading and what's under it. start/end: words to begin at and stop before.
    // lines: how much, counted as on an ordinary page.
    func choose(section: String = "", start: String = "", end: String = "", lines: Int = 0) -> Choice {
        guard !blocks.isEmpty else { return .lost("There's no article text on this page.") }
        var lo = 0, hi = backMatter ?? blocks.count
        if !section.isEmpty {
            guard let i = find(section) else { return .lost("No part called “\(section)”.") }
            lo = i
            hi = blocks.count
            if case .heading(let level) = blocks[i].kind { hi = blocks[(i + 1)...].firstIndex { if case .heading(let n) = $0.kind { n <= level } else { false } } ?? blocks.count } else { hi = i + 1 }
        }
        if !start.isEmpty {
            guard let i = find(start) else { return .lost("“\(start)” isn't on the page.") }
            lo = i
            if i >= hi { hi = blocks.count }
        }
        if !end.isEmpty {
            guard let i = find(end, from: lo + 1) else { return .lost("“\(end)” doesn't come after the start.") }
            // Stops before a heading, but takes in the paragraph the words are in.
            hi = blocks[i].isHeading ? i : i + 1
        }
        var picked = Array(blocks[lo..<max(lo, hi)])
        if lines > 0 {
            var left = lines, some: [Block] = []
            for b in picked { if left <= 0 { break }; some.append(b); left -= b.lines }
            while some.last?.isHeading == true, some.count > 1 { some.removeLast() }
            picked = some
        }
        return picked.isEmpty ? .lost("There's nothing between those two places.") : .found(picked)
    }
    static func markdown(_ b: [Block]) -> String {
        var out = ""
        for (i, x) in b.enumerated() {
            let list = { (k: Block.Kind) in k == .bullet || k == .number }
            out += (i == 0 ? "" : list(x.kind) && list(b[i - 1].kind) ? "\n" : "\n\n") + x.markdown
        }
        return out
    }
    static func plain(_ b: [Block]) -> String {
        b.map { x in x.kind == .bullet ? "• " + x.plain : x.kind == .table ? x.plain.components(separatedBy: "\n").filter { !$0.hasPrefix("|---") }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "| ")).replacingOccurrences(of: " | ", with: "\t") }.joined(separator: "\n") : x.plain }.joined(separator: "\n\n")
    }

    // MARK: The page in front

    // Copied out of Chrome as the user sees it, signed in and all; a public page that won't copy is fetched.
    @MainActor static func front() async throws -> PageText {
        guard let tab = Browser.frontTab(), tab.url.hasPrefix("http") else { throw Sheets.Problem("There's no web page in Chrome's front tab.") }
        let title = tab.title.components(separatedBy: CharacterSet(charactersIn: "|–—")).first!.components(separatedBy: " - ").first!.trimmingCharacters(in: .whitespaces)
        let copied: PageText? = try? await Sheets.borrowingClipboard {
            try await Sheets.press("escape", 0.1)
            try await Sheets.press("cmd+a", 0.35)
            let text = try await Sheets.copy()
            let html = NSPasteboard.general.string(forType: .html) ?? ""
            let page = await Task.detached { html.isEmpty ? PageText(plain: text) : PageText(html: html, title: title) }.value
            return page.blocks.isEmpty ? PageText(plain: text) : page
        }
        Chrome.letGo()
        if let copied, copied.blocks.reduce(0, { $0 + $1.text.count }) > 300 { return copied }
        if let url = URL(string: tab.url), let (data, _) = try? await URLSession.shared.data(from: url) {
            let page = await Task.detached { PageText(html: String(decoding: data, as: UTF8.self), title: title) }.value
            if !page.blocks.isEmpty { return page }
        }
        throw Sheets.Problem("The text of this page couldn't be copied.")
    }
}
