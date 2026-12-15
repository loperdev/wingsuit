import AppKit

// Wilco goes to what he's pressing: he hops over, a ring spreads from the spot, and he flies home
// when the job's done. Only when the app is in front and there's a character to see.
extension AppControl {
    // Where a press landed, in top-left screen points, if the user can see it.
    func spot(_ item: Item) -> CGRect? {
        guard let app, app.isActive else { return nil }
        guard var f = box(item.el), f.width > 1, f.height > 1 else { return nil }
        // Apple's Chess describes its board upside down; turn it the right way up.
        if app.bundleIdentifier == "com.apple.Chess", item.label.range(of: "[a-h][1-8]”?$", options: .regularExpression) != nil {
            var w: AnyObject?
            if AXUIElementCopyAttributeValue(item.el, kAXWindowAttribute as CFString, &w) == .success, let w, let win = box(w as! AXUIElement) { f.origin.y = win.minY + 32 + win.maxY - f.maxY }
        }
        return f
    }
    private func box(_ el: AXUIElement) -> CGRect? {
        var p: AnyObject?, s: AnyObject?
        var at = CGPoint.zero, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success, AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success else { return nil }
        AXValueGetValue(p as! AXValue, .cgPoint, &at); AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: at, size: size)
    }
}

@MainActor
enum Flight {
    static var on: Bool { UserDefaults.standard.object(forKey: "flies") as? Bool ?? true }
    static var home: NSPoint?
    static var back: DispatchWorkItem?
    private static var rings: [NSPanel] = []

    static func ring(at p: NSPoint) {
        let side: CGFloat = 130
        let w = rings.first { !$0.isVisible } ?? {
            let n = NSPanel(contentRect: NSRect(x: 0, y: 0, width: side, height: side), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            n.level = .screenSaver; n.isOpaque = false; n.backgroundColor = .clear; n.hasShadow = false; n.ignoresMouseEvents = true
            n.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            n.contentView = NSView(frame: NSRect(x: 0, y: 0, width: side, height: side))
            n.contentView?.wantsLayer = true
            rings.append(n)
            return n
        }()
        w.setFrameOrigin(NSPoint(x: p.x - side / 2, y: p.y - side / 2))
        guard let layer = w.contentView?.layer else { return }
        layer.sublayers = nil
        for (i, delay) in [0.0, 0.12].enumerated() {
            let c = CAShapeLayer()
            c.frame = layer.bounds
            c.path = CGPath(ellipseIn: layer.bounds.insetBy(dx: 8, dy: 8), transform: nil)
            c.fillColor = i == 0 ? NSColor(calibratedRed: 1, green: 0.78, blue: 0.36, alpha: 0.28).cgColor : nil
            c.strokeColor = NSColor(calibratedRed: 1, green: 0.74, blue: 0.3, alpha: 1).cgColor
            c.lineWidth = 4
            c.opacity = 0
            let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 0.12; grow.toValue = 1
            let fade = CAKeyframeAnimation(keyPath: "opacity"); fade.values = [0, 1, 0]; fade.keyTimes = [0, 0.2, 1]
            let g = CAAnimationGroup()
            g.animations = [grow, fade]; g.duration = 0.5; g.beginTime = CACurrentMediaTime() + delay; g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            c.add(g, forKey: "ring")
            layer.addSublayer(c)
        }
        w.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { w.orderOut(nil) }
    }
}

extension App {
    func fly(to r: CGRect) {
        guard Flight.on, orbPanel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let primary = NSScreen.screens.first else { return }
        let spot = NSPoint(x: r.midX, y: primary.frame.maxY - r.midY)
        Flight.ring(at: spot)
        if Flight.home == nil { Flight.home = orbPanel.frame.origin }
        // Beside the spot, not on it.
        let size = orbPanel.frame.size
        glide(to: NSPoint(x: spot.x + min(r.width / 2, 60) - 22, y: spot.y - size.height + 34), in: 0.26)
        homeSoon(2.2)
    }
    func homeSoon(_ wait: Double) {
        guard Flight.home != nil else { return }
        Flight.back?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, let h = Flight.home else { return }
            if self.brain.busy { return self.homeSoon(1) }
            Flight.home = nil
            self.glide(to: h, in: 0.55)
        }
        Flight.back = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }
    private func glide(to p: NSPoint, in seconds: Double) {
        let size = orbPanel.frame.size, from = orbPanel.frame.origin
        let f = (NSScreen.screens.first { $0.frame.contains(NSPoint(x: p.x + size.width / 2, y: p.y + size.height / 2)) } ?? orbPanel.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let to = NSPoint(x: min(max(f.minX, p.x), f.maxX - size.width), y: min(max(f.minY, p.y), f.maxY - size.height))
        let dx = to.x - from.x, dy = to.y - from.y
        guard hypot(dx, dy) > 6 else { return }
        bubble.orderOut(nil)
        orb.eval(String(format: "travel(%.2f, %.2f, %.2f)", dx == 0 ? 0 : (dx > 0 ? 1 : -1), dy == 0 ? 0 : (dy > 0 ? -1 : 1), seconds))
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = seconds
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
            orbPanel.animator().setFrame(NSRect(origin: to, size: size), display: true)
        } completionHandler: { [weak self] in
            guard let self else { return }
            characterLocation = NSPoint(x: self.orbPanel.frame.midX, y: self.orbPanel.frame.midY)
        }
    }
}
