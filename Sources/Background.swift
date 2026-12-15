import AppKit
import ApplicationServices
import Carbon.HIToolbox

// Moments when no input should be sent, whatever the model asked for: a password field has secure
// input, the user is typing, the screen is locked, a dialog is up, or something else covers the spot.
enum InputGuard {
    static var secureInput: Bool { IsSecureEventInputEnabled() }
    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
    // Wingsuit's own keystrokes count as recent key events too; they're ignored for a moment after.
    private static var ownUntil = Date.distantPast
    static func noteOwnInput(_ seconds: TimeInterval = 1.2) { ownUntil = Date().addingTimeInterval(seconds) }
    static var userTyping: Bool {
        guard Date() > ownUntil else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 1.0
    }
    // Gives the user up to three seconds to finish a burst of typing. False if they're still at it.
    static func waitForTypingPause() async -> Bool {
        for _ in 0..<6 {
            if !userTyping { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return !userTyping
    }
    // The pid that owns the top-most normal window under a point (top-left screen coordinates).
    static func owner(at p: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int ?? 1) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: Any], let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.contains(p),
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
            if pid == ProcessInfo.processInfo.processIdentifier { continue }
            return pid
        }
        return nil
    }
    // nil if the point belongs to the app, else who is in the way.
    static func covered(_ p: CGPoint, for pid: pid_t) -> String? {
        guard let top = owner(at: p), top != pid else { return nil }
        let name = NSRunningApplication(processIdentifier: top)?.localizedName ?? "another app"
        return "\(name)'s window covers that spot"
    }
    // Anything that stops keystrokes right now, in words for the model.
    static func keystrokesBlocked() -> String? {
        if screenLocked { return "the screen is locked" }
        if secureInput { return "a password field has secure input on, so nothing is typed until it's closed" }
        return nil
    }
}

// Working inside a Mac app without taking over the screen. The Accessibility tree of a named app
// (in front or not) is read and acted on directly: buttons pressed, fields filled, menu commands
// run, while the user keeps using the mouse and keyboard. What the tree can't drive is reported
// as needing the screen, and the caller asks the user before taking over.
@MainActor
final class AppControl {
    static let shared = AppControl()

    struct Item {
        let el: AXUIElement
        let role: String
        let label: String
    }

    enum Outcome {
        case done(String)
        case needsTakeover(String)
        case failed(String)
    }

    // The app the last listing came from, and its items by number.
    private(set) var app: NSRunningApplication?
    private var items: [Item] = []
    var onPress: (CGRect) -> Void = { _ in }

    private static let clickable: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
        "AXTab", "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXDisclosureTriangle", "AXCell", "AXRow",
    ]
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    private func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    private func label(_ el: AXUIElement) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] {
            if let s = attr(el, key) as? String {
                let t = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { return String(t.prefix(80)) }
            }
        }
        if let s = attr(el, kAXValueAttribute) as? String, !Self.textRoles.contains(attr(el, kAXRoleAttribute) as? String ?? "") {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return String(t.prefix(80)) }
        }
        // Electron buttons often carry their text in a child static text.
        for child in (attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(4) {
            if let s = attr(child, kAXValueAttribute) as? String ?? attr(child, kAXTitleAttribute) as? String, !s.isEmpty { return String(s.prefix(80)) }
        }
        return ""
    }

    private func value(_ el: AXUIElement) -> String {
        let v = attr(el, kAXValueAttribute)
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    // MARK: Which app

    // A spoken app name → the running app, launched in the background if needed; "" is the front app.
    func resolve(_ spoken: String) async -> Result<NSRunningApplication, AppError> {
        guard Keyboard.trusted(prompt: true) else { return .failure(.init("Accessibility permission is needed: System Settings › Privacy & Security › Accessibility › Wingsuit.")) }
        let name = spoken.trimmingCharacters(in: .whitespaces)
        if name.isEmpty {
            guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != Bundle.main.bundleIdentifier else { return .failure(.init("No app is in front; name the app.")) }
            return .success(front)
        }
        guard let found = Apps.shared.find(name) else { return .failure(.init("No app called \(name).")) }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL == found.url.standardizedFileURL }) {
            return .success(running)
        }
        // Launch without bringing it forward, then give it a moment to build its windows.
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let launched: NSRunningApplication? = await withCheckedContinuation { c in
            NSWorkspace.shared.openApplication(at: found.url, configuration: config) { app, _ in c.resume(returning: app) }
        }
        guard let launched else { return .failure(.init("Couldn't open \(found.name).")) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        return .success(launched)
    }

    struct AppError: Error { let message: String; init(_ m: String) { message = m } }

    private func root(_ app: NSRunningApplication) -> AXUIElement {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 1.0)
        // Electron (Slack, Teams, VS Code…) and Chromium only build their accessibility tree when asked.
        _ = AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        return ax
    }

    // MARK: Items

    // budget: stop reading the tree after this many seconds (marks on a screenshot must stay quick).
    func list(_ app: NSRunningApplication, retry: Bool = true, budget: TimeInterval? = nil) async -> String {
        let name = app.localizedName ?? "the app"
        let ax = root(app)
        var text = await walk(app, ax, until: budget.map { Date().addingTimeInterval($0) })
        // Electron builds its tree lazily: a first pass that finds only window controls gets one more look.
        if retry, items.count < 6 { try? await Task.sleep(nanoseconds: 900_000_000); text = await walk(app, ax) }
        if items.isEmpty {
            let windows = (attr(ax, kAXWindowsAttribute) as? [AXUIElement] ?? []).count
            return windows == 0
                ? "\(name) has no windows open (it may be minimised or showing nothing). Use app_menu for its menus (File > New…), or open_app to bring it up."
                : "No buttons or fields found in \(name)'s windows. Try app_menu for its menus, or a screenshot."
        }
        return text
    }

    private func walk(_ app: NSRunningApplication, _ ax: AXUIElement, until deadline: Date? = nil) async -> String {
        self.app = app
        items = []
        var lines: [String] = []
        var seen = Set<String>()
        var windows = attr(ax, kAXWindowsAttribute) as? [AXUIElement] ?? []
        if let focused = attr(ax, kAXFocusedWindowAttribute) {
            let f = focused as! AXUIElement
            windows.removeAll { CFEqual($0, f) }
            windows.insert(f, at: 0)
        }
        for win in windows.prefix(6) {
            let title = attr(win, kAXTitleAttribute) as? String ?? ""
            let start = items.count
            var queue: [(AXUIElement, Int)] = [(win, 0)]
            var visited = 0
            // Breadth-first so sheets, pop-ups and top-level controls come before deep list content.
            while !queue.isEmpty, visited < 4000, items.count < 120, deadline.map({ Date() < $0 }) ?? true {
                let (el, depth) = queue.removeFirst()
                visited += 1
                let role = attr(el, kAXRoleAttribute) as? String ?? ""
                if Self.clickable.contains(role) {
                    let text = label(el)
                    let sub = attr(el, kAXSubroleAttribute) as? String ?? ""
                    let isText = Self.textRoles.contains(role)
                    let key = "\(role)|\(text)|\(isText ? value(el).prefix(40) : "")"
                    if (!text.isEmpty || isText), !seen.contains(key) {
                        seen.insert(key)
                        let kind = sub == "AXCloseButton" ? "close button" : role.replacingOccurrences(of: "AX", with: "").lowercased()
                        var line = "[\(items.count)] \(kind) “\(text)”"
                        if isText {
                            let v = value(el).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\n", with: "⏎")
                            if !v.isEmpty { line += " = “\(redactSecrets(String(v.prefix(60))))\(v.count > 60 ? "…" : "")”" }
                        }
                        if attr(el, kAXEnabledAttribute) as? Bool == false { line += " (disabled)" }
                        items.append(Item(el: el, role: role, label: "\(kind) “\(text)”"))
                        lines.append(line)
                    }
                }
                if depth < 40, let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
                    queue += kids.map { ($0, depth + 1) }
                }
            }
            if items.count > start {
                lines.insert("— window “\(title.isEmpty ? "untitled" : title)” —", at: lines.count - (items.count - start))
            }
        }
        if items.isEmpty { return "" }
        let name = app.localizedName ?? "the app"
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        return "In \(name)\(front ? "" : " (not in front; these work without bringing it forward)"). Use the number with app_press or app_type:\n" + lines.joined(separator: "\n")
    }

    func indexes(named n: String) -> [Int] {
        let exact = items.indices.filter { items[$0].label.hasSuffix(" “\(n)”") }
        return exact.isEmpty ? items.indices.filter { items[$0].label.lowercased().hasSuffix(" “\(n.lowercased())”") } : exact
    }

    func labels() -> [String] { items.map(\.label) }

    // The plain words and figures in the app's front window (a display, a status line, a heading).
    func texts(_ app: NSRunningApplication) -> String {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        guard let win = attr(ax, kAXFocusedWindowAttribute) ?? (attr(ax, kAXWindowsAttribute) as? [AXUIElement])?.first else { return "" }
        let deadline = Date().addingTimeInterval(0.25)
        var queue = [win as! AXUIElement], out: [String] = [], seen = Set<String>()
        while !queue.isEmpty, out.count < 40, Date() < deadline {
            let el = queue.removeFirst()
            if attr(el, kAXRoleAttribute) as? String == kAXStaticTextRole {
                let v = (value(el).isEmpty ? attr(el, kAXDescriptionAttribute) as? String ?? "" : value(el))
                    .replacingOccurrences(of: "[\\u{200E}\\u{200F}\\u{202A}-\\u{202E}]", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !v.isEmpty, seen.insert(v).inserted { out.append("“\(redactSecrets(String(v.prefix(120))))”") }
            }
            queue += attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return out.joined(separator: " · ")
    }

    func item(_ index: Int) -> Item? { items.indices.contains(index) ? items[index] : nil }
    // Each listed item's frame in top-left screen coordinates, by number, for marking a screenshot.
    func frames() -> [(Int, CGRect)] { items.enumerated().compactMap { i, it in frame(of: it.el).map { (i, $0) } } }
    func index(label: String) -> Int? { items.firstIndex { $0.label.localizedCaseInsensitiveContains("“\(label)”") } ?? items.firstIndex { $0.label.localizedCaseInsensitiveContains(label) } }

    // MARK: Acting

    private func actions(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(el, &names) == .success ? (names as? [String] ?? []) : []
    }

    // A sheet or dialog open over the item's window takes every click and keystroke; the item
    // behind it can't be worked until it's dealt with.
    func sheetBlocking(_ it: Item) -> String? {
        var el: AXUIElement? = it.el
        var hops = 0
        while let e = el, hops < 40 {
            let role = attr(e, kAXRoleAttribute) as? String ?? ""
            if role == "AXSheet" || role == "AXApplication" { return nil }
            if role == "AXWindow" {
                let sheets = attr(e, "AXSheets") as? [AXUIElement] ?? []
                guard let sheet = sheets.first else { return nil }
                let title = attr(sheet, kAXTitleAttribute) as? String ?? attr(sheet, kAXDescriptionAttribute) as? String ?? "a dialog"
                return "A dialog (\(title)) is open over that window; handle it first (app_items lists it)."
            }
            guard let parent = attr(e, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            el = (parent as! AXUIElement)
            hops += 1
        }
        return nil
    }

    // Press a button, link, check box, row or menu item, or focus a field, without activating the app.
    func press(_ index: Int) -> Outcome {
        guard let it = item(index) else { return .failed("No item \(index); call app_items again.") }
        if InputGuard.screenLocked { return .failed("The screen is locked.") }
        if let why = sheetBlocking(it) { return .failed(why) }
        if attr(it.el, kAXEnabledAttribute) as? Bool == false { return .failed("\(it.label) is disabled right now.") }
        if Self.textRoles.contains(it.role) {
            if AXUIElementSetAttributeValue(it.el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success { return .done("Focused \(it.label).") }
            return .needsTakeover("\(it.label) can't be focused in the background")
        }
        let spot = spot(it)
        for action in [kAXPressAction, kAXConfirmAction, "AXOpen", "AXPick"] where actions(it.el).contains(action) {
            if AXUIElementPerformAction(it.el, action as CFString) == .success { if let spot { onPress(spot) }; return .done("Pressed \(it.label).") }
        }
        return .needsTakeover("\(it.label) isn't pressable in the background")
    }

    // Fill a field without activating the app: set its value through Accessibility, else send
    // keystrokes to the app's own process. Either way the result is read back and checked.
    func setText(_ index: Int, _ text: String, replace: Bool = false) async -> Outcome {
        guard let it = item(index) else { return .failed("No item \(index); call app_items again.") }
        // A document's body is someone's work, not a field to fill in.
        let there = value(it.el).trimmingCharacters(in: .whitespacesAndNewlines)
        if it.role == kAXTextAreaRole, !there.isEmpty, !replace, there != text {
            return .failed("Not typed: \(it.label) already holds text (“\(redactSecrets(String(there.prefix(60))))…”) and this would wipe it. For a new document use app_menu File > New first. Set replace: true only if the user asked for this text to be replaced.")
        }
        guard Self.textRoles.contains(it.role) else { return .failed("\(it.label) isn't a text field.") }
        if attr(it.el, kAXSubroleAttribute) as? String == "AXSecureTextField" { return .failed("Refused: \(it.label) is a password field. Wingsuit never types into those; ask the user to.") }
        if let why = InputGuard.keystrokesBlocked() { return .failed("Not typed: \(why).") }
        if let why = sheetBlocking(it) { return .failed(why) }
        func matches() -> Bool {
            let now = value(it.el).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? now.isEmpty : now.contains(text)
        }
        // Replacing the selection counts as typing. Setting the whole value doesn't: SwiftUI fields show
        // the new text while the app still holds the old, and web views (Slack, Teams) often refuse it.
        _ = AXUIElementSetAttributeValue(it.el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let length = value(it.el).utf16.count
        var whole = CFRange(location: 0, length: length)
        if let range = AXValueCreate(.cfRange, &whole),
           AXUIElementSetAttributeValue(it.el, kAXSelectedTextRangeAttribute as CFString, range) == .success,
           AXUIElementSetAttributeValue(it.el, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if matches() { return .done("Typed into \(it.label).") }
        }
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(it.el, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue,
           AXUIElementSetAttributeValue(it.el, kAXValueAttribute as CFString, text as CFString) == .success {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if matches() { return .done("Typed into \(it.label).") }
        }
        guard let app else { return .failed("No app.") }
        // Keystrokes, even to one process, must not interleave with the user's own typing.
        guard await InputGuard.waitForTypingPause() else { return .failed("Not typed: the user is typing right now. Try again in a moment.") }
        if AXUIElementSetAttributeValue(it.el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
            if length > 0 { Self.shortcut("cmd+a", to: app.processIdentifier); Self.shortcut("backspace", to: app.processIdentifier) }
            Self.type(text, to: app.processIdentifier)
            try? await Task.sleep(nanoseconds: 250_000_000)
            if matches() { return .done("Typed into \(it.label).") }
        }
        return .needsTakeover("\(it.label) can't be typed into in the background")
    }

    // Press a key in the background app's current field, e.g. Enter to submit what was just typed.
    func key(_ spec: String) -> Outcome {
        guard let app else { return .failed("No app.") }
        if let why = InputGuard.keystrokesBlocked() { return .failed("Not pressed: \(why).") }
        if InputGuard.userTyping { return .failed("Not pressed: the user is typing right now.") }
        return Self.shortcut(spec, to: app.processIdentifier) ? .done("Pressed \(spec).") : .failed("Unknown key \(spec).")
    }

    // With the app brought forward: a real click on the item's centre, for what Accessibility can't press.
    func clickCentre(_ index: Int) async -> String {
        guard let it = item(index), let app else { return "No item \(index)." }
        if InputGuard.screenLocked { return "The screen is locked." }
        // Wingsuit's own pointer first: a blink of a click once the user's hands pause, then their
        // cursor and front app are put back.
        if Hand.wanted(for: app), let p = centre(of: it.el) {
            if let why = await Hand.click(p, pid: app.processIdentifier) { return "Not clicked: \(why). Try again in a moment." }
            return "Clicked \(it.label) with Wingsuit's own pointer; the user's cursor and front app were put back."
        }
        await activate(app)
        if let win = attr(it.el, kAXWindowAttribute) { _ = AXUIElementPerformAction(win as! AXUIElement, kAXRaiseAction as CFString) }
        guard let p = centre(of: it.el) else { return "Couldn't find \(it.label) on screen." }
        try? await Task.sleep(nanoseconds: 150_000_000)
        if let why = InputGuard.covered(p, for: app.processIdentifier) { return "Not clicked: \(why)." }
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        return "Clicked \(it.label)."
    }

    // An element's centre in top-left screen coordinates.
    func frame(of el: AXUIElement) -> CGRect? {
        guard let posValue = attr(el, kAXPositionAttribute), let sizeValue = attr(el, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posValue as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return size.width > 0 && size.height > 0 ? CGRect(origin: pos, size: size) : nil
    }

    func centre(of el: AXUIElement) -> CGPoint? {
        guard let posValue = attr(el, kAXPositionAttribute), let sizeValue = attr(el, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posValue as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGPoint(x: pos.x + size.width / 2, y: pos.y + size.height / 2)
    }

    // With the app brought forward: focus the field and type with the real keyboard.
    func typeInFront(_ index: Int, _ text: String, enter: Bool) async -> String {
        guard let it = item(index), let app else { return "No item \(index)." }
        if let why = InputGuard.keystrokesBlocked() { return "Not typed: \(why)." }
        guard await InputGuard.waitForTypingPause() else { return "Not typed: the user is typing right now." }
        await activate(app)
        if let win = attr(it.el, kAXWindowAttribute) { _ = AXUIElementPerformAction(win as! AXUIElement, kAXRaiseAction as CFString) }
        _ = AXUIElementSetAttributeValue(it.el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        try? await Task.sleep(nanoseconds: 200_000_000)
        if !value(it.el).isEmpty { _ = Keyboard.shortcut("cmd+a") }
        let r = Keyboard.type(text, enter: enter)
        return r.hasPrefix("Typed") ? "\(r) into \(it.label)." : r
    }

    // The centre of the app's front window in screen coordinates (top-left origin), for the
    // character to look towards.
    func windowCentre(_ app: NSRunningApplication) -> CGPoint? {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard let win = attr(ax, kAXFocusedWindowAttribute) ?? (attr(ax, kAXWindowsAttribute) as? [AXUIElement])?.first,
              let posValue = attr(win as! AXUIElement, kAXPositionAttribute), let sizeValue = attr(win as! AXUIElement, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posValue as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGPoint(x: pos.x + size.width / 2, y: pos.y + size.height / 2)
    }

    func activate(_ app: NSRunningApplication) async {
        guard let url = app.bundleURL else { return }
        _ = await withCheckedContinuation { c in Apps.shared.bringForward(url) { c.resume(returning: $0) } }
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    // MARK: Menus

    private func menuTitle(_ el: AXUIElement) -> String {
        (attr(el, kAXTitleAttribute) as? String ?? "").replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces)
    }

    private func menuChildren(_ el: AXUIElement) -> [AXUIElement] {
        // A menu bar item or menu item holds one AXMenu whose children are the entries.
        var kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? []
        if kids.count == 1, attr(kids[0], kAXRoleAttribute) as? String == "AXMenu" { kids = attr(kids[0], kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        return kids
    }

    // "" lists the menus; "File > Export as PDF" runs that command, without activating the app.
    func menu(_ app: NSRunningApplication, _ path: String) -> Outcome {
        let name = app.localizedName ?? "the app"
        let ax = root(app)
        guard let bar = attr(ax, kAXMenuBarAttribute) else { return .failed("\(name) has no menu bar.") }
        let tops = menuChildren(bar as! AXUIElement)
        let parts = path.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.isEmpty {
            var lines: [String] = []
            for top in tops.dropFirst() {
                let t = menuTitle(top)
                guard !t.isEmpty else { continue }
                let entries = menuChildren(top).compactMap { el -> String? in
                    let s = menuTitle(el)
                    guard !s.isEmpty else { return nil }
                    return attr(el, kAXEnabledAttribute) as? Bool == false ? "\(s) (disabled)" : menuChildren(el).isEmpty ? s : "\(s) >"
                }
                lines.append("\(t): " + entries.joined(separator: " · "))
                if lines.joined().count > 6000 { break }
            }
            return .done("Menus of \(name) (use app_menu with 'Menu > Item'):\n" + lines.joined(separator: "\n"))
        }
        var level = tops
        var current: AXUIElement?
        for part in parts {
            let want = part.lowercased()
            guard let hit = level.first(where: { menuTitle($0).lowercased() == want })
                    ?? level.first(where: { menuTitle($0).lowercased().hasPrefix(want) })
                    ?? level.first(where: { menuTitle($0).lowercased().contains(want) }) else {
                let have = level.map { menuTitle($0) }.filter { !$0.isEmpty }.prefix(40).joined(separator: ", ")
                return .failed("No menu item “\(part)” in \(name). There is: \(have)")
            }
            current = hit
            level = menuChildren(hit)
        }
        guard let current else { return .failed("Say which menu item.") }
        if !level.isEmpty { return .failed("“\(parts.last!)” is a submenu: " + level.map { menuTitle($0) }.filter { !$0.isEmpty }.joined(separator: ", ")) }
        // App-level commands (New, Settings) run fine in the background. Document commands (Close,
        // Save, Select All) need a key window, which an app that isn't in front may not have: the
        // press then "succeeds" and nothing happens. So the app's state is compared before and after,
        // and no change means the command needs the app in front.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        let before = front ? "" : fingerprint(ax)
        // An app that isn't in front hasn't re-validated its menus, so "disabled" may be stale: press anyway.
        if AXUIElementPerformAction(current, kAXPressAction as CFString) == .success {
            if front { return .done("Ran \(parts.joined(separator: " > ")) in \(name).") }
            usleep(400_000)
            if fingerprint(ax) != before { return .done("Ran \(parts.joined(separator: " > ")) in \(name), in the background.") }
            return .needsTakeover("\(parts.joined(separator: " > ")) only works with \(name) in front")
        }
        if attr(current, kAXEnabledAttribute) as? Bool == false { return .failed("“\(parts.last!)” is greyed out right now.") }
        return .needsTakeover("\(parts.joined(separator: " > ")) didn't respond in the background")
    }

    // What a menu command might visibly change: windows and sheets, the focused element, its
    // text and selection.
    private func fingerprint(_ ax: AXUIElement) -> String {
        var parts: [String] = []
        for win in (attr(ax, kAXWindowsAttribute) as? [AXUIElement] ?? []).prefix(8) {
            parts.append(attr(win, kAXTitleAttribute) as? String ?? "")
            parts.append(String((attr(win, kAXChildrenAttribute) as? [AXUIElement] ?? []).count))
            parts.append(attr(win, "AXSheets") != nil ? "sheet" : "")
        }
        if let el = attr(ax, kAXFocusedUIElementAttribute) {
            let e = el as! AXUIElement
            parts.append(attr(e, kAXRoleAttribute) as? String ?? "")
            parts.append(String(value(e).hashValue))
            if let r = attr(e, kAXSelectedTextRangeAttribute) {
                var range = CFRange()
                AXValueGetValue(r as! AXValue, .cfRange, &range)
                parts.append("\(range.location),\(range.length)")
            }
        }
        return parts.joined(separator: "|")
    }

    // MARK: Keystrokes to one process

    // Events posted to a process reach it whether or not it's in front; the user's own typing
    // elsewhere is untouched.
    static func type(_ text: String, to pid: pid_t) {
        InputGuard.noteOwnInput(Double(text.count) * 0.01 + 1.2)
        let src = CGEventSource(stateID: .hidSystemState)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                ev.flags = []
                ev.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                ev.postToPid(pid)
            }
            usleep(6000)
            i += 16
        }
    }

    @discardableResult
    static func shortcut(_ spec: String, to pid: pid_t) -> Bool {
        guard let (key, flags) = Keyboard.parse(spec) else { return false }
        InputGuard.noteOwnInput()
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
            ev?.flags = flags
            ev?.postToPid(pid)
        }
        usleep(30000)
        return true
    }

    // Would Enter in this field send a message? In a chat or mail app, or any message composer.
    static func sendsOnEnter(label: String, app: NSRunningApplication?) -> Bool {
        if label.range(of: "search|find|jump to", options: [.regularExpression, .caseInsensitive]) != nil { return false }
        if let id = app?.bundleIdentifier, Screen.chatApps.contains(id) { return true }
        return label.range(of: "\\b(message|reply|chat|compose|write)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
}
