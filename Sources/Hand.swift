import AppKit

// Wingsuit's own pointer: the least disruptive click macOS allows without private APIs. Mouse events
// posted to a process alone never land (AppKit and SwiftUI both drop them; Calculator, Finder and
// TextEdit were tried), so a click borrows the real mouse for a fraction of a second: it waits for
// the user's hands to pause, warps the cursor to the spot, clicks, puts the cursor back where it
// was and hands the front app back. A ghost pointer in Wingsuit's colour marks the spot so the user
// sees what happened. Keystrokes do go straight to a process (Keyboard.type(to:)).
@MainActor
enum Hand {
    static var preferred: Bool {
        get { UserDefaults.standard.object(forKey: "ownPointer") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "ownPointer") }
    }

    // While the user has let Wingsuit take over the screen, clicks go straight to the spot.
    static var takeoverUntil = Date.distantPast
    // When Wingsuit last moved or clicked the mouse itself, so its own events don't count as the user's.
    static var lastOwnMouse = Date.distantPast
    static func noteOwnMouse() { lastOwnMouse = Date() }

    // Was the user using the mouse or keyboard in the last couple of seconds?
    static var userActive: Bool {
        if InputGuard.userTyping { return true }
        let sinceOwn = Date().timeIntervalSince(lastOwnMouse)
        return [CGEventType.mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel].contains {
            let s = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
            return s < 1.5 && s < sinceOwn - 0.1
        }
    }

    // Gives the user a few seconds to finish what their hands are doing. False if they're still at it.
    static func waitForPause() async -> Bool {
        for _ in 0..<8 {
            if !userActive { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return !userActive
    }

    // Should this click go through Wingsuit's own pointer rather than a plain click on the screen?
    static func wanted(for app: NSRunningApplication?) -> Bool {
        guard preferred, let app else { return false }
        if Date() < takeoverUntil, !userActive { return false }
        return !app.isActive || userActive
    }

    // The app's own window under a point, front-most first.
    static func window(at p: CGPoint, pid: pid_t) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int ?? 1) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: Any], let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.contains(p),
                  let n = w[kCGWindowNumber as String] as? Int else { continue }
            return CGWindowID(n)
        }
        return nil
    }

    // p in top-left screen coordinates, as Accessibility and screenshots use. nil when it went
    // through; otherwise why not.
    @discardableResult
    static func click(_ p: CGPoint, pid: pid_t, count: Int = 1, right: Bool = false) async -> String? {
        guard await waitForPause() else { return "the user is using the mouse or keyboard right now" }
        let before = NSRunningApplication.current.isActive ? nil : NSWorkspace.shared.frontmostApplication
        let home = CGEvent(source: nil)?.location ?? p
        // Another window over the spot: the app comes forward for the blink, and goes back after.
        if InputGuard.covered(p, for: pid) != nil {
            guard let app = NSRunningApplication(processIdentifier: pid) else { return "that app has gone" }
            await AppControl.shared.activate(app)
            if let why = InputGuard.covered(p, for: pid) { return why }
        }
        show(at: p)
        InputGuard.noteOwnInput(1.0)
        let src = CGEventSource(stateID: .hidSystemState)
        let button: CGMouseButton = right ? .right : .left
        let (down, up): (CGEventType, CGEventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        func post(_ type: CGEventType, _ at: CGPoint, clicks: Int = 1) {
            guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: at, mouseButton: button) else { return }
            e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
            e.post(tap: .cghidEventTap)
        }
        post(.mouseMoved, p)
        usleep(25_000)
        for n in 1...max(1, count) {
            post(down, p, clicks: n)
            usleep(30_000)
            post(up, p, clicks: n)
            usleep(30_000)
            if count > 1 { usleep(60_000) }
        }
        usleep(60_000)
        // The user's cursor and front app, as they were.
        post(.mouseMoved, home)
        CGWarpMouseCursorPosition(home)
        noteOwnMouse()
        if let before, before.processIdentifier != pid, before.bundleIdentifier != Bundle.main.bundleIdentifier, !before.isActive {
            try? await Task.sleep(nanoseconds: 150_000_000)
            await AppControl.shared.activate(before)
        }
        try? await Task.sleep(nanoseconds: 120_000_000)
        return nil
    }

    // MARK: The ghost pointer

    private static var panel: NSPanel?
    private static var hide: DispatchWorkItem?

    static func show(at p: CGPoint) {
        if WingCursor.on { return WingCursor.own.land(at: p) }
        guard let primary = NSScreen.screens.first else { return }
        let size = NSSize(width: 72, height: 48)
        if panel == nil {
            let w = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            w.contentView = GhostView(frame: NSRect(origin: .zero, size: size))
            panel = w
        }
        // Top-left global coordinates to AppKit's bottom-left; the arrow's tip sits on the point.
        let y = primary.frame.maxY - p.y
        panel?.setFrameOrigin(NSPoint(x: p.x - 2, y: y - size.height + 2))
        panel?.alphaValue = 1
        panel?.orderFrontRegardless()
        hide?.cancel()
        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.35; panel?.animator().alphaValue = 0 }) { panel?.orderOut(nil) }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    final class GhostView: NSView {
        override func draw(_ rect: NSRect) {
            let h = bounds.height
            // A pointer arrow with its tip at the top-left corner.
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 2, y: h - 2))
            arrow.line(to: NSPoint(x: 2, y: h - 24))
            arrow.line(to: NSPoint(x: 8, y: h - 18))
            arrow.line(to: NSPoint(x: 12, y: h - 27))
            arrow.line(to: NSPoint(x: 16, y: h - 25))
            arrow.line(to: NSPoint(x: 12, y: h - 16))
            arrow.line(to: NSPoint(x: 20, y: h - 16))
            arrow.close()
            NSColor.black.withAlphaComponent(0.35).setFill()
            let shadow = arrow.copy() as! NSBezierPath
            shadow.transform(using: AffineTransform(translationByX: 1, byY: -1))
            shadow.fill()
            NSColor(calibratedRed: 0.0, green: 0.78, blue: 0.95, alpha: 1).setFill()
            arrow.fill()
            NSColor.white.setStroke()
            arrow.lineWidth = 1.2
            arrow.stroke()
            // A small tag so the user knows whose pointer this is.
            let tag = NSRect(x: 18, y: h - 44, width: 44, height: 16)
            let pill = NSBezierPath(roundedRect: tag, xRadius: 8, yRadius: 8)
            NSColor(calibratedRed: 0.0, green: 0.78, blue: 0.95, alpha: 0.95).setFill()
            pill.fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white]
            let s = NSAttributedString(string: "Wingsuit", attributes: attrs)
            s.draw(at: NSPoint(x: tag.midX - s.size().width / 2, y: tag.minY + 2))
        }
    }
}
