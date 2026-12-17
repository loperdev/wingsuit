import AppKit
import ApplicationServices
import ScreenCaptureKit
@preconcurrency import Vision

// Claude's computer-use toolset (computer_toolset_20260801): it looks at screenshots of the main
// display and asks for clicks, keys and scrolls at pixel coordinates. Screenshots are taken at the
// display's point size, so those coordinates are screen points and need no scaling to click.
@MainActor
final class Vision {
    static let shared = Vision()

    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    // Screenshots show the display Wilco is on, so "what's on my screen" means the
    // screen the user put it on. Click coordinates come back relative to that screenshot, so the
    // display's origin in global coordinates is added before anything is clicked.
    private var origin = CGPoint.zero
    static var characterDisplay: CGDirectDisplayID {
        let sc = NSScreen.screens.first { $0.frame.contains(characterLocation) } ?? NSScreen.main
        return (sc?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
    }
    static var characterScreen: NSScreen? { NSScreen.screens.first { $0.frame.contains(characterLocation) } ?? NSScreen.main }

    static let secretApps: Set<String> = ["com.apple.Passwords", "com.apple.keychainaccess", "com.agilebits.onepassword7", "com.1password.1password", "com.bitwarden.desktop", "com.dashlane.Dashlane", "com.lastpass.LastPass", "org.keepassxc.keepassxc"]
    static func isPrivate(_ app: NSRunningApplication) -> Bool { secretApps.contains(app.bundleIdentifier ?? "") }

    private func display() async throws -> (SCDisplay, SCContentFilter) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let wanted = Vision.characterDisplay
        guard let d = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw NSError(domain: "Wingsuit", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display found."])
        }
        origin = CGDisplayBounds(d.displayID).origin
        // Leave Wingsuit's own orb and bubble out of the picture.
        // Password managers are never in it either.
        let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier || Vision.secretApps.contains($0.bundleIdentifier) }
        return (d, SCContentFilter(display: d, excludingApplications: mine, exceptingWindows: []))
    }

    // Base64 JPEG of the whole main display (or a region of it, sharpened), sized in screen points.
    // marks: numbered frames in top-left screen coordinates, drawn on a full screenshot.
    func capture(region: CGRect? = nil, marks: [(Int, CGRect)] = []) async throws -> String {
        guard Vision.permitted else {
            throw NSError(domain: "Wingsuit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Screen Recording permission is needed: ◉ › Permissions…"])
        }
        let (d, filter) = try await display()
        let config = SCStreamConfiguration()
        config.showsCursor = true
        if let region {
            config.sourceRect = region
            let scale = min(2, 1512 / max(region.width, region.height, 1))
            config.width = Int(region.width * scale)
            config.height = Int(region.height * scale)
        } else {
            config.width = d.width
            config.height = d.height
        }
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        if region == nil, !marks.isEmpty, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            let sx = CGFloat(rep.pixelsWide) / CGFloat(d.width), sy = CGFloat(rep.pixelsHigh) / CGFloat(d.height)
            let tint = NSColor(calibratedRed: 0.93, green: 0.1, blue: 0.55, alpha: 1)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10 * sy, weight: .bold), .foregroundColor: NSColor.white]
            for (n, f) in marks {
                // Top-left screen points to this picture's bottom-left pixels.
                let r = CGRect(x: (f.minX - origin.x) * sx, y: CGFloat(rep.pixelsHigh) - (f.maxY - origin.y) * sy, width: f.width * sx, height: f.height * sy)
                guard r.maxX > 0, r.maxY > 0, r.minX < CGFloat(rep.pixelsWide), r.minY < CGFloat(rep.pixelsHigh) else { continue }
                tint.withAlphaComponent(0.8).setStroke()
                let outline = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5))
                outline.lineWidth = 1
                outline.stroke()
                let s = NSAttributedString(string: "\(n)", attributes: attrs)
                let tag = CGRect(x: r.minX, y: r.maxY - s.size().height - 2, width: s.size().width + 4, height: s.size().height + 2)
                tint.setFill()
                NSBezierPath(roundedRect: tag, xRadius: 2, yRadius: 2).fill()
                s.draw(at: CGPoint(x: tag.minX + 2, y: tag.minY + 1))
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else {
            throw NSError(domain: "Wingsuit", code: 3, userInfo: [NSLocalizedDescriptionKey: "Couldn't encode the screenshot."])
        }
        return jpeg.base64EncodedString()
    }

    // Text on the screen and the middle of each piece, in screenshot coordinates. Read on this Mac.
    func words(in region: CGRect? = nil) async throws -> [(text: String, at: CGPoint, box: CGRect)] {
        let (d, filter) = try await display()
        let area = region ?? CGRect(x: 0, y: 0, width: d.width, height: d.height)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.sourceRect = area
        config.width = Int(area.width * 2)
        config.height = Int(area.height * 2)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let found: [(String, CGRect)] = await withCheckedContinuation { c in
            Vision.reading.addOperation {
                let r = VNRecognizeTextRequest()
                r.recognitionLevel = .accurate
                r.usesLanguageCorrection = false
                try? VNImageRequestHandler(cgImage: image).perform([r])
                let gray = Gray(image)
                c.resume(returning: (r.results ?? []).flatMap { o -> [(String, CGRect)] in
                    guard let t = o.topCandidates(1).first else { return [] }
                    return gray.map { Vision.pieces(t.string, o.boundingBox, in: $0) } ?? [(t.string, o.boundingBox)]
                })
            }
        }
        return found.map { text, b in
            let box = CGRect(x: area.minX + b.minX * area.width, y: area.minY + (1 - b.maxY) * area.height, width: b.width * area.width, height: b.height * area.height)
            return (text, CGPoint(x: box.midX, y: box.midY), box)
        }
    }
    // The picture in greys, for measuring the space between words.
    struct Gray {
        let width: Int, height: Int
        var pixels: [UInt8]
        init(width: Int, height: Int, pixels: [UInt8]) { self.width = width; self.height = height; self.pixels = pixels }
        init?(_ image: CGImage) {
            width = image.width; height = image.height
            pixels = [UInt8](repeating: 0, count: width * height)
            let (w, h) = (width, height)
            let ok = pixels.withUnsafeMutableBytes { p -> Bool in
                guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
        }
    }

    // A row of menus or tabs is read as one line, and its middle is none of them: a click on "Insert"
    // would land somewhere in "File Edit View Insert". Where the space between words is much wider
    // than a space, they're separate things, each with its own place. `box` has y going up, 0 to 1.
    nonisolated static func pieces(_ line: String, _ box: CGRect, in g: Gray) -> [(String, CGRect)] {
        let words = line.split(separator: " ").map(String.init)
        let x0 = max(0, Int(box.minX * CGFloat(g.width))), x1 = min(g.width, Int(box.maxX * CGFloat(g.width)))
        let y0 = max(0, Int((1 - box.maxY) * CGFloat(g.height))), y1 = min(g.height, Int((1 - box.minY) * CGFloat(g.height)))
        let h = y1 - y0
        guard words.count > 1, h > 6, x1 - x0 > h * 3 else { return [(line, box)] }
        var count = [Int](repeating: 0, count: 16)
        for y in stride(from: y0, to: y1, by: 2) { for x in stride(from: x0, to: x1, by: 2) { count[Int(g.pixels[y * g.width + x]) / 16] += 1 } }
        let back = count.indices.max { count[$0] < count[$1] }! * 16 + 8
        // Runs of columns with something drawn in them, joined up over anything narrower than a wide gap.
        var runs: [(Int, Int)] = []
        for x in x0..<x1 where (y0..<y1).contains(where: { abs(Int(g.pixels[$0 * g.width + x]) - back) > 48 }) {
            if let last = runs.last, x - last.1 < h * 8 / 10 { runs[runs.count - 1].1 = x + 1 } else { runs.append((x, x + 1)) }
        }
        guard runs.count > 1, runs.count <= words.count else { return [(line, box)] }
        // Each run takes the words that best fill it, in order.
        let ink = runs.map { CGFloat($0.1 - $0.0) }, letters = words.map { CGFloat($0.count) + 0.5 }
        let scale = ink.reduce(0, +) / letters.reduce(0, +)
        var out: [(String, CGRect)] = [], n = 0
        for (i, r) in runs.enumerated() {
            var take = 1, got = letters[n] * scale
            let spare = words.count - n - (runs.count - i - 1)
            while take < spare, i == runs.count - 1 || abs(got + letters[n + take] * scale - ink[i]) < abs(got - ink[i]) { got += letters[n + take] * scale; take += 1 }
            out.append((words[n..<n + take].joined(separator: " "), CGRect(x: CGFloat(r.0) / CGFloat(g.width), y: box.minY, width: ink[i] / CGFloat(g.width), height: box.height)))
            n += take
        }
        return out
    }
    private static let reading: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; return q }()

    // The same for one app's front window only: nothing from the windows around it.
    func words(of app: NSRunningApplication) async throws -> [(text: String, at: CGPoint, box: CGRect)] {
        let (d, _) = try await display()
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let frames = list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int ?? 1) == 0 }
            .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
        guard let f = frames.first(where: { $0.width > 300 && $0.height > 200 }) else { return [] }
        let r = f.offsetBy(dx: -origin.x, dy: -origin.y).intersection(CGRect(x: 0, y: 0, width: d.width, height: d.height))
        guard !r.isNull, r.width > 100, r.height > 100 else { return [] }
        return try await words(in: r)
    }

    // The middle of an app's front window, for scrolling it.
    func middle(of app: NSRunningApplication) -> CGPoint {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let f = list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int ?? 1) == 0 }
            .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }.first { $0.width > 300 && $0.height > 200 }
        return f.map { CGPoint(x: $0.midX - origin.x, y: $0.midY - origin.y) } ?? pointer
    }

    // The word or label under a point, allowing for the button around it.
    func word(at p: CGPoint) async -> String? {
        let near = CGRect(x: max(0, p.x - 220), y: max(0, p.y - 40), width: 440, height: 80)
        let hits = (try? await words(in: near)) ?? []
        return hits.filter { $0.box.insetBy(dx: -24, dy: -12).contains(p) }.min { hypot($0.at.x - p.x, $0.at.y - p.y) < hypot($1.at.x - p.x, $1.at.y - p.y) }?.text
    }

    // Where the pointer is now, in the same coordinates the model uses.
    var pointer: CGPoint { CGPoint(x: cursor.x - origin.x, y: cursor.y - origin.y) }

    // Models sometimes write a coordinate as text ("[898, 837]"). As numbers it can be checked; a press
    // with no place given is one where the pointer is; anything else is nil, for "don't".
    nonisolated static func placed(_ member: String, _ input: [String: Any], pointer: CGPoint) -> [String: Any]? {
        var input = input
        for key in ["coordinate", "start_coordinate"] {
            guard let v = input[key], !(v is NSNull) else { input[key] = nil; continue }
            let list: [Double]
            if let a = v as? [Any] { list = a.compactMap { ($0 as? NSNumber)?.doubleValue ?? ($0 as? String).flatMap(Double.init) }; guard list.count == a.count else { return nil } }
            else if let s = v as? String { list = s.components(separatedBy: CharacterSet(charactersIn: "[](), ")).filter { !$0.isEmpty }.compactMap(Double.init) }
            else if let d = v as? [String: Any], let x = d["x"] as? NSNumber, let y = d["y"] as? NSNumber { list = [x.doubleValue, y.doubleValue] }
            else { return nil }
            guard list.count == 2, list.allSatisfy(\.isFinite) else { return nil }
            input[key] = list.map { NSNumber(value: $0) }
        }
        if member.hasSuffix("_click"), input["coordinate"] == nil { input["coordinate"] = [NSNumber(value: pointer.x), NSNumber(value: pointer.y)] }
        return input
    }

    private func point(_ v: Any?) -> CGPoint? {
        guard let a = v as? [Any], a.count == 2, let x = (a[0] as? NSNumber)?.doubleValue, let y = (a[1] as? NSNumber)?.doubleValue else { return nil }
        return CGPoint(x: x, y: y)
    }

    private func flags(_ text: String?) -> CGEventFlags {
        var f: CGEventFlags = []
        for part in (text ?? "").lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }) {
            switch part {
            case "cmd", "command", "super", "meta": f.insert(.maskCommand)
            case "shift": f.insert(.maskShift)
            case "alt", "option": f.insert(.maskAlternate)
            case "ctrl", "control": f.insert(.maskControl)
            default: break
            }
        }
        return f
    }

    // Screenshot pixels → global screen coordinates.
    func global(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + origin.x, y: p.y + origin.y) }

    // The label of whatever is under a screenshot point, for the safety check before clicking it.
    func label(at shot: CGPoint) -> String {
        let p = global(shot)
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el) == .success, let el else { return "" }
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            var v: AnyObject?
            if AXUIElementCopyAttributeValue(el, key as CFString, &v) == .success, let s = v as? String, !s.isEmpty { return String(s.prefix(80)) }
        }
        return ""
    }

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left, clicks: Int = 1, flags f: CGEventFlags = [], ahead: CGPoint? = nil) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        e.flags = f
        e.post(tap: .cghidEventTap)
        Hand.noteOwnMouse()
        WingCursor.real.sent(type, at: ahead ?? p)
    }

    // The pointer flies to where it's going rather than jumping, so the user can follow it. False when
    // they grabbed the mouse on the way: it's theirs, and nothing is pressed.
    private func glide(to end: CGPoint) async -> Bool {
        let start = cursor
        let far = hypot(end.x - start.x, end.y - start.y)
        if WingCursor.on, far > 60, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let steps = Vision.flight(far)
            var last = start
            for i in 1..<steps {
                let now = cursor
                if i > 2, hypot(now.x - last.x, now.y - last.y) > 24 { return false }
                func at(_ step: Double) -> CGPoint {
                    let t = min(1, step / Double(steps)), e = t * t * (3 - 2 * t)
                    return CGPoint(x: start.x + (end.x - start.x) * e, y: start.y + (end.y - start.y) * e)
                }
                last = at(Double(i))
                // A window reaches the screen later than the arrow does, so the wings are sent on ahead.
                mouse(.mouseMoved, last, ahead: at(Double(i) + Vision.lead))
                try? await Task.sleep(nanoseconds: 12_000_000)
            }
        }
        mouse(.mouseMoved, end)
        return true
    }
    private static let lead = 0.75
    // Long enough to see it fly: a seventh of a second for a short hop, under half across the screen.
    nonisolated static func flight(_ distance: CGFloat) -> Int { min(32, max(11, Int(distance / 30))) }

    private var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    // Waits until the screen stops changing (two matching small frames in a row), at most `max` seconds.
    // Returns the seconds waited. Without Screen Recording it simply waits `max`.
    @discardableResult
    func waitForStill(max: Double, min: Double = 0.05) async -> Double {
        let t0 = Date()
        func elapsed() -> Double { Date().timeIntervalSince(t0) }
        try? await Task.sleep(nanoseconds: UInt64(min * 1_000_000_000))
        guard Vision.permitted, let (_, filter) = try? await display() else {
            try? await Task.sleep(nanoseconds: UInt64(Swift.max(0, max - elapsed()) * 1_000_000_000))
            return elapsed()
        }
        let config = SCStreamConfiguration()
        config.width = 192
        config.height = 124
        config.showsCursor = false
        func frame() async -> [UInt8]? {
            guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  let data = img.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return nil }
            return Array(UnsafeBufferPointer(start: p, count: CFDataGetLength(data)))
        }
        var last = await frame()
        var still = 0
        while elapsed() < max {
            try? await Task.sleep(nanoseconds: 60_000_000)
            let now = await frame()
            if let a = last, let b = now, a.count == b.count {
                var changed = 0
                for i in stride(from: 0, to: a.count, by: 4) where abs(Int(a[i]) - Int(b[i])) > 12 || abs(Int(a[i + 1]) - Int(b[i + 1])) > 12 { changed += 1 }
                still = changed <= a.count / 4 / 500 ? still + 1 : 0
                if still >= 2 { break }
            } else { still = 0 }
            last = now
        }
        return elapsed()
    }

    // Runs one member call; returns (text or nil, image base64 or nil, isError).
    func run(_ member: String, _ input: [String: Any], settle: Bool = true) async -> (String?, String?, Bool) {
        let at = point(input["coordinate"]).map(global) ?? cursor
        let f = flags(input["text"] as? String)
        switch member {
        case "screenshot":
            do { return (nil, try await capture(), false) } catch { return (error.localizedDescription, nil, true) }
        case "zoom":
            guard let r = input["region"] as? [NSNumber], r.count == 4 else { return ("region must be [x0, y0, x1, y1]", nil, true) }
            let rect = CGRect(x: r[0].doubleValue, y: r[1].doubleValue, width: r[2].doubleValue - r[0].doubleValue, height: r[3].doubleValue - r[1].doubleValue)
            do { return (nil, try await capture(region: rect), false) } catch { return (error.localizedDescription, nil, true) }
        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            let button: CGMouseButton = member == "right_click" ? .right : member == "middle_click" ? .center : .left
            let clicks = member == "double_click" ? 2 : member == "triple_click" ? 3 : 1
            let (down, up): (CGEventType, CGEventType) = button == .right ? (.rightMouseDown, .rightMouseUp) : button == .center ? (.otherMouseDown, .otherMouseUp) : (.leftMouseDown, .leftMouseUp)
            // The user is busy with the mouse, or the target isn't in front: Wingsuit's own pointer,
            // which waits for their hands to pause and puts the cursor and front app back after.
            if button != .center, f.isEmpty, let pid = InputGuard.owner(at: at), let app = NSRunningApplication(processIdentifier: pid), Hand.wanted(for: app) {
                if let why = await Hand.click(at, pid: pid, count: clicks, right: button == .right) { return ("Not clicked: \(why). Wait a moment and try again.", nil, true) }
                return ("OK (with Wingsuit's own pointer: the user's cursor and front app were put back)", nil, false)
            }
            guard await glide(to: at) else { return ("Not clicked: the user took the mouse. Stop here, and ask whether to carry on.", nil, true) }
            for n in 1...clicks {
                mouse(down, at, button, clicks: n, flags: f)
                mouse(up, at, button, clicks: n, flags: f)
            }
            if settle { await waitForStill(max: 0.8) }
            return ("OK", nil, false)
        case "left_click_drag":
            guard let start = point(input["start_coordinate"]).map(global) else { return ("start_coordinate is required", nil, true) }
            mouse(.leftMouseDown, start, flags: f)
            for i in 1...10 {
                let t = CGFloat(i) / 10
                mouse(.leftMouseDragged, CGPoint(x: start.x + (at.x - start.x) * t, y: start.y + (at.y - start.y) * t), flags: f)
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            mouse(.leftMouseUp, at, flags: f)
            return ("OK", nil, false)
        case "mouse_move":
            mouse(.mouseMoved, at)
            return ("OK", nil, false)
        case "left_mouse_down":
            mouse(.leftMouseDown, cursor)
            return ("OK", nil, false)
        case "left_mouse_up":
            mouse(.leftMouseUp, cursor)
            return ("OK", nil, false)
        case "cursor_position":
            return ("\(Int(cursor.x - origin.x)), \(Int(cursor.y - origin.y))", nil, false)
        case "scroll":
            if input["coordinate"] != nil { mouse(.mouseMoved, at) }
            let amount = Int32((input["scroll_amount"] as? NSNumber)?.intValue ?? 3) * 3
            let dir = input["scroll_direction"] as? String ?? "down"
            let dy: Int32 = dir == "up" ? amount : dir == "down" ? -amount : 0
            let dx: Int32 = dir == "left" ? amount : dir == "right" ? -amount : 0
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)?.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 250_000_000)
            return ("OK", nil, false)
        case "type":
            let r = Keyboard.type(input["text"] as? String ?? "", enter: false)
            return (r, nil, !r.hasPrefix("Typed"))
        case "key":
            let spec = Vision.keyName(input["text"] as? String ?? "")
            let times = max(1, min(100, (input["repeat"] as? NSNumber)?.intValue ?? 1))
            for _ in 0..<times {
                let r = Keyboard.shortcut(spec)
                if r != "Pressed" { return (r, nil, true) }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            return ("OK", nil, false)
        case "hold_key":
            return ("hold_key isn't supported here; use key.", nil, true)
        case "wait":
            let secs = min(10, (input["duration"] as? NSNumber)?.doubleValue ?? 1)
            let waited = await waitForStill(max: secs, min: 0.25)
            return (String(format: "OK (the screen settled after %.1fs)", waited), nil, false)
        default:
            return ("Unknown computer action \(member)", nil, true)
        }
    }

    // xdotool-style names ("Return", "ctrl+a", "Page_Down") → Keyboard.shortcut's "cmd+…" format.
    static func keyName(_ text: String) -> String {
        let map = ["return": "enter", "kp_enter": "enter", "backspace": "backspace", "escape": "escape", "esc": "escape",
                   "page_up": "pageup", "page_down": "pagedown", "prior": "pageup", "next": "pagedown", "super": "cmd",
                   "delete": "forwarddelete", "space": "space", "tab": "tab"]
        return text.split(separator: "+").map { part -> String in
            let p = part.lowercased()
            return map[p] ?? p
        }.joined(separator: "+")
    }
}
