import AppKit
import ApplicationServices

// "Let me show you how to…": Wingsuit watches the user do a task once (which app, which buttons,
// what was typed where) and writes it up as a skill it can follow later. Passwords are never
// recorded: a secure field or secure input is noted as "typed a password".
@MainActor
final class Teach {
    static let shared = Teach()
    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/skills")

    private(set) var name: String?
    private var steps: [String] = []
    private var typed = ""
    private var typedInto = ""
    private var lastApp = ""
    private var monitors: [Any] = []
    private var startedAt = Date()
    var onStatus: (String) -> Void = { _ in }
    var isWatching: Bool { name != nil }

    private func attr(_ el: AXUIElement, _ key: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, key as CFString, &v) == .success ? v : nil
    }
    private func describe(_ el: AXUIElement) -> (role: String, label: String, secure: Bool) {
        let role = attr(el, kAXRoleAttribute) as? String ?? "element"
        let sub = attr(el, kAXSubroleAttribute) as? String ?? ""
        var label = ""
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] {
            if let s = attr(el, key) as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { label = s; break }
        }
        if label.isEmpty, role != "AXTextField", role != "AXTextArea", let v = attr(el, kAXValueAttribute) as? String { label = v }
        if label.isEmpty, let parent = attr(el, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() {
            let p = parent as! AXUIElement
            if let s = attr(p, kAXTitleAttribute) as? String ?? attr(p, kAXDescriptionAttribute) as? String { label = s }
        }
        let pretty = role.replacingOccurrences(of: "AX", with: "").lowercased()
        return (pretty, String(label.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces).prefix(60)), sub == "AXSecureTextField")
    }
    private func frontContext() -> String {
        let app = NSWorkspace.shared.frontmostApplication
        let appName = app?.localizedName ?? "?"
        var title = ""
        if let pid = app?.processIdentifier, let win = attr(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute), CFGetTypeID(win) == AXUIElementGetTypeID() {
            title = attr(win as! AXUIElement, kAXTitleAttribute) as? String ?? ""
        }
        if appName != lastApp {
            lastApp = appName
            steps.append("Switched to \(appName)\(title.isEmpty ? "" : " (window “\(title.prefix(60))”)").")
        }
        return appName
    }

    func start(_ skill: String) -> String {
        guard AXIsProcessTrusted() else { return "Accessibility permission is needed to watch: System Settings › Privacy & Security › Accessibility › Wingsuit." }
        if name != nil { cancel() }
        name = skill
        steps = []
        typed = ""
        typedInto = ""
        lastApp = ""
        startedAt = Date()
        let down = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in MainActor.assumeIsolated { self?.clicked(e) } }
        let keys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in MainActor.assumeIsolated { self?.key(e) } }
        monitors = [down, keys].compactMap { $0 }
        commandLog("teach start: \(skill)")
        onStatus("Watching: \(skill)")
        return "Watching. Tell the user to go ahead and do it themselves, and to say “done” when finished; end your turn now and don't do the task for them."
    }

    private func flushTyped() {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        typed = ""
        guard !t.isEmpty else { return }
        steps.append("Typed “\(redactSecrets(String(t.prefix(120))))”\(typedInto.isEmpty ? "" : " into \(typedInto)").")
        typedInto = ""
    }

    private func clicked(_ e: NSEvent) {
        flushTyped()
        let app = frontContext()
        let p = NSEvent.mouseLocation
        let total = NSScreen.screens.map { $0.frame.maxY }.max() ?? 0
        var el: AXUIElement?
        let point = CGPoint(x: p.x, y: total - p.y)
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &el) == .success, let el else {
            steps.append("\(e.type == .rightMouseDown ? "Right-clicked" : "Clicked") in \(app).")
            return
        }
        let d = describe(el)
        let verb = e.type == .rightMouseDown ? "Right-clicked" : e.clickCount == 2 ? "Double-clicked" : "Clicked"
        steps.append("\(verb) \(d.label.isEmpty ? "a \(d.role)" : "“\(d.label)” (\(d.role))") in \(app).")
        if ["text field", "text area", "combo box", "search field"].contains(d.role) { typedInto = d.label.isEmpty ? "the \(d.role)" : "“\(d.label)”" }
        if steps.count % 5 == 0 { onStatus("Watching… \(steps.count) steps") }
    }

    private func key(_ e: NSEvent) {
        let app = frontContext()
        let flags = e.modifierFlags.intersection([.command, .control, .option])
        if flags.contains(.command) || flags.contains(.control) {
            flushTyped()
            var combo = ""
            if flags.contains(.control) { combo += "⌃" }
            if flags.contains(.option) { combo += "⌥" }
            if e.modifierFlags.contains(.shift) { combo += "⇧" }
            if flags.contains(.command) { combo += "⌘" }
            combo += (e.charactersIgnoringModifiers ?? "").uppercased()
            steps.append("Pressed \(combo) in \(app).")
            return
        }
        if InputGuard.secureInput {
            if typedInto != "a password field" { flushTyped(); typedInto = "a password field"; steps.append("Typed a password (not recorded).") }
            return
        }
        switch e.keyCode {
        case 36, 76: // return
            flushTyped()
            steps.append("Pressed Return in \(app).")
        case 48: // tab
            flushTyped()
            steps.append("Pressed Tab.")
        case 53: // escape
            flushTyped()
            steps.append("Pressed Escape.")
        case 51: // delete
            if !typed.isEmpty { typed.removeLast() }
        default:
            if let c = e.characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                if typedInto.isEmpty, let el = attr(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute), CFGetTypeID(el) == AXUIElementGetTypeID() {
                    let d = describe(el as! AXUIElement)
                    if d.secure { typedInto = "a password field"; steps.append("Typed a password (not recorded)."); return }
                    typedInto = d.label.isEmpty ? "the \(d.role)" : "“\(d.label)”"
                }
                if typedInto == "a password field" { return }
                typed += c
            }
        }
    }

    func cancel() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        name = nil
        steps = []
        typed = ""
        onStatus("")
    }

    // Stop watching and write the skill up: what it's for, and the steps in terms of apps,
    // buttons and fields, so Wingsuit can follow them with its own tools.
    func stop() async -> String {
        guard let skill = name else { return "Wingsuit wasn't watching anything." }
        flushTyped()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        name = nil
        onStatus("Writing up “\(skill)”…")
        let recorded = steps
        steps = []
        guard !recorded.isEmpty else { onStatus(""); return "Nothing happened while watching, so there's nothing to learn. Try again." }
        let minutes = max(1, Int(Date().timeIntervalSince(startedAt) / 60))
        let transcript = recorded.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let written = await askClaude(system: """
        You turn a recorded demonstration on a Mac into a skill an assistant can repeat later with its own tools (reading an app's buttons and fields, pressing, typing, menu commands, reading web pages). Write markdown: a one-line "When to use:" then "Steps:" as a numbered list. Each step names the app, the control (button, field, menu item) and what to type or choose; generalise one-off values ("the client's name") and keep fixed ones (a specific site, menu path, checkbox). Merge the small motions of one action into one step; drop stray clicks and typos. Never include passwords. Under 220 words.
        """, user: "Skill name: \(skill)\nRecorded over \(minutes) min:\n\(transcript)", maxTokens: 700) ?? "When to use: \(skill).\nSteps:\n\(transcript)"
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        let slug = Self.slug(skill)
        let text = "---\nname: \(skill)\ntaught: \(ISO8601DateFormatter().string(from: Date()))\nsteps_recorded: \(recorded.count)\n---\n\n# \(skill)\n\n\(written.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        try? text.write(to: Self.dir.appendingPathComponent("\(slug).md"), atomically: true, encoding: .utf8)
        Memory.shared.record("taught", "\(skill) (\(recorded.count) steps)")
        commandLog("teach saved: \(skill) (\(recorded.count) steps)")
        onStatus("")
        return "Learnt “\(skill)” from \(recorded.count) recorded steps. Summary:\n\(written.prefix(600))"
    }

    static func slug(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
    }
    static func list() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }
            .compactMap { url in (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n").first { $0.hasPrefix("name: ") }?.dropFirst(6).trimmingCharacters(in: .whitespaces) }
            .sorted()
    }
    static func read(_ name: String) -> String? {
        let want = slug(name)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let hit = urls.first { $0.deletingPathExtension().lastPathComponent == want }
            ?? urls.first { $0.deletingPathExtension().lastPathComponent.contains(want) || want.contains($0.deletingPathExtension().lastPathComponent) }
        return hit.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
    static func forget(_ name: String) -> Bool {
        let want = slug(name)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        guard let hit = urls.first(where: { $0.deletingPathExtension().lastPathComponent == want }) else { return false }
        return (try? FileManager.default.removeItem(at: hit)) != nil
    }
    static func summaryLine() -> String {
        let names = list()
        return names.isEmpty ? "" : "Taught skills (read one with teach read before doing it): \(names.joined(separator: "; "))"
    }
}
