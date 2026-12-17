import AppKit

// "Show me how": Wilco points at the next thing to press, says what it's for, and waits for the
// user to press it themselves. Nothing here clicks or types.
@MainActor
enum Guide {
    private static var panel: NSPanel?
    private static var monitors: [Any] = []
    private static var waiter: ((Bool?) -> Void)?

    enum Ended { case pressed, waited, stopped }

    // `r` is in top-left screen points.
    static func point(at r: CGRect, label: String, wait: TimeInterval) async -> Ended {
        stop()
        draw(r, label)
        AppControl.shared.onPress(r)
        let target = r.insetBy(dx: -14, dy: -14)
        let pressed: Bool? = await withCheckedContinuation { c in
            var done = false
            waiter = { v in guard !done else { return }; done = true; c.resume(returning: v) }
            let hit: (NSEvent) -> Void = { _ in
                guard let p = CGEvent(source: nil)?.location, target.contains(p) else { return }
                waiter?(true)
            }
            if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: hit) { monitors.append(m) }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [w = waiter] in w?(false) }
        }
        clear()
        return pressed == nil ? .stopped : pressed! ? .pressed : .waited
    }

    static func stop() { waiter?(nil); clear() }

    private static func clear() {
        waiter = nil
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        panel?.orderOut(nil)
    }

    private static func draw(_ r: CGRect, _ label: String) {
        guard let primary = NSScreen.screens.first else { return }
        let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let text = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.white])
        let size = text.boundingRect(with: NSSize(width: 260, height: 200), options: [.usesLineFragmentOrigin]).size
        let box = r.insetBy(dx: -7, dy: -7)
        let w = max(box.width, size.width + 28) + 12, h = box.height + size.height + 38
        // Under the thing when there's room, over it when there isn't.
        let below = primary.frame.maxY - box.maxY > size.height + 60
        let top = below ? box.minY - 6 : box.minY - size.height - 32
        let x = min(max(box.midX - w / 2, 4), (NSScreen.screens.map(\.frame.maxX).max() ?? primary.frame.maxX) - w - 4)
        if panel == nil {
            let n = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            n.level = .screenSaver; n.isOpaque = false; n.backgroundColor = .clear; n.hasShadow = false; n.ignoresMouseEvents = true
            n.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel = n
        }
        let v = Mark(frame: NSRect(x: 0, y: 0, width: w, height: h))
        v.box = CGRect(x: box.minX - x, y: box.minY - top, width: box.width, height: box.height)
        v.text = text
        v.words = CGRect(x: min(max(v.box.midX - size.width / 2, 14), w - size.width - 14), y: below ? v.box.maxY + 18 : 8, width: size.width + 1, height: size.height)
        panel?.contentView = v
        panel?.setFrame(NSRect(x: x, y: primary.frame.maxY - top - h, width: w, height: h), display: true)
        panel?.orderFrontRegardless()
    }

    final class Mark: NSView {
        var box = CGRect.zero, words = CGRect.zero
        var text = NSAttributedString()
        override var isFlipped: Bool { true }
        override func draw(_ rect: NSRect) {
            let amber = NSColor(calibratedRed: 1, green: 0.74, blue: 0.3, alpha: 1)
            let ring = NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9)
            NSColor.black.withAlphaComponent(0.35).setStroke(); ring.lineWidth = 6; ring.stroke()
            amber.setStroke(); ring.lineWidth = 3.5; ring.stroke()
            let pill = NSBezierPath(roundedRect: words.insetBy(dx: -12, dy: -7), xRadius: 12, yRadius: 12)
            NSColor(calibratedWhite: 0.1, alpha: 0.94).setFill(); pill.fill()
            text.draw(with: words, options: [.usesLineFragmentOrigin])
        }
    }

    // MARK: Finding it

    // Which of these names is the one meant: the same words, else one containing them, shortest first.
    nonisolated static func best(_ what: String, among names: [String]) -> Int? {
        func bare(_ s: String) -> String { s.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") }
        let w = bare(what).replacingOccurrences(of: " (button|link|tab|menu|field|icon|box)$", with: "", options: .regularExpression)
        guard !w.isEmpty else { return nil }
        let all = names.map(bare)
        if let i = all.firstIndex(of: w) { return i }
        let holds = all.indices.filter { " \(all[$0]) ".contains(" \(w) ") }
        return holds.min { all[$0].count < all[$1].count }
    }

    static func find(_ what: String, in app: NSRunningApplication) async -> CGRect? {
        if !AppTiers.browsers.contains(app.bundleIdentifier ?? "") {
            _ = await AppControl.shared.list(app, retry: false, budget: 1)
            let frames = AppControl.shared.frames().filter { $0.1.width > 1 && $0.1.height > 1 }
            if let i = best(what, among: frames.map { AppControl.shared.item($0.0)?.label ?? "" }) { return frames[i].1 }
        }
        guard let words = try? await Vision.shared.words(of: app), let i = best(what, among: words.map(\.text)) else { return nil }
        let origin = Vision.shared.global(.zero)
        return words[i].box.offsetBy(dx: origin.x, dy: origin.y)
    }
}
