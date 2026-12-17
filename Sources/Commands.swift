import AppKit
import ApplicationServices

indirect enum Command: Equatable {
    case open(String)
    case switchTo(String)
    case switchBack
    case tab(String)
    case nextTab
    case previousTab
    case closeTab
    case newTab(String)
    case type(String, enter: Bool)
    // "" is the window or app in front.
    case minimise(String)
    case closeWindow
    case resize(String)
    case keys(String, said: String)
    case quit(String)
    case scroll(String)
    case media(String)
    case sequence([Command])
    // The character itself: "come here", "go to the top right", "go to the other screen", "hide".
    case moveOrb(String)
    case unknown(String)
}

// Moves the character; the app fills this in. Returns what to say.
@MainActor var moveCharacterHook: (String) -> String = { _ in "I can't move right now." }

private func words(_ s: String) -> String {
    s.lowercased()
        .replacingOccurrences(of: "[^a-z0-9.' ]", with: " ", options: .regularExpression)
        .replacingOccurrences(of: "\\.(?=\\s|$)", with: " ", options: .regularExpression)
        .split(separator: " ").joined(separator: " ")
}

private func match(_ s: String, _ pattern: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    if m.numberOfRanges < 2 { return "" }
    guard let r = Range(m.range(at: 1), in: s) else { return "" }
    return String(s[r]).trimmingCharacters(in: .whitespaces)
}

// "Can you open, open Chrome please" → "open chrome": the politeness and stutters of speech.
private func plain(_ s: String) -> String {
    var t = s.replacingOccurrences(of: "\\b(\\w+)(?: \\1\\b)+", with: "$1", options: .regularExpression)
    let lead = "^(?:(?:hey |hi )?(?:wilco|wingsuit)|please|can you|could you|would you|will you|can we|i want you to|i need you to|just|okay|ok|now|and|then|um|uh|so|quickly|great|perfect|cool|alright|all right|right|yes|yeah|yep|mate) "
    let tail = " (?:please|for me|now|thanks|thank you|real quick|quickly|wilco|wingsuit)$"
    while let r = t.range(of: lead, options: .regularExpression) { t.removeSubrange(r) }
    while let r = t.range(of: tail, options: .regularExpression) { t.removeSubrange(r) }
    return t
}

func parse(_ raw: String) -> Command {
    let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let one = parseOne(original, plain(words(original)))
    guard case .type = one else {
        // "minimise Terminal and open Chrome": only when every part is a command by itself.
        let parts = plain(words(original)).components(separatedBy: " and ").map(plain)
        if (2...4).contains(parts.count) {
            let all = parts.map { parseOne($0, $0) }
            if all.allSatisfy(reflex) { return .sequence(all) }
        }
        return one
    }
    return one
}

// Commands that can run at once. Anything vague ("open this", "open the report file") goes to Claude.
func reflex(_ cmd: Command) -> Bool {
    switch cmd {
    case .open(let q), .switchTo(let q):
        if q.range(of: "\\b(this|that|it|these|those|file|folder|document|page|note|profile|with)\\b", options: .regularExpression) != nil { return false }
        return Apps.shared.find(q) != nil
    case .minimise(let q), .quit(let q): return q.isEmpty || Apps.shared.running(q) != nil
    case .sequence(let all): return all.allSatisfy(reflex)
    case .unknown: return false
    default: return true
    }
}

// "a new tab and open Wikipedia": more than one thing, so not a search for all of it.
private func several(_ q: String) -> Bool { q.range(of: "\\b(and|then)\\b", options: .regularExpression) != nil }

private func parseOne(_ original: String, _ s: String) -> Command {

    // "type …" keeps the spoken text as recognised (capitals, punctuation), minus the leading verb.
    if s.hasPrefix("type ") {
        var text = original.replacingOccurrences(of: "^.*?\\b[Tt]ype[,:]?\\s+", with: "", options: .regularExpression)
        var enter = false
        for suffix in ["and press enter", "and hit enter", "then press enter", "then enter", "and press return", "and send"] {
            if let r = text.range(of: "[,]?\\s+\(suffix)[.!]?$", options: [.regularExpression, .caseInsensitive]) {
                text.removeSubrange(r)
                enter = true
                break
            }
        }
        if text.hasSuffix(".") && !text.dropLast().contains(".") { text.removeLast() }
        return .type(text, enter: enter)
    }

    if match(s, "^(?:go to |switch to |show |open )?(?:the )?next tab$") != nil { return .nextTab }
    if match(s, "^(?:go to |switch to |show |open )?(?:the )?(?:previous|prev|last) tab$") != nil { return .previousTab }
    if match(s, "^close (?:this |the |that )?tab$") != nil { return .closeTab }
    if let q = match(s, "^(?:open )?(?:a )?new tab(?: for| with| to)? ?(.*)$") { return several(q) ? .unknown(original) : .newTab(q) }
    // Google's own addresses for a blank file, and the sites people name like apps.
    if let q = match(s, "^(?:open|create|make|start) (?:up )?(?:a |an )?(?:new |blank |empty )+(?:google )?(sheet|spreadsheet|doc|document|slides?|presentation|form)(?: in (?:google )?chrome)?$"), s.contains("google") {
        return .newTab(q.hasPrefix("s") && !q.hasPrefix("slide") ? "https://sheets.new" : q.hasPrefix("doc") ? "https://docs.new" : q == "form" ? "https://forms.new" : "https://slides.new")
    }
    if let q = match(s, "^(?:open|go to|show me|show) (?:up )?(?:my )?(google sheets?|google docs?|google drive|google calendar|google slides|gmail|youtube)$"), Apps.shared.find(q)?.name.lowercased() != q {
        let site = ["sheet": "https://sheets.google.com", "doc": "https://docs.google.com", "drive": "https://drive.google.com", "calendar": "https://calendar.google.com", "slide": "https://slides.google.com", "gmail": "https://mail.google.com", "youtube": "https://www.youtube.com"].first { q.contains($0.key) }?.value
        if let site { return .newTab(site) }
    }
    if let q = match(s, "^open (.+) in (?:a )?new tab$") { return several(q) ? .unknown(original) : .newTab(q) }
    if let q = match(s, "^google (?:for )?(.+)$") { return .newTab("search:" + q) }
    if let q = match(s, "^(?:go to |switch to |show |open |back to )?(?:the |my )?(.+?) tab$"), q.split(separator: " ").count <= 4, q.range(of: "^(look|find|check|read|tell|close|copy|what|which|is|in)\\b", options: .regularExpression) == nil { return .tab(q) }

    if match(s, "^(?:come here|come to me|come over here|come closer|follow me|come to the mouse)$") != nil { return .moveOrb("cursor") }
    if let q = match(s, "^(?:go|move|jump|fly|hop)(?: over)? to (?:the )?(top left|top right|bottom left|bottom right)(?: corner)?(?: of the screen)?$") { return .moveOrb(q) }
    if match(s, "^(?:go|move|jump|fly|hop)(?: over)? to (?:the )?(?:other|second|next) (?:screen|display|monitor)$") != nil { return .moveOrb("other screen") }
    if let q = match(s, "^(?:go|move|jump|fly|hop)(?: over)? to (?:the )?(.+?) (?:screen|display|monitor)$") { return .moveOrb("screen: " + q) }
    if match(s, "^(?:sit|go|move) (?:next to|beside|by) (?:this|the) (?:window|app)$") != nil { return .moveOrb("window") }
    if match(s, "^(?:hide|hide yourself|go away|get out of the way|out of the way|disappear)$") != nil { return .moveOrb("hide") }
    if match(s, "^(?:come back|show yourself|appear|where are you)$") != nil { return .moveOrb("show") }
    if match(s, "^(?:open|show|show me) (?:wingsuit|(?:your |the )?(?:settings|window|dashboard))$") != nil { return .moveOrb("settings") }
    if match(s, "^(?:show|show me|show us|do) (?:all )?(?:your |the )?(?:states|looks|faces|moves|costumes|modes|expressions|tour)(?: please)?$") != nil { return .moveOrb("showcase") }
    let here = "(?:it|this|that|the window|this window|that window|this app|that app|current window|the current window)"
    if match(s, "^(?:minimi[sz]e|shrink)(?: \(here))?$") != nil { return .minimise("") }
    if let q = match(s, "^(?:minimi[sz]e|shrink) (?:the |my )?(.+?)(?: app| window| windows)?$") { return .minimise(q) }
    let win = "(?:it|this|that|the window|this window|that window|the current window)"
    if let q = match(s, "^(?:make|resize) \(win) (?:to )?(bigger|larger|smaller|full screen|fullscreen|half(?: the screen)?|half size)$") { return .resize(q) }
    if match(s, "^(?:maximi[sz]e|fill the screen)(?: \(win))?$") != nil { return .resize("fill") }
    if match(s, "^(?:resize|restore)(?: \(win))?$") != nil { return .resize("half") }
    if let q = match(s, "^(?:move|put|snap) \(win) (?:to|on) (?:the )?(left|right)(?: half| side)?(?: of the screen)?$") { return .resize(q) }
    if match(s, "^cent(?:re|er) \(win)$") != nil { return .resize("centre") }
    if match(s, "^copy(?: (?:this|that|it|the selection))?$") != nil { return .keys("cmd+c", said: "Copied") }
    if match(s, "^paste(?: (?:this|that|it))?(?: here)?$") != nil { return .keys("cmd+v", said: "Pasted") }
    if match(s, "^select (?:all|everything)$") != nil { return .keys("cmd+a", said: "Selected all") }
    if match(s, "^close (?:it|this|that|the window|this window|that window|current window|the current window)$") != nil { return .closeWindow }
    if let q = match(s, "^(?:close|quit|exit) (?:the |my )?(.+?)(?: app)?$") { return .quit(q) }
    if let q = match(s, "^scroll(?: to the)? (up|down|top|bottom)(?: a (?:bit|little))?$") { return .scroll(q) }
    if match(s, "^(?:pause|pause (?:it|this|that|the (?:video|music|song)|music|video))$") != nil { return .media("pause") }
    if match(s, "^(?:play|resume|unpause|play (?:it|this|that|the (?:video|music|song)|music|video)|resume (?:it|the (?:video|music)))$") != nil { return .media("play") }
    if match(s, "^(?:switch back|previous app|last app)$") != nil { return .switchBack }
    if let q = match(s, "^(?:switch to|go to|show me|show|bring up|back to) (?:the |my )?(.+)$") { return .switchTo(q) }
    if let q = match(s, "^(?:open up|open|launch|start|run) (?:the |my )?(.+?)(?: app)?$") { return .open(q) }
    // Run together by the recogniser: "OpenText Edit".
    if let q = match(s, "^open([a-z]{4,}.*)$"), Apps.shared.find(q)?.name.lowercased().replacingOccurrences(of: " ", with: "") == q.replacingOccurrences(of: " ", with: "") { return .open(q) }
    return .unknown(original)
}

// MARK: - Apps

final class Apps {
    static let shared = Apps()
    private var index: [(name: String, url: URL)] = []
    private let aliases = [
        "chrome": "google chrome", "google": "google chrome", "vs code": "visual studio code", "vscode": "visual studio code",
        "code": "visual studio code", "settings": "system settings", "preferences": "system settings",
        "system preferences": "system settings", "word": "microsoft word", "excel": "microsoft excel",
        "powerpoint": "microsoft powerpoint", "outlook": "microsoft outlook", "teams": "microsoft teams",
        "app store": "app store", "mail": "mail", "files": "finder",
    ]
    private var history: [NSRunningApplication] = []

    init() {
        refresh()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier, let self else { return }
            self.history.removeAll { $0.processIdentifier == app.processIdentifier }
            self.history.append(app)
            if self.history.count > 10 { self.history.removeFirst() }
        }
        if let front = NSWorkspace.shared.frontmostApplication { history.append(front) }
    }

    // Exact or leading name of an app that is open now: closing and minimising never act on a guess.
    func running(_ spoken: String) -> NSRunningApplication? {
        let q = words(spoken)
        let name = aliases[q] ?? q
        let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return open.first { $0.localizedName?.lowercased() == name } ?? open.first { name.count >= 3 && $0.localizedName?.lowercased().hasPrefix(name) == true }
    }

    // The app the user is looking at, which is never Wingsuit itself.
    func front() -> NSRunningApplication? {
        let f = NSWorkspace.shared.frontmostApplication
        return f?.bundleIdentifier == Bundle.main.bundleIdentifier ? history.last { !$0.isTerminated } : f
    }

    func refresh() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var found: [(String, URL)] = []
        for dir in ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications"] {
            for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where item.hasSuffix(".app") {
                found.append((String(item.dropLast(4)).lowercased(), URL(fileURLWithPath: dir).appendingPathComponent(item)))
            }
        }
        index = found
    }

    func find(_ spoken: String) -> (name: String, url: URL)? {
        var q = words(spoken).replacingOccurrences(of: "\\b(app|application|the)\\b", with: "", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        q = aliases[q] ?? q
        guard !q.isEmpty else { return nil }
        // Running apps first: covers apps outside the scanned folders (Finder) and is what "switch to" means.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let name = app.localizedName?.lowercased(), let url = app.bundleURL, name == q || name.hasPrefix(q) {
                return (name: app.localizedName ?? name, url: url)
            }
        }
        let hit = index.first { $0.name == q }
            ?? index.first { $0.name.hasPrefix(q) }
            ?? index.first { $0.name.contains(q) }
            ?? index.first { app in q.split(separator: " ").allSatisfy { app.name.contains($0) } }
            ?? index.first { $0.name.replacingOccurrences(of: " ", with: "") == q.replacingOccurrences(of: " ", with: "") }
            ?? closest(q)
        if hit == nil, index.count < 5000 { refresh() }
        return hit.map { (name: displayName($0.url), url: $0.url) }
    }

    // Speech often mishears app names slightly ("spotfy"); accept a close spelling of a whole name.
    private func closest(_ q: String) -> (name: String, url: URL)? {
        guard q.count >= 4 else { return nil }
        let limit = q.count >= 8 ? 2 : 1
        return index.map { ($0, distance($0.name, q)) }.filter { $0.1 <= limit }.min { $0.1 < $1.1 }?.0
    }

    private func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var prev = row[0]
            row[0] = i
            for j in 1...max(b.count, 1) where !b.isEmpty {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return row[b.count]
    }

    func displayName(_ url: URL) -> String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }

    // LaunchServices brings an app forward reliably even from a background app, unlike NSRunningApplication.activate.
    func bringForward(_ url: URL, done: @escaping (String?) -> Void) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            DispatchQueue.main.async { done(error?.localizedDescription) }
        }
    }

    func previous() -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return history.last { $0.processIdentifier != front && !$0.isTerminated }
    }
}

// MARK: - Chrome

enum Chrome {
    // WINGSUIT_HELPER_ONLY=1: browse through the Chrome helper alone and never look at Chrome itself.
    // For filming and testing in a separate browser, with the user's own Chrome left out of it.
    static let helperOnly = ProcessInfo.processInfo.environment["WINGSUIT_HELPER_ONLY"] != nil
    static var running: Bool { !helperOnly && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty }

    private static func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }

    // macOS doesn't say which app it refused, so name every app the script talks to.
    static func notAllowed(_ source: String) -> String {
        let re = try! NSRegularExpression(pattern: "\\bapplication\\s+\"([^\"]+)\"", options: .caseInsensitive)
        var apps: [String] = []
        for m in re.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            let name = String(source[Range(m.range(at: 1), in: source)!])
            if !apps.contains(name) { apps.append(name) }
        }
        let who = apps.isEmpty ? "that app" : apps.joined(separator: " and ")
        return "Allow Wingsuit to control \(who) in System Settings › Privacy & Security › Automation."
    }

    static func run(_ source: String) -> (String?, String?) {
        if helperOnly, source.contains("Google Chrome") { return (nil, "Chrome isn't used in this mode.") }
        var error: NSDictionary?
        let out = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            let msg = error[NSAppleScript.errorMessage] as? String ?? "AppleScript failed"
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            return (nil, code == -1743 ? notAllowed(source) : msg)
        }
        return (out?.stringValue ?? "", nil)
    }

    // Tries the whole phrase first, then its longest word, so "go to my gmail tab" finds "Inbox – Gmail".
    static func focus(_ query: String) -> String {
        guard running else { return "Chrome isn't open." }
        let terms = [query] + query.split(separator: " ").map(String.init).filter { $0.count > 2 }.sorted { $0.count > $1.count }
        for term in terms {
            let (out, err) = run("""
            tell application "Google Chrome"
              repeat with w from 1 to count windows
                set ts to tabs of window w
                repeat with i from 1 to count ts
                  set t to item i of ts
                  if (title of t contains "\(esc(term))") or (URL of t contains "\(esc(term))") then
                    set active tab index of window w to i
                    set index of window w to 1
                    activate
                    return title of t
                  end if
                end repeat
              end repeat
            end tell
            return ""
            """)
            if let err { return err }
            if let out, !out.isEmpty { return "Tab: \(out)" }
        }
        return "No Chrome tab matches “\(query)”."
    }

    // Runs JavaScript in the active tab. Needs Chrome's View › Developer › Allow JavaScript from Apple Events.
    static func js(_ code: String) -> (String?, String?) {
        let escaped = code.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " ")
        let (out, err) = run("tell application \"Google Chrome\" to execute active tab of front window javascript \"\(escaped)\"")
        if let err, err.lowercased().contains("javascript") {
            return (nil, "Chrome blocks this: turn on View › Developer › Allow JavaScript from Apple Events in Chrome.")
        }
        return (out, err)
    }

    // Clears a selection on the page without clicking anything on it.
    static func letGo() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.google.Chrome" else { return }
        _ = Keyboard.shortcut("left")
    }

    // Until the page has loaded, or can be read: shops go on loading adverts long after that.
    // `from` is the title of the page being left, so its words aren't taken for the new one's.
    @MainActor static func waitForLoad(timeout: TimeInterval = 8, from: String? = nil) async {
        let start = Date()
        try? await Task.sleep(nanoseconds: 400_000_000)
        while Date().timeIntervalSince(start) < timeout {
            let (out, _) = run("tell application \"Google Chrome\" to return ((loading of active tab of front window) as text) & (title of active tab of front window)")
            guard let out, out.hasPrefix("true") else { break }
            let title = String(out.dropFirst(4))
            if let from, Date().timeIntervalSince(start) > 1.2, arrived(title, from: from), Vision.permitted,
               let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first,
               let words = try? await Vision.shared.words(of: app), words.count >= 25 { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    // A tab on its way somewhere is called by its address, "Untitled", or still by the old page's name.
    nonisolated static func arrived(_ title: String, from: String) -> Bool {
        !title.isEmpty && title != from && title != "Untitled" && title != "New Tab" && title.contains(" ") || title.range(of: "^[^/ ]+\\.[a-z.]+$", options: [.regularExpression, .caseInsensitive]) != nil && title != from
    }

    static func step(_ delta: Int) -> String {
        guard running else { return "Chrome isn't open." }
        let (out, err) = run("""
        tell application "Google Chrome"
          tell front window
            set n to count tabs
            set active tab index to ((active tab index - 1 + \(delta) + n) mod n) + 1
            set t to title of active tab
          end tell
          activate
          return t
        end tell
        """)
        return err ?? "Tab: \(out ?? "")"
    }

    static func closeActive() -> String {
        guard running else { return "Chrome isn't open." }
        let (out, err) = run("""
        tell application "Google Chrome"
          set t to title of active tab of front window
          close active tab of front window
          return t
        end tell
        """)
        return err ?? "Closed “\(out ?? "")”"
    }

    static func newTab(_ what: String) -> String {
        let url: String
        if what.hasPrefix("search:") || (!what.isEmpty && !what.contains(".")) {
            let q = what.replacingOccurrences(of: "search:", with: "")
            url = "https://www.google.co.uk/search?q=" + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)
        } else if what.isEmpty {
            url = "chrome://newtab/"
        } else {
            url = what.hasPrefix("http") ? what : "https://" + what.replacingOccurrences(of: " ", with: "")
        }
        let (_, err) = run("""
        tell application "Google Chrome"
          if (count windows) = 0 then make new window
          tell front window to make new tab with properties {URL:"\(esc(url))"}
          activate
        end tell
        """)
        return err ?? (what.isEmpty ? "New tab" : "Opened \(what.replacingOccurrences(of: "search:", with: "Search: "))")
    }
}

// MARK: - Typing

enum Keyboard {
    static func trusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    // Types into whatever app has focus. Unicode strings go in short chunks; posting them is how
    // dictation-style tools insert text without touching the clipboard.
    static func type(_ text: String, enter: Bool) -> String {
        guard trusted(prompt: true) else { return "Allow Wingsuit in System Settings › Privacy & Security › Accessibility, then try again." }
        let src = CGEventSource(stateID: .hidSystemState)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                ev.flags = []
                ev.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                ev.post(tap: .cghidEventTap)
            }
            usleep(6000)
            i += 16
        }
        if enter {
            for down in [true, false] {
                let ev = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: down)
                ev?.flags = []
                ev?.post(tap: .cghidEventTap)
            }
        }
        return enter ? "Typed and sent" : "Typed"
    }

    private static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "enter": 36, "return": 36, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "backspace": 51, "delete": 51, "escape": 53, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "forwarddelete": 117,
    ]

    // "cmd+shift+t" → key code and modifier flags.
    static func parse(_ spec: String) -> (CGKeyCode, CGEventFlags)? {
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        for part in spec.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init) {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            default: key = codes[part]
            }
        }
        guard let key else { return nil }
        return (key, flags)
    }

    // "cmd+shift+t" style shortcuts, posted to the front app.
    static func shortcut(_ spec: String) -> String {
        guard trusted(prompt: true) else { return "Allow Wingsuit in System Settings › Privacy & Security › Accessibility, then try again." }
        guard let (key, flags) = parse(spec) else { return "Unknown key in “\(spec)”." }
        // Pressed as a hand would: the modifiers go down first and come up last. Web apps such as
        // Google Sheets ignore a ⌘V whose ⌘ was never pressed.
        let src = CGEventSource(stateID: .hidSystemState)
        func post(_ k: CGKeyCode, _ down: Bool, _ f: CGEventFlags) {
            let ev = CGEvent(keyboardEventSource: src, virtualKey: k, keyDown: down)
            ev?.flags = f
            ev?.post(tap: .cghidEventTap)
            usleep(12_000)
        }
        let held = [(CGEventFlags.maskCommand, CGKeyCode(55)), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59)].filter { flags.contains($0.0) }
        var on: CGEventFlags = []
        for (f, k) in held { on.insert(f); post(k, true, on) }
        post(key, true, flags)
        post(key, false, flags)
        for (f, k) in held.reversed() { on.remove(f); post(k, false, on) }
        return "Pressed"
    }
}

// MARK: - Windows

enum Windows {
    private static func list(_ app: NSRunningApplication) -> [AXUIElement] {
        var v: CFTypeRef?
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 1)
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &v) == .success else { return [] }
        return v as? [AXUIElement] ?? []
    }

    private static func focused(_ app: NSRunningApplication) -> AXUIElement? {
        var v: CFTypeRef?
        let el = AXUIElementCreateApplication(app.processIdentifier)
        guard AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private static func minimised(_ w: AXUIElement) -> Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &v) == .success && (v as? Bool) == true
    }

    // A full-screen window can't be moved or minimised until it has come back, which macOS animates.
    private static func leaveFullScreen(_ w: AXUIElement) {
        func full() -> Bool { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &v) == .success && (v as? Bool) == true }
        guard full() else { return }
        AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanFalse)
        for _ in 0..<30 where full() { usleep(50_000) }
        usleep(700_000)
    }

    // A named app minimises all its windows; "this" only the one in front.
    static func minimise(_ q: String) -> String {
        guard Keyboard.trusted(prompt: true) else { return "Allow Wingsuit in System Settings › Privacy & Security › Accessibility, then try again." }
        guard let app = q.isEmpty ? Apps.shared.front() : Apps.shared.running(q) else { return "I can't find that app open." }
        let name = app.localizedName ?? q
        let targets = q.isEmpty ? (focused(app) ?? list(app).first).map { [$0] } ?? [] : list(app).filter { !minimised($0) }
        guard !targets.isEmpty else { return q.isEmpty ? "I can't find a window to minimise." : "\(name) has no open window." }
        for w in targets { leaveFullScreen(w); AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
        // Some windows take a moment to report it; full-screen ones refuse.
        for n in 0..<50 {
            if targets.allSatisfy(minimised) { return "Minimised \(name)" }
            // Just out of full screen, the first request can be ignored.
            if n % 10 == 9 { for w in targets where !minimised(w) { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue) } }
            usleep(50_000)
        }
        return "That didn't work: \(name) wouldn't minimise."
    }

    static func resize(_ how: String) -> String {
        guard Keyboard.trusted(prompt: true) else { return "Allow Wingsuit in System Settings › Privacy & Security › Accessibility, then try again." }
        guard let app = Apps.shared.front(), let w = focused(app) ?? list(app).first else { return "I can't find a window to resize." }
        if how.hasPrefix("full") {
            return AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanTrue) == .success ? "Full screen" : "That didn't work: this window can't go full screen."
        }
        leaveFullScreen(w)
        var pv: CFTypeRef?, sv: CFTypeRef?
        var p = CGPoint.zero, s = CGSize.zero
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pv) == .success, AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sv) == .success else { return "I can't find a window to resize." }
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        // The screen the window is on, in the top-left coordinates Accessibility uses.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let mid = CGPoint(x: p.x + s.width / 2, y: top - (p.y + s.height / 2))
        let v = (NSScreen.screens.first { $0.frame.contains(mid) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let a = CGRect(x: v.minX, y: top - v.maxY, width: v.width, height: v.height)
        func scaled(_ k: CGFloat) -> CGRect {
            let n = CGSize(width: min(a.width, s.width * k), height: min(a.height, s.height * k))
            let c = CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
            return CGRect(x: max(a.minX, min(c.x - n.width / 2, a.maxX - n.width)), y: max(a.minY, min(c.y - n.height / 2, a.maxY - n.height)), width: n.width, height: n.height)
        }
        let r: CGRect = switch how {
        case "fill": a
        case "left": CGRect(x: a.minX, y: a.minY, width: a.width / 2, height: a.height)
        case "right": CGRect(x: a.midX, y: a.minY, width: a.width / 2, height: a.height)
        case "bigger", "larger": scaled(1.25)
        case "smaller": scaled(0.8)
        case "centre": CGRect(x: a.midX - s.width / 2, y: a.midY - s.height / 2, width: s.width, height: s.height)
        default: CGRect(x: a.midX - a.width / 4, y: a.minY, width: a.width / 2, height: a.height)
        }
        var o = r.origin, z = r.size
        // With this on (Wingsuit sets it to read some apps) moves are animated and cancel each other.
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        // Size, place, size: a window near an edge refuses to grow until it has moved.
        for (name, val) in [(kAXSizeAttribute, AXValueCreate(.cgSize, &z)), (kAXPositionAttribute, AXValueCreate(.cgPoint, &o)), (kAXSizeAttribute, AXValueCreate(.cgSize, &z))] {
            if let val { AXUIElementSetAttributeValue(w, name as CFString, val) }
        }
        AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pv)
        AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sv)
        var p2 = CGPoint.zero, s2 = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p2)
        AXValueGetValue(sv as! AXValue, .cgSize, &s2)
        // Some apps keep a minimum or fixed size, so the place must be right and the size at least have moved.
        let landed = abs(p2.x - r.minX) < 12 && abs(p2.y - r.minY) < 12
        let sized = abs(s2.width - r.width) < 12 || s2 != s
        return landed && (sized || how == "centre") ? "Resized" : "That didn't work: this window wouldn't go there."
    }

    static func closeFront() -> String {
        guard Keyboard.trusted(prompt: true) else { return "Allow Wingsuit in System Settings › Privacy & Security › Accessibility, then try again." }
        guard let app = Apps.shared.front(), let w = focused(app) ?? list(app).first else { return "I can't find a window to close." }
        var b: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXCloseButtonAttribute as CFString, &b) == .success, let b, CFGetTypeID(b) == AXUIElementGetTypeID(),
              AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) == .success else { return "That didn't work: this window can't be closed." }
        return "Closed the window"
    }

    static func scroll(_ way: String) -> String {
        guard Keyboard.trusted(prompt: true) else { return "Allow Wingsuit in System Settings › Privacy & Security › Accessibility, then try again." }
        switch way {
        case "top": return failedReply(Keyboard.shortcut("cmd+up")) ? "That didn't work." : "Top"
        case "bottom": return failedReply(Keyboard.shortcut("cmd+down")) ? "That didn't work." : "Bottom"
        default:
            for _ in 0..<8 {
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: way == "up" ? 60 : -60, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
                usleep(12_000)
            }
            return "Scrolled \(way)"
        }
    }
}

enum Media {
    static func run(_ action: String) -> String {
        for (id, name) in [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")] where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            let (_, err) = Chrome.run("tell application \"\(name)\" to \(action)")
            return err.map { "That didn't work: \($0)" } ?? (action == "play" ? "Playing" : "Paused")
        }
        guard Chrome.running else { return "I can't find anything to \(action)." }
        let code = action == "pause" ? "document.querySelectorAll('video,audio').forEach(m => m.pause())" : "(document.querySelector('video,audio') || {play(){}}).play()"
        let (_, err) = Chrome.js(code)
        return err.map { "That didn't work: \($0)" } ?? (action == "play" ? "Playing" : "Paused")
    }
}

// MARK: - Run

// Replies from execute() that mean it didn't happen, so they're said aloud even when quiet.
func failedReply(_ s: String) -> Bool {
    s.range(of: "^(That didn't|I can't|I heard|No Chrome tab|Chrome isn't|Chrome blocks|Nothing to|Allow |Type what|Unknown key|The application)", options: .regularExpression) != nil
}

func execute(_ command: Command, done: @escaping (String) -> Void) {
    switch command {
    case .open(let q), .switchTo(let q):
        if case .switchTo = command, q.contains("tab") { return done(Chrome.focus(q)) }
        guard let app = Apps.shared.find(q) else { return done("I can't find an app called “\(q)”.") }
        Apps.shared.bringForward(app.url) { err in done(err ?? (command == .open(q) ? "Opened \(app.name)" : app.name)) }
    case .switchBack:
        guard let prev = Apps.shared.previous(), let url = prev.bundleURL else { return done("Nothing to switch back to.") }
        Apps.shared.bringForward(url) { err in done(err ?? (prev.localizedName ?? "Back")) }
    case .tab(let q): done(Chrome.focus(q))
    case .nextTab: done(Chrome.step(1))
    case .previousTab: done(Chrome.step(-1))
    case .closeTab: done(Chrome.closeActive())
    case .newTab(let q): done(Chrome.newTab(q))
    case .type(let text, let enter):
        guard !text.isEmpty else { return done("Type what?") }
        done(Keyboard.type(text, enter: enter))
    case .moveOrb(let place):
        MainActor.assumeIsolated { done(moveCharacterHook(place)) }
    case .minimise(let q): done(Windows.minimise(q))
    case .closeWindow: done(Windows.closeFront())
    case .resize(let how): done(Windows.resize(how))
    case .keys(let spec, let said):
        let board = NSPasteboard.general, before = board.changeCount
        let out = Keyboard.shortcut(spec)
        guard out == "Pressed", spec == "cmd+c" else { return done(out == "Pressed" ? said : out) }
        // The clipboard says whether a copy really happened; web apps can take a moment.
        func check(_ tries: Int) {
            if board.changeCount != before { return done(said) }
            if tries == 0 { return done("That didn't work: nothing was copied. Is something selected?") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { check(tries - 1) }
        }
        check(40)
    case .quit(let q):
        guard let app = Apps.shared.running(q) else { return done("I can't find \u{201C}\(q)\u{201D} open.") }
        // Asks the app to quit, so it can still offer to save.
        done(app.terminate() ? "Closing \(app.localizedName ?? q)" : "That didn't work: \(app.localizedName ?? q) wouldn't close.")
    case .scroll(let way): done(Windows.scroll(way))
    case .media(let action): done(Media.run(action))
    case .sequence(let all):
        func next(_ i: Int, _ said: [String]) {
            guard i < all.count else { return done(said.joined(separator: ". ")) }
            execute(all[i]) { out in
                if failedReply(out) { return done(out) }
                next(i + 1, said + [out])
            }
        }
        next(0, [])
    case .unknown(let text):
        done("I heard “\(text)”. Try: open Spotify · switch to Slack · go to the Gmail tab · type hello")
    }
}
