import AppKit

// While Wingsuit has the mouse, the pointer is a machine: the arrow splits open, wings lock out from
// its sides, and it flies nose first from click to click; they fold away when the user has the mouse
// back. macOS lets no app in the background change the cursor itself, so this is drawn in a
// click-through panel under the real arrow, which stays exactly as it was.

// How it moves, with no window or clock of its own. Points have y going down; angles turn clockwise from straight up.
struct Suit {
    enum Phase { case folded, opening, open, folding }
    private(set) var wanted = false
    // The whole transformation, large, or only the wings popping out.
    private(set) var full = false
    private var clock: CGFloat = 0
    private var left: CGFloat = Suit.foldTime
    private(set) var velocity = CGVector.zero
    private(set) var angle: CGFloat = Suit.rest
    private(set) var bank: CGFloat = 0
    private(set) var tuck: CGFloat = 0
    private var tuckSpeed: CGFloat = 0
    private var cruise: CGFloat = Suit.hovering
    var gripping = false
    var calm = false

    init(calm: Bool = false) { self.calm = calm }

    // The way the system's arrow points.
    static let rest: CGFloat = -0.393
    static let grow: CGFloat = 0.16, turn: CGFloat = 1.05, shrink: CGFloat = 0.28
    static let popTime: CGFloat = 0.34, foldTime: CGFloat = 0.34
    static let large: CGFloat = 132, hovering: CGFloat = 52, flying: CGFloat = 62, tiny: CGFloat = 17
    private var openTime: CGFloat { full && !calm ? Suit.grow + Suit.turn + Suit.shrink : Suit.popTime }

    var phase: Phase {
        if wanted { return clock < openTime ? .opening : .open }
        return left < Suit.foldTime ? .folding : .folded
    }

    // The large part of the transformation is still playing.
    var showing: Bool { wanted && full && !calm && clock < Suit.grow + Suit.turn }

    mutating func open(full: Bool = false) {
        guard !wanted else { return }
        let was = phase
        if was == .folded { self = Suit(calm: calm); self.full = full }
        else { self.full = false; clock = Suit.popTime * (1 - left / Suit.foldTime) }
        wanted = true
    }
    mutating func fold() {
        if wanted { left = phase == .opening && !full ? Suit.foldTime * (1 - clock / openTime) : 0 }
        wanted = false; gripping = false
    }
    mutating func press() { if !calm { tuckSpeed += 27 } }

    mutating func step(_ dt: CGFloat, moved: CGVector) {
        let dt = min(max(dt, 0.001), 1.0 / 30)
        if wanted { clock += dt } else { left += dt }
        guard !calm else { velocity = .zero; tuck = 0; tuckSpeed = 0; bank = 0; angle = Suit.rest; return }
        let k = 1 - exp(-dt / 0.03)
        // A jump isn't a flight: it arrives level, where it's going.
        let jumped = hypot(moved.dx, moved.dy) > 160
        velocity.dx += ((jumped ? 0 : moved.dx / dt) - velocity.dx) * k
        velocity.dy += ((jumped ? 0 : moved.dy / dt) - velocity.dy) * k
        // Nose first, always, and back to the arrow's own angle to land.
        let off = Suit.turn(from: angle, to: speed > 0.12 ? atan2(velocity.dx, -velocity.dy) : Suit.rest)
        angle += off * (1 - exp(-dt / 0.045))
        bank += (max(-1, min(1, off)) - bank) * (1 - exp(-dt / 0.05))
        cruise += ((speed > 0.05 ? Suit.flying : Suit.hovering) - cruise) * (1 - exp(-dt / 0.13))
        for _ in 0..<2 {
            tuckSpeed += ((gripping ? 0.35 : 0) - tuck) * 420 * dt / 2 - tuckSpeed * 20 * dt / 2
            tuck += tuckSpeed * dt / 2
        }
    }

    // 0 hovering, 1 flat out.
    var speed: CGFloat { min(1, hypot(velocity.dx, velocity.dy) / 1500) }

    // The short way round.
    static func turn(from a: CGFloat, to b: CGFloat) -> CGFloat {
        var d = (b - a).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        return d
    }

    // What to show: how far through the transformation (0 the closed arrow, 1 the wings locked), how
    // long it is nose to tail, how solid, and how much gold light is on it.
    var look: (part: CGFloat, length: CGFloat, alpha: CGFloat, glow: CGFloat) {
        func ease(_ t: CGFloat) -> CGFloat { let t = min(1, max(0, t)); return t * t * (3 - 2 * t) }
        func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        switch phase {
        case .folded: return (0, Suit.tiny, 0, 0)
        case .open: return (1, cruise, 1, 0)
        case .folding:
            let u = left / Suit.foldTime
            if calm { return (1, Suit.hovering, 1 - u, 0) }
            return (1 - min(1, u * 1.15), mix(cruise, Suit.tiny, ease(u)), 1 - max(0, (u - 0.75) / 0.25), 0)
        case .opening:
            if calm { return (1, Suit.hovering, clock / openTime, 0) }
            guard full else {
                let u = clock / openTime
                return (u, mix(Suit.tiny, cruise, ease(u)) * (1 + 0.14 * sin(u * .pi)), min(1, u * 4), 0.8 * (1 - u))
            }
            if clock < Suit.grow { let u = clock / Suit.grow; return (0, mix(Suit.tiny, Suit.large, ease(u)), min(1, u * 3), u) }
            if clock < Suit.grow + Suit.turn {
                let u = (clock - Suit.grow) / Suit.turn
                return (u, Suit.large + 8 * sin(u * .pi), 1, max(0, 1 - u * 5) + max(0, (u - 0.93) / 0.07 * 0.7))
            }
            let u = (clock - Suit.grow - Suit.turn) / Suit.shrink
            return (1, mix(Suit.large, cruise, ease(u)), 1, 0.7 * max(0, 1 - u * 1.6))
        }
    }

    // The pointer has left where Wingsuit put it, and Wingsuit didn't move it.
    static func userTook(strayed: CGFloat, sinceOwn: TimeInterval) -> Bool { strayed > 4 && sinceOwn > 0.25 }
}

@MainActor
final class WingCursor: NSObject {
    static let real = WingCursor(second: false)
    // Hand's second pointer, which has no system arrow of its own.
    static let own = WingCursor(second: true)
    static var on: Bool {
        get { UserDefaults.standard.object(forKey: "wingCursor") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "wingCursor"); if !newValue { real.suit.fold() } }
    }

    // The large transformation before the first click, and the second it takes.
    static var show: Bool {
        get { UserDefaults.standard.object(forKey: "wingShow") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "wingShow") }
    }

    private let second: Bool
    private var suit = Suit()
    private var panel: NSPanel?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    // Where the nose is, in AppKit's screen coordinates.
    private var tip = NSPoint.zero
    private var ticked = NSPoint.zero
    private var anchor = NSPoint.zero
    private var ownAt = Date.distantPast
    private var foldedAt = Date.distantPast
    private var held = false

    private init(second: Bool) { self.second = second }

    // Wingsuit has the screen for now, whether or not the mouse is moving.
    func hold(_ on: Bool) {
        held = on
        guard on else { return suit.fold() }
        guard !Hand.userActive else { return }
        ownAt = Date()
        anchor = NSEvent.mouseLocation
        open(at: anchor)
    }

    // Before the first press of a job: the transformation plays where the pointer is, and nothing moves
    // until it's done. False when the user took the mouse meanwhile.
    func takeOver() async -> Bool {
        guard WingCursor.on, WingCursor.show, !Hand.userActive else { return true }
        let start = NSEvent.mouseLocation
        if suit.phase == .folded { ownAt = Date(); anchor = start; open(at: start) }
        while suit.showing {
            try? await Task.sleep(nanoseconds: 16_000_000)
            if Task.isCancelled { return false }
        }
        let now = NSEvent.mouseLocation
        return hypot(now.x - start.x, now.y - start.y) < 24
    }

    // Wingsuit has just sent this mouse event itself. p is in top-left screen coordinates: in flight,
    // where the arrow will be by the time this is on screen.
    func sent(_ type: CGEventType, at p: CGPoint) {
        guard let primary = NSScreen.screens.first else { return }
        ownAt = Date()
        anchor = NSPoint(x: p.x, y: primary.frame.maxY - p.y)
        open(at: anchor)
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: suit.press(); suit.gripping = true; (panel?.contentView as? WingView)?.ring()
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: suit.gripping = false
        default: break
        }
        // Drawn at once, not at the next frame: in flight it would trail behind the arrow.
        if link != nil { tip = anchor; place() }
    }

    // The second pointer: lands on the spot, presses, and goes.
    func land(at p: CGPoint) {
        WingCursor.real.suit.fold()
        sent(.mouseMoved, at: p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.suit.press(); (self.panel?.contentView as? WingView)?.ring() }
    }

    private func open(at p: NSPoint) {
        guard WingCursor.on, WingView.ready else { return }
        suit.calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // The whole show once a job, not at every click.
        suit.open(full: !second && WingCursor.show && Date().timeIntervalSince(foldedAt) > 20)
        guard link == nil else { return }
        let w = panel ?? {
            let w = floatingPanel(NSRect(origin: .zero, size: WingView.size))
            w.level = .screenSaver
            w.ignoresMouseEvents = true
            w.contentView = WingView(frame: NSRect(origin: .zero, size: WingView.size))
            panel = w
            return w
        }()
        tip = p
        ticked = p
        (w.contentView as? WingView)?.clear()
        place()
        w.orderFrontRegardless()
        last = CACurrentMediaTime()
        link = w.contentView?.displayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        link?.add(to: .main, forMode: .common)
    }

    private func place() {
        let o = NSPoint(x: tip.x - WingView.size.width / 2, y: tip.y - WingView.size.height / 2)
        panel?.setFrameOrigin(o)
        (panel?.contentView as? WingView)?.show(suit, origin: o)
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime(), since = Date().timeIntervalSince(ownAt), was = ticked
        if second {
            tip = anchor
            if since > 1.6 { suit.fold() }
        } else {
            tip = since < 0.03 ? anchor : NSEvent.mouseLocation
            if since <= 0.25 { anchor = tip }
            let took = Suit.userTook(strayed: hypot(tip.x - anchor.x, tip.y - anchor.y), sinceOwn: since)
            if took || (!held && since > (suit.gripping ? 30 : 4)) { suit.fold() }
        }
        ticked = tip
        suit.step(now - last, moved: CGVector(dx: tip.x - was.x, dy: was.y - tip.y))
        last = now
        (panel?.contentView as? WingView)?.trail(suit, tip: tip)
        place()
        // Nothing runs while it's folded.
        if suit.phase == .folded {
            link?.invalidate()
            link = nil
            foldedAt = Date()
            panel?.orderOut(nil)
        }
    }
}

// The pointer's picture: one layer showing a cell of Resources/pointer.png, hung by its nose from
// the middle of the panel, with a gold trail behind it. Only moved and swapped, never redrawn.
final class WingView: NSView {
    static let size = NSSize(width: 360, height: 360)
    static let gold = CGColor(srgbRed: 1, green: 0.78, blue: 0.30, alpha: 1)

    // Cells run closed arrow to wings locked; the last is the finished one again with a heavier edge, for small.
    private static let columns = 6, steps = 35, cell = CGSize(width: 340, height: 308), nose: CGFloat = 16.5, long: CGFloat = 277.5
    static var file = Bundle.main.resourceURL?.appendingPathComponent("pointer.png")
    private static let cells: [CGImage] = {
        guard let file, let all = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              all.width == Int(cell.width) * columns else { log("pointer: no picture"); return [] }
        return (0...steps).compactMap { n in all.cropping(to: CGRect(x: CGFloat(n % columns) * cell.width, y: CGFloat(n / columns) * cell.height, width: cell.width, height: cell.height)) }
    }()
    static var ready: Bool { cells.count == steps + 1 }

    private let ship = CALayer()
    private let wake: [CAShapeLayer] = (0..<14).map { _ in CAShapeLayer() }
    private var path: [(NSPoint, CGFloat)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for (n, s) in wake.enumerated() {
            let u = 1 - CGFloat(n) / CGFloat(wake.count)
            s.strokeColor = WingView.gold; s.fillColor = nil; s.lineWidth = 1 + 5 * u
            layer?.addSublayer(s)
        }
        ship.anchorPoint = CGPoint(x: 0.5, y: 1 - WingView.nose / WingView.cell.height)
        ship.bounds = CGRect(origin: .zero, size: WingView.cell)
        ship.position = CGPoint(x: frame.width / 2, y: frame.height / 2)
        ship.minificationFilter = .trilinear
        ship.shadowColor = WingView.gold; ship.shadowOffset = .zero; ship.shadowRadius = 34; ship.shadowOpacity = 0
        layer?.addSublayer(ship)
    }
    required init?(coder: NSCoder) { nil }

    func clear() { path = [] }

    func show(_ s: Suit, origin: NSPoint) {
        guard WingView.ready else { return }
        let l = s.look, k = l.length / WingView.long * (1 - 0.14 * s.tuck)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ship.contents = l.part >= 1 && l.length < 90 ? WingView.cells[WingView.steps] : WingView.cells[max(0, min(WingView.steps - 1, Int((l.part * CGFloat(WingView.steps - 1)).rounded())))]
        ship.opacity = Float(l.alpha)
        ship.shadowOpacity = Float(l.glow)
        ship.setAffineTransform(CGAffineTransform(rotationAngle: -s.angle).scaledBy(x: k * (1 - 0.18 * abs(s.bank)), y: k))
        for (n, w) in wake.enumerated() {
            guard n + 1 < path.count, case let a = min(path[n].1, path[n + 1].1), a > 0.03 else { w.path = nil; continue }
            let p = CGMutablePath()
            p.move(to: CGPoint(x: path[n].0.x - origin.x, y: path[n].0.y - origin.y))
            p.addLine(to: CGPoint(x: path[n + 1].0.x - origin.x, y: path[n + 1].0.y - origin.y))
            w.path = p
            w.opacity = Float(0.9 * a * (1 - CGFloat(n) / CGFloat(wake.count)))
        }
        CATransaction.commit()
    }

    // Where the tail has just been, and how fast it was going.
    func trail(_ s: Suit, tip: NSPoint) {
        let far = s.look.length * 0.86, flying = s.phase == .open && !s.calm
        path.insert((NSPoint(x: tip.x - sin(s.angle) * far, y: tip.y - cos(s.angle) * far), flying ? min(1, s.speed * 2) : 0), at: 0)
        if path.count > wake.count + 1 { path.removeLast() }
    }

    // A gold ring where it pressed.
    func ring() {
        guard let layer else { return }
        let r = CAShapeLayer(), d: CGFloat = 56
        r.path = CGPath(ellipseIn: CGRect(x: -d / 2, y: -d / 2, width: d, height: d), transform: nil)
        r.position = CGPoint(x: bounds.midX, y: bounds.midY)
        r.fillColor = nil; r.strokeColor = WingView.gold; r.lineWidth = 3; r.opacity = 0
        let grow = CABasicAnimation(keyPath: "transform.scale"), fade = CABasicAnimation(keyPath: "opacity"), both = CAAnimationGroup()
        grow.fromValue = 0.15; grow.toValue = 1; fade.fromValue = 1; fade.toValue = 0
        both.animations = [grow, fade]; both.duration = 0.42; both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.insertSublayer(r, below: ship)
        CATransaction.begin()
        CATransaction.setCompletionBlock { r.removeFromSuperlayer() }
        r.add(both, forKey: nil)
        CATransaction.commit()
    }
}
