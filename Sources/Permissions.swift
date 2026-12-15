import AppKit
import AVFoundation
import ApplicationServices
import Speech

// A small window listing the permissions Wingsuit needs, with a button for each. It re-checks every
// second; when something newly granted turns on, Wingsuit relaunches so it takes effect.
@MainActor
final class Permissions: NSObject, NSWindowDelegate {
    static let shared = Permissions()

    private struct Item {
        let name: String
        let why: String
        let check: () -> Bool
        let grant: () -> Void
        let pane: String
    }

    private var window: NSWindow?
    private var rows: [(item: Item, status: NSTextField)] = []
    private var timer: Timer?
    private var grantedAtOpen: [String: Bool] = [:]
    // Only permissions the user asked for here trigger a relaunch (startup grants itself the
    // microphone moments after launch, which must not restart Wingsuit).
    private var requested = Set<String>()

    private static func openPane(_ anchor: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }

    private static func chromeAllowed() -> Bool {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty else { return true }
        var target = AEAddressDesc()
        let id = "com.google.Chrome"
        let status: OSStatus = id.withCString { ptr in
            AECreateDesc(typeApplicationBundleID, ptr, strlen(ptr), &target) == noErr
                ? AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false) : OSStatus(procNotFound)
        }
        AEDisposeDesc(&target)
        return status == noErr
    }

    private lazy var items: [Item] = [
        Item(name: "Microphone", why: "to hear you when you hold ⌃⌥Space",
             check: { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized },
             grant: {
                 if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
                 else { Permissions.openPane("Privacy_Microphone") }
             }, pane: "Privacy_Microphone"),
        Item(name: "Speech Recognition", why: "to understand what you say",
             check: { SFSpeechRecognizer.authorizationStatus() == .authorized },
             grant: {
                 if SFSpeechRecognizer.authorizationStatus() == .notDetermined { SFSpeechRecognizer.requestAuthorization { _ in } }
                 else { Permissions.openPane("Privacy_SpeechRecognition") }
             }, pane: "Privacy_SpeechRecognition"),
        Item(name: "Accessibility", why: "to type, press buttons and read selected text in other apps",
             check: { AXIsProcessTrusted() },
             grant: {
                 _ = Keyboard.trusted(prompt: true)
                 Permissions.openPane("Privacy_Accessibility")
             }, pane: "Privacy_Accessibility"),
        Item(name: "Screen Recording", why: "to see the screen when asked to read or click something",
             check: { CGPreflightScreenCaptureAccess() },
             grant: {
                 _ = CGRequestScreenCaptureAccess()
                 Permissions.openPane("Privacy_ScreenCapture")
             }, pane: "Privacy_ScreenCapture"),
        Item(name: "Control Chrome", why: "to switch tabs and read pages",
             check: { Permissions.chromeAllowed() },
             grant: {
                 _ = Chrome.run("tell application \"Google Chrome\" to return name")
                 Permissions.openPane("Privacy_Automation")
             }, pane: "Privacy_Automation"),
        Item(name: "Chrome helper", why: "an extension so Wingsuit can read and fill web pages, search and book for you",
             check: { Browser.shared.connected },
             grant: { Permissions.installChromeHelper() }, pane: ""),
        Item(name: "Chrome JavaScript", why: "fallback for reading pages when the helper is off (View › Developer › Allow JavaScript from Apple Events)",
             check: { Permissions.chromeJavaScriptAllowed() },
             grant: { Permissions.enableChromeJavaScript() }, pane: ""),
    ]

    // These two don't need Wingsuit to relaunch when they turn on.
    private static let noRelaunch: Set<String> = ["Chrome helper", "Chrome JavaScript"]

    private static var jsChecked = Date.distantPast
    private static var jsAllowed = false
    private static func chromeJavaScriptAllowed() -> Bool {
        guard Chrome.running else { return false }
        // Asking Chrome runs a script in the front tab: once in a while is plenty.
        if Date().timeIntervalSince(jsChecked) > 5 {
            jsChecked = Date()
            let (out, _) = Chrome.js("1+1")
            jsAllowed = out == "2"
        }
        return jsAllowed
    }

    private static func enableChromeJavaScript() {
        guard Chrome.running else {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Google Chrome.app"), configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            return
        }
        // Chrome keeps this in its menu only; with Accessibility granted we can tick it ourselves.
        let (_, err) = Chrome.run("""
        tell application "Google Chrome" to activate
        delay 0.4
        tell application "System Events" to tell process "Google Chrome"
          set m to menu item "Allow JavaScript from Apple Events" of menu 1 of menu item "Developer" of menu 1 of menu bar item "View" of menu bar 1
          if (value of attribute "AXMenuItemMarkChar" of m) is "" then click m
        end tell
        """)
        jsChecked = .distantPast
        if let err {
            log("chrome js toggle: \(err)")
            let a = NSAlert()
            a.messageText = "Turn it on in Chrome"
            a.informativeText = "In Chrome's menu bar choose View › Developer › Allow JavaScript from Apple Events. It stays on for this Chrome profile."
            a.runModal()
        }
    }

    private static func installChromeHelper() {
        guard Browser.installExtensionFiles() else {
            let a = NSAlert()
            a.messageText = "The helper files are missing from this build of Wingsuit."
            a.runModal()
            return
        }
        let dir = Browser.installDir
        let a = NSAlert()
        a.messageText = "Add the Wingsuit helper to Chrome"
        a.informativeText = """
        Chrome will open its Extensions page and Finder will show the helper's folder.

        1. Turn on “Developer mode” (top right of the Extensions page).
        2. Click “Load unpacked”.
        3. Choose the folder “Wingsuit for Chrome” that Finder is showing (Documents › Wingsuit › Wingsuit for Chrome).

        This row turns green by itself once it's connected.
        """
        a.addButton(withTitle: "Open Chrome and Finder")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", "Google Chrome", "chrome://extensions/"]
        try? p.run()
    }

    // For Wingsuit's window: each permission, its state, and how to ask for it.
    struct RowInfo {
        let name: String
        let why: String
        let granted: Bool
        let grant: () -> Void
    }

    func status() -> [RowInfo] {
        items.map { item in
            RowInfo(name: item.name, why: item.why, granted: item.check(), grant: { [weak self] in
                self?.requested.insert(item.name)
                self?.grantedAtOpen[item.name] = false
                item.grant()
                self?.watchForGrant()
            })
        }
    }

    // Granted from the window rather than this panel: still relaunch once it turns on.
    private func watchForGrant() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func resetAccessibilityGrant() { resetAccessibility() }

    // The Chrome rows are conveniences, not permissions: they don't gate the first-launch window.
    var allGranted: Bool { items.allSatisfy { Permissions.noRelaunch.contains($0.name) || $0.check() } }

    var summary: String { items.map { "\($0.name): \($0.check() ? "yes" : "NO")" }.joined(separator: " · ") }

    func show() {
        if window == nil { build() }
        grantedAtOpen = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.check()) })
        refresh()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 480), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Wingsuit needs a few permissions"
        w.isReleasedWhenClosed = false
        w.delegate = self
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        let intro = NSTextField(wrappingLabelWithString: "Turn each one on. When a toggle in System Settings is already on but still shows ❌ here, it belongs to an older build of Wingsuit: use “Reset & grant again”.")
        intro.preferredMaxLayoutWidth = 470
        stack.addArrangedSubview(intro)
        rows = []
        for (i, item) in items.enumerated() {
            let status = NSTextField(labelWithString: "")
            status.font = .systemFont(ofSize: 16)
            let title = NSTextField(labelWithString: item.name)
            title.font = .boldSystemFont(ofSize: 13)
            let why = NSTextField(labelWithString: item.why)
            why.textColor = .secondaryLabelColor
            why.font = .systemFont(ofSize: 11.5)
            let text = NSStackView(views: [title, why])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 1
            let grant = NSButton(title: "Grant", target: self, action: #selector(grant(_:)))
            grant.tag = i
            var views: [NSView] = [status, text, NSView(), grant]
            if item.name == "Accessibility" {
                let reset = NSButton(title: "Reset & grant again", target: self, action: #selector(resetAccessibility))
                views.append(reset)
            }
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.spacing = 10
            row.widthAnchor.constraint(equalToConstant: 476).isActive = true
            stack.addArrangedSubview(row)
            rows.append((item, status))
        }
        let restart = NSButton(title: "Restart Wingsuit", target: self, action: #selector(restart))
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.keyEquivalent = "\r"
        let buttons = NSStackView(views: [restart, NSView(), done])
        buttons.widthAnchor.constraint(equalToConstant: 476).isActive = true
        stack.addArrangedSubview(buttons)
        w.contentView = stack
        window = w
    }

    private func refresh() {
        for row in rows { row.status.stringValue = row.item.check() ? "✅" : "❌" }
    }

    private func tick() {
        refresh()
        // Something that was off when the window opened is now on: relaunch so it takes effect.
        let newlyGranted = items.contains { requested.contains($0.name) && !Permissions.noRelaunch.contains($0.name) && grantedAtOpen[$0.name] == false && $0.check() }
        if newlyGranted {
            log("permission granted; relaunching")
            restart()
        }
    }

    @objc private func grant(_ sender: NSButton) {
        requested.insert(items[sender.tag].name)
        items[sender.tag].grant()
    }

    // A toggle left over from an older build blocks the new one; clearing it brings the prompt back.
    @objc private func resetAccessibility() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "ai.fyltre.wingsuit"]
        try? p.run()
        p.waitUntilExit()
        log("tccutil reset Accessibility → \(p.terminationStatus)")
        grantedAtOpen["Accessibility"] = false
        requested.insert("Accessibility")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            _ = Keyboard.trusted(prompt: true)
            Permissions.openPane("Privacy_Accessibility")
        }
    }

    @objc func restart() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Relaunch after this process has exited, keeping the environment (e.g. WINGSUIT_DEBUG).
        let env = DEBUG ? "--env WINGSUIT_DEBUG=1 " : ""
        p.arguments = ["-c", "sleep 0.8; open -n \(env)\"\(path)\""]
        try? p.run()
        NSApp.terminate(nil)
    }

    @objc private func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        NSApp.setActivationPolicy(.accessory)
    }
}
