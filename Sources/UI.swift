import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import UserNotifications
import ServiceManagement

// Wingsuit's window: one place to watch it work and to set it up. Everything here reads the same
// state the voice side writes (memory, ledger, policy, vault), so nothing is duplicated.

// MARK: - Look

// Two inks, one accent (the orb's blue), hairlines instead of shadows, New York for titles and
// numbers, SF Pro for everything else, SF Mono for what Wingsuit did.
enum Look {
    static func dyn(_ light: Int, _ dark: Int, alpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: alpha)
        })
    }
    static let paper = dyn(0xF6F5F1, 0x0F1115)
    static let side = dyn(0xEEEDE8, 0x141720)
    static let card = dyn(0xFFFFFF, 0x1A1E27)
    static let ink = dyn(0x17191E, 0xECEAE4)
    static let muted = dyn(0x6E727B, 0x8C919B)
    static let faint = dyn(0x17191E, 0xFFFFFF, alpha: 0.07)
    static let line = dyn(0x17191E, 0xFFFFFF, alpha: 0.10)
    static let accent = dyn(0x0B7BE0, 0x3AC7FF)
    static let accentSoft = dyn(0x0B7BE0, 0x3AC7FF, alpha: 0.12)
    static let ok = dyn(0x1F8A5B, 0x4CC58D)
    static let warn = dyn(0xB7791F, 0xE0B04C)
    static let bad = dyn(0xC2403B, 0xF0716C)

    static func title(_ size: CGFloat = 26) -> Font { .system(size: size, weight: .medium, design: .serif) }
    static func number(_ size: CGFloat = 30) -> Font { .system(size: size, weight: .regular, design: .serif) }
    static let body = Font.system(size: 13)
    static let small = Font.system(size: 11.5)
    static let mono = Font.system(size: 11.5, design: .monospaced)
    static let label = Font.system(size: 12.5, weight: .medium)
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Look.card)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Look.line, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Look.title()).foregroundStyle(Look.ink)
            if !subtitle.isEmpty { Text(subtitle).font(Look.body).foregroundStyle(Look.muted) }
        }
        .padding(.bottom, 18)
    }
}

struct Pill: View {
    let text: String
    var color: Color = Look.muted
    var body: some View {
        Text(text).font(Look.small.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.12)).clipShape(Capsule())
    }
}

struct Dot: View {
    var color: Color
    var body: some View { Circle().fill(color).frame(width: 8, height: 8) }
}

// A labelled row with a control on the right, separated by hairlines inside a Card.
struct Row<Control: View>: View {
    let title: String
    var detail: String = ""
    @ViewBuilder var control: () -> Control
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Look.label).foregroundStyle(Look.ink)
                if !detail.isEmpty { Text(detail).font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, 10)
    }
}

struct Hairline: View { var body: some View { Rectangle().fill(Look.line).frame(height: 1) } }

struct Switch: View {
    @Binding var on: Bool
    var body: some View { Toggle("", isOn: $on).toggleStyle(.switch).labelsHidden().tint(Look.accent) }
}

struct SmallButton: View {
    let title: String
    var prominent = false
    var danger = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(Look.small.weight(.medium))
                .padding(.horizontal, 11).padding(.vertical, 5)
                .foregroundStyle(prominent ? Color.white : danger ? Look.bad : Look.ink)
                .background(prominent ? Look.accent : Look.faint)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - State the window watches

@MainActor
final class AppUI: ObservableObject {
    static let shared = AppUI()

    enum Role { case you, wilco, step, screen, note }
    struct Turn: Identifiable {
        let id = UUID()
        let at = Date()
        let role: Role
        let text: String
        var image: NSImage? = nil
    }
    struct Ask {
        let question: String
        // nil: the voice engine is waiting for a spoken answer, so there are no buttons.
        let answer: ((String) -> Void)?
        let at = Date()
    }

    @Published var status = "Idle"
    @Published var detail = ""
    @Published var turns: [Turn] = []
    @Published var ask: Ask?
    @Published var micLevel: Double = 0
    @Published var engineConnected = false
    @Published var chromeConnected = false
    @Published var listening = true

    var onTalk: () -> Void = {}
    var onStop: () -> Void = {}
    var onPause: () -> Void = {}
    var onPreviewVoice: (String) -> Void = { _ in }
    var onRestart: () -> Void = {}
    var onDemo: (@escaping () -> Void) -> Void = { $0() }
    var onSettingChanged: (String) -> Void = { _ in }
    // The user said yes to a card prepared overnight.
    var onCard: (Knowledge.Card) -> Void = { _ in }
    @Published var knowledgeVersion = 0

    private func add(_ t: Turn) {
        turns.append(t)
        if turns.count > 300 { turns.removeFirst(turns.count - 300) }
    }
    func heard(_ text: String) {
        add(Turn(role: .you, text: text))
        Pulse.shared.started(text)
        // The user's words answer a voice-mode question; the buttons go away everywhere.
        if let a = ask, a.answer == nil { ask = nil; }
    }
    func said(_ text: String) {
        let spoken = text.replacingOccurrences(of: "\n---\n", with: "\n")
        guard !spoken.isEmpty, spoken != "Stopped." else { return }
        add(Turn(role: .wilco, text: spoken))
        Pulse.shared.done(text)
    }
    func step(_ text: String) {
        let t = text.trimmingCharacters(in: CharacterSet(charactersIn: "…. "))
        guard !t.isEmpty, t != "Listening", t != "On it" else { return }
        if let last = turns.last, last.role == .step, last.text == t { return }
        add(Turn(role: .step, text: t))
    }
    func screen(_ base64: String) {
        guard let data = Data(base64Encoded: base64), let img = NSImage(data: data) else { return }
        add(Turn(role: .screen, text: "Wingsuit looked at the screen", image: img))
    }
    func note(_ text: String) { add(Turn(role: .note, text: text)) }
}

// MARK: - Notifications and keep-awake

@MainActor
enum Notify {
    static var done: Bool { get { UserDefaults.standard.object(forKey: "notifyDone") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "notifyDone") } }
    static var needsYou: Bool { get { UserDefaults.standard.object(forKey: "notifyNeedsYou") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "notifyNeedsYou") } }
    static var sound: Bool { get { UserDefaults.standard.object(forKey: "notifySound") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "notifySound") } }
    static var keepAwake: Bool { get { UserDefaults.standard.object(forKey: "keepAwake") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "keepAwake") } }

    static func request() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = String(body.prefix(180))
        if sound { c.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // While Wingsuit works the Mac stays awake, if the setting says so.
    private static var activity: NSObjectProtocol?
    static func working(_ on: Bool) {
        if on, keepAwake, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason: "Wingsuit is working")
        } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }
}

// MARK: - Usage

// Tokens per day, from both engines. No prices: those drift, and the counts are what's true.
enum Usage {
    private static let key = "usageByDay"
    static func day(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
    static func add(input: Int = 0, output: Int = 0, cacheRead: Int = 0, ttsChars: Int = 0) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Int]] ?? [:]
        var d = all[day()] ?? [:]
        d["in", default: 0] += input
        d["out", default: 0] += output
        d["cache", default: 0] += cacheRead
        d["tts", default: 0] += ttsChars
        all[day()] = d
        // Keep a month.
        for k in all.keys.sorted().dropLast(31) { all[k] = nil }
        UserDefaults.standard.set(all, forKey: key)
    }
    static func days() -> [(String, [String: Int])] {
        let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Int]] ?? [:]
        return all.sorted { $0.key > $1.key }
    }
}

// MARK: - Window

@MainActor
final class AppWindow: NSObject, NSWindowDelegate {
    static let shared = AppWindow()
    private var window: NSWindow?
    let selection = Selection()

    final class Selection: ObservableObject { @Published var section: Section = .live }

    enum Section: String, CaseIterable, Identifiable {
        case live = "Live", activity = "Activity", routines = "Routines", approvals = "Approvals", apps = "Apps", memory = "Memory", voice = "Voice",
             phone = "Phone", secrets = "Secrets", notifications = "Notifications", permissions = "Permissions", models = "Models", usage = "Usage", general = "General"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .live: "waveform"
            case .activity: "clock.arrow.circlepath"
            case .routines: "calendar.badge.clock"
            case .approvals: "checkmark.shield"
            case .apps: "macwindow"
            case .memory: "text.book.closed"
            case .voice: "mic"
            case .phone: "iphone"
            case .secrets: "key"
            case .notifications: "bell"
            case .permissions: "lock.shield"
            case .models: "cpu"
            case .usage: "chart.bar"
            case .general: "slider.horizontal.3"
            }
        }
    }

    func show(_ section: Section? = nil) {
        if let section { selection.section = section }
        if window == nil { build() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // In the Dock whenever "Show in Dock" is on (the default), and while the window is open regardless,
    // so the Dock icon, Cmd-Tab and the menu bar item all lead to the same window.
    static var dockIcon: Bool { UserDefaults.standard.object(forKey: "dockIcon") as? Bool ?? true }
    func applyDockPolicy() {
        NSApp.setActivationPolicy(Self.dockIcon || isVisible ? .regular : .accessory)
    }

    var isVisible: Bool { window?.isVisible ?? false }
    func appearance(light: Bool) { if window == nil { build() }; window?.appearance = NSAppearance(named: light ? .aqua : .darkAqua) }
    var isKey: Bool { window?.isKeyWindow ?? false }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Wingsuit"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 820, height: 520)
        w.delegate = self
        w.setFrameAutosaveName("AppWindow")
        w.contentView = NSHostingView(rootView: RootView().environmentObject(AppUI.shared).environmentObject(selection))
        if UserDefaults.standard.string(forKey: "NSWindow Frame AppWindow") == nil { w.center() }
        window = w
    }

    func windowWillClose(_ notification: Notification) {
        // The window is still visible here; decide once it has gone.
        DispatchQueue.main.async { self.applyDockPolicy() }
    }

    // For the debug harness: a picture of the window as it is.
    func snapshot(to path: String) {
        guard let number = window?.windowNumber else { return }
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let w = content.windows.first(where: { $0.windowID == CGWindowID(number) }) else { return }
            let config = SCStreamConfiguration()
            config.width = Int(w.frame.width) * 2
            config.height = Int(w.frame.height) * 2
            config.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: config) else { return }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}

struct RootView: View {
    @EnvironmentObject var ui: AppUI
    @EnvironmentObject var sel: AppWindow.Selection

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: 208)
                .background(Look.side)
            Rectangle().fill(Look.line).frame(width: 1)
            Group {
                switch sel.section {
                case .live: LiveView()
                case .activity: ActivityView()
                case .routines: RoutinesView()
                case .approvals: ApprovalsView()
                case .apps: AppsView()
                case .memory: MemoryView()
                case .voice: VoiceView()
                case .phone: PhoneView()
                case .secrets: SecretsView()
                case .notifications: NotificationsView()
                case .permissions: PermissionsView()
                case .models: ModelsView()
                case .usage: UsageView()
                case .general: GeneralView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Look.paper)
        }
        .ignoresSafeArea()
    }
}

struct Sidebar: View {
    @EnvironmentObject var ui: AppUI
    @EnvironmentObject var sel: AppWindow.Selection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                OrbMark(size: 18)
                Text("Wingsuit").font(.system(size: 17, weight: .medium, design: .serif)).foregroundStyle(Look.ink)
            }
            .padding(.leading, 18).padding(.top, 44).padding(.bottom, 18)
            ForEach(AppWindow.Section.allCases) { s in
                let on = sel.section == s
                Button { sel.section = s } label: {
                    HStack(spacing: 10) {
                        Image(systemName: s.symbol).font(.system(size: 13, weight: .medium)).frame(width: 18)
                        Text(s.rawValue).font(.system(size: 13, weight: on ? .medium : .regular))
                        Spacer()
                        if s == .live, ui.ask != nil { Dot(color: Look.warn) }
                    }
                    .foregroundStyle(on ? Look.ink : Look.muted)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(on ? Look.faint : .clear)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                if s == .live || s == .secrets { Spacer().frame(height: 8) }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) { Dot(color: ui.listening ? Look.ok : Look.warn); Text(ui.listening ? "Listening for ⌃⌥Space" : "Paused").font(Look.small).foregroundStyle(Look.muted) }
                HStack(spacing: 6) { Dot(color: ui.engineConnected ? Look.ok : Look.muted); Text(ui.engineConnected ? "Voice engine ready" : Sidecar.enabled ? "Voice engine starting" : "Built-in voice").font(Look.small).foregroundStyle(Look.muted) }
                HStack(spacing: 6) { Dot(color: ui.chromeConnected ? Look.ok : Look.muted); Text(ui.chromeConnected ? "Chrome helper connected" : "Chrome helper off").font(Look.small).foregroundStyle(Look.muted) }
            }
            .padding(18)
        }
    }
}

// The orb, small and still: Wingsuit's mark.
// The character as a mark: the window uses the rendered Bean, the menu bar a template silhouette
// (the same head and pill eyes, in whatever colour the menu bar wants).
@MainActor enum Marks {
    static let bean: NSImage? = Bundle.main.url(forResource: "mascot", withExtension: "png").flatMap { NSImage(contentsOf: $0) }

    // The face in the menu bar changes with what Wingsuit is doing.
    enum TrayState { case idle, listening, working, speaking, paused, needsYou, error, done }

    static func menuBar(_ state: TrayState = .idle) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let head = NSBezierPath(roundedRect: NSRect(x: 1, y: 1.5, width: 18, height: 15), xRadius: 7.5, yRadius: 7)
            // Eyes: pills at rest, dots while listening, shifted while working, lines when paused, crosses on error.
            let dx: CGFloat = state == .working ? 1.2 : 0, dy: CGFloat = state == .working ? -0.8 : 0
            for x: CGFloat in [5.2, 10.8] {
                switch state {
                case .listening, .needsYou:
                    head.append(NSBezierPath(ovalIn: NSRect(x: x + 0.6 + dx, y: 7.9 + dy, width: 2.8, height: 2.8)))
                case .paused:
                    head.append(NSBezierPath(roundedRect: NSRect(x: x, y: 7.6, width: 4, height: 1.1), xRadius: 0.55, yRadius: 0.55))
                case .error:
                    for angle: CGFloat in [45, -45] {
                        let bar = NSBezierPath(roundedRect: NSRect(x: -2.2, y: -0.6, width: 4.4, height: 1.2), xRadius: 0.6, yRadius: 0.6)
                        let move = AffineTransform(translationByX: x + 2, byY: 9.3)
                        var rotate = AffineTransform(rotationByDegrees: angle)
                        rotate.append(move)
                        bar.transform(using: rotate)
                        head.append(bar)
                    }
                case .speaking:
                    head.append(NSBezierPath(roundedRect: NSRect(x: x, y: 8.0, width: 4, height: 2.6), xRadius: 1.3, yRadius: 1.3))
                default:
                    head.append(NSBezierPath(roundedRect: NSRect(x: x + dx, y: 8.4 + dy, width: 4, height: 1.9), xRadius: 0.95, yRadius: 0.95))
                }
            }
            head.windingRule = .evenOdd
            NSColor.black.setFill()
            head.fill()
            // A dot at the corner when it needs you or has finished something you haven't seen.
            if state == .needsYou || state == .done {
                let ring = NSBezierPath(ovalIn: NSRect(x: 13.2, y: 11.2, width: 6.6, height: 6.6))
                NSColor.white.setFill(); ring.fill()
                let dot = NSBezierPath(ovalIn: NSRect(x: 14.2, y: 12.2, width: 4.6, height: 4.6))
                NSColor.black.setFill(); dot.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct OrbMark: View {
    var size: CGFloat = 18
    var body: some View {
        if let bean = Marks.bean {
            Image(nsImage: bean).resizable().aspectRatio(contentMode: .fit).frame(width: size * 1.3, height: size * 1.3)
        } else {
            Image(nsImage: Marks.menuBar()).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size).foregroundStyle(Look.ink)
        }
    }
}

// A page: title, then content that scrolls.
struct Page<Content: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: title, subtitle: subtitle)
                content()
            }
            .padding(.horizontal, 32).padding(.top, 44).padding(.bottom, 32)
            .frame(maxWidth: 720, alignment: .leading)
        }
    }
}

// MARK: - Live

struct LiveView: View {
    @EnvironmentObject var ui: AppUI

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ui.status).font(Look.title(30)).foregroundStyle(Look.ink)
                    Text(ui.detail.isEmpty ? "Tap ⌃⌥Space and talk. What Wingsuit hears, does and says shows up here." : ui.detail).font(Look.body).foregroundStyle(Look.muted)
                }
                Spacer()
                Meter(level: ui.micLevel)
                SmallButton(title: "Talk", prominent: true) { ui.onTalk() }
                SmallButton(title: "Stop") { ui.onStop() }
            }
            .padding(.horizontal, 32).padding(.top, 44).padding(.bottom, 16)
            Hairline()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        let cards = Knowledge.shared.fresh
                        if !cards.isEmpty {
                            HStack(spacing: 8) { Dot(color: Look.accent); Text("Prepared overnight · \(cards.count)").font(Look.small.weight(.medium)).foregroundStyle(Look.accent) }.padding(.top, 4)
                            ForEach(cards) { c in MorningCard(card: c).id(c.id) }
                            Hairline().padding(.vertical, 6)
                        }
                        if ui.turns.isEmpty && cards.isEmpty {
                            Text("Nothing yet this session.").font(Look.body).foregroundStyle(Look.muted).padding(.top, 24)
                        }
                        ForEach(ui.turns) { t in TurnView(turn: t).id(t.id) }
                        if let ask = ui.ask { AskCard(ask: ask).id("ask") }
                    }
                    .padding(.horizontal, 32).padding(.vertical, 20)
                    .frame(maxWidth: 760, alignment: .leading)
                }
                .onChange(of: ui.turns.count) { _ in withAnimation { proxy.scrollTo(ui.ask == nil ? ui.turns.last?.id : nil, anchor: .bottom) } }
                .onChange(of: ui.ask?.question) { _ in if ui.ask != nil { withAnimation { proxy.scrollTo("ask", anchor: .bottom) } } }
            }
        }
    }
}

struct Meter: View {
    var level: Double
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<14, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(Double(i) / 14 < level ? Look.accent : Look.faint)
                    .frame(width: 3, height: 6 + CGFloat(i % 3) * 3)
            }
        }
        .frame(height: 14)
    }
}

struct TurnView: View {
    let turn: AppUI.Turn
    private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()

    var body: some View {
        switch turn.role {
        case .you:
            HStack {
                Spacer(minLength: 120)
                Text(turn.text).font(Look.body).foregroundStyle(Look.paper)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Look.ink).clipShape(RoundedRectangle(cornerRadius: 14))
            }
        case .wilco:
            HStack(alignment: .top, spacing: 10) {
                OrbMark(size: 14).padding(.top, 9)
                Text(turn.text).font(Look.body).foregroundStyle(Look.ink).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Look.card).overlay(RoundedRectangle(cornerRadius: 14).stroke(Look.line))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                Spacer(minLength: 120)
            }
        case .step:
            HStack(spacing: 8) {
                Text(Self.time.string(from: turn.at)).font(Look.mono).foregroundStyle(Look.muted.opacity(0.7))
                Text(turn.text).font(Look.mono).foregroundStyle(Look.muted)
            }
            .padding(.leading, 24)
        case .screen:
            if let img = turn.image {
                VStack(alignment: .leading, spacing: 6) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Look.line))
                    Text(turn.text).font(Look.small).foregroundStyle(Look.muted)
                }
                .padding(.leading, 24)
            }
        case .note:
            Text(turn.text).font(Look.small).foregroundStyle(Look.muted).padding(.leading, 24)
        }
    }
}

struct AskCard: View {
    let ask: AppUI.Ask
    @EnvironmentObject var ui: AppUI
    var body: some View {
        Card {
            HStack(spacing: 8) { Dot(color: Look.warn); Text("Wingsuit needs your OK").font(Look.small.weight(.medium)).foregroundStyle(Look.warn) }
            Text(ask.question).font(.system(size: 15, weight: .medium, design: .serif)).foregroundStyle(Look.ink).padding(.top, 8).padding(.bottom, 12)
            if let answer = ask.answer {
                HStack(spacing: 8) {
                    SmallButton(title: "Yes", prominent: true) { answer("yes"); ui.ask = nil }
                    SmallButton(title: "Yes, for this task") { answer("yes, for this task"); ui.ask = nil }
                    SmallButton(title: "Always") { answer("yes, always"); ui.ask = nil }
                    SmallButton(title: "No") { answer("no"); ui.ask = nil }
                    SmallButton(title: "Never", danger: true) { answer("no, never"); ui.ask = nil }
                }
                Text("Always and Never become rules in Approvals. Or just say it.").font(Look.small).foregroundStyle(Look.muted).padding(.top, 6)
            } else {
                Text("Say yes or no; “for this task”, “always” and “never” are kept.").font(Look.small).foregroundStyle(Look.muted)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Look.warn.opacity(0.5)))
    }
}

// One thing Wingsuit prepared overnight: nothing happens until "Do it".
struct MorningCard: View {
    let card: Knowledge.Card
    @EnvironmentObject var ui: AppUI
    @State private var showDraft = false
    var body: some View {
        Card(padding: 14) {
            HStack(alignment: .firstTextBaseline) {
                Pill(text: card.kind, color: card.kind == "reply" ? Look.accent : card.kind == "reminder" ? Look.warn : Look.ok)
                Text(card.title).font(Look.label).foregroundStyle(Look.ink)
                Spacer()
            }
            Text(card.detail).font(Look.body).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            if let d = card.draft {
                if showDraft {
                    Text(d).font(Look.body).foregroundStyle(Look.ink).textSelection(.enabled).padding(10).background(Look.faint).clipShape(RoundedRectangle(cornerRadius: 8)).padding(.top, 6)
                }
            }
            HStack(spacing: 8) {
                SmallButton(title: card.kind == "reply" ? "Draft it" : "Do it", prominent: true) { Knowledge.shared.setStatus(card.id, "done"); ui.onCard(card); ui.knowledgeVersion += 1 }
                if card.draft != nil { SmallButton(title: showDraft ? "Hide draft" : "Show draft") { showDraft.toggle() } }
                SmallButton(title: "Skip") { Knowledge.shared.setStatus(card.id, "dismissed"); ui.knowledgeVersion += 1 }
            }.padding(.top, 8)
        }
    }
}

// MARK: - Activity

struct ActivityView: View {
    enum Tab: String, CaseIterable { case tasks = "Tasks", receipts = "Receipts", timeline = "Timeline" }
    @State private var tab: Tab = .tasks
    @State private var query = ""
    @State private var tasks: [Ledger.TaskRecord] = []
    @State private var receipts: [Ledger.Receipt] = []
    @State private var events: [Memory.Event] = []
    @State private var open: Set<String> = []
    private static let when: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "EEE d MMM · HH:mm"; return f }()

    var body: some View {
        Page(title: "Activity", subtitle: "Everything stays on this Mac.") {
            HStack(spacing: 10) {
                Picker("", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().tint(Look.accent).frame(width: 260)
                Spacer()
                TextField("Search memory", text: $query).textFieldStyle(.roundedBorder).frame(width: 220).onSubmit(load)
            }
            switch tab {
            case .tasks:
                if tasks.isEmpty { Text("No tasks recorded yet.").font(Look.body).foregroundStyle(Look.muted) }
                ForEach(tasks, id: \.id) { t in
                    Card(padding: 14) {
                        Button { if open.contains(t.id) { open.remove(t.id) } else { open.insert(t.id) } } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(t.goal).font(Look.label).foregroundStyle(Look.ink).lineLimit(2)
                                Spacer()
                                Pill(text: t.status, color: t.status == "done" ? Look.ok : t.status == "failed" ? Look.bad : Look.warn)
                                Text(Self.when.string(from: t.started)).font(Look.small).foregroundStyle(Look.muted)
                            }
                        }.buttonStyle(.plain)
                        if open.contains(t.id) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(t.steps.enumerated()), id: \.offset) { _, s in Text(s).font(Look.mono).foregroundStyle(Look.muted) }
                                if !t.outcome.isEmpty { Text(t.outcome).font(Look.body).foregroundStyle(Look.ink).padding(.top, 4) }
                            }.padding(.top, 10)
                        }
                    }
                }
            case .receipts:
                if receipts.isEmpty { Text("Wingsuit hasn't booked or paid for anything.").font(Look.body).foregroundStyle(Look.muted) }
                ForEach(receipts, id: \.id) { r in
                    Card(padding: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.what).font(Look.label).foregroundStyle(Look.ink)
                                Text("\(r.vendor)\(r.reference.isEmpty ? "" : " · ref \(r.reference)")\(r.notes.isEmpty ? "" : " · \(r.notes)")").font(Look.small).foregroundStyle(Look.muted)
                            }
                            Spacer()
                            Text(r.amount).font(Look.number(20)).foregroundStyle(Look.ink)
                            Text(Self.when.string(from: r.when)).font(Look.small).foregroundStyle(Look.muted)
                        }
                    }
                }
            case .timeline:
                if events.isEmpty { Text("Nothing in memory for that.").font(Look.body).foregroundStyle(Look.muted) }
                Card(padding: 0) {
                    ForEach(Array(events.enumerated()), id: \.offset) { i, e in
                        HStack(alignment: .top, spacing: 12) {
                            Text(Self.when.string(from: e.at)).font(Look.mono).foregroundStyle(Look.muted).frame(width: 130, alignment: .leading)
                            Pill(text: label(e.kind), color: e.kind == "heard" ? Look.accent : e.kind == "tool" ? Look.warn : Look.muted).frame(width: 84, alignment: .leading)
                            Text(e.text).font(Look.body).foregroundStyle(Look.ink).textSelection(.enabled)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        if i < events.count - 1 { Hairline() }
                    }
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: tab) { _ in load() }
    }

    private func label(_ k: String) -> String {
        ["heard": "You", "said": "Wingsuit", "tool": "Did", "receipt": "Receipt", "screen": "On screen", "note": "Note", "ask": "Asked", "call": "Call"][k] ?? k
    }

    private func load() {
        tasks = Ledger.shared.allTasks().reversed()
        receipts = Ledger.shared.receipts().reversed()
        let (from, to) = Memory.period(query.isEmpty ? "today" : "")
        events = query.isEmpty ? Memory.shared.recent(from: from, to: to, limit: 200) : Memory.shared.search(query, from: from, to: to, limit: 100)
    }
}

// MARK: - Approvals

struct ApprovalsView: View {
    @State private var autonomy = Policy.autonomy
    @State private var asks: [Memory.Event] = []
    @State private var rules = Rules.all
    @State private var newRule = ""
    @State private var newKind: Rule.Kind = .allow
    private static let when: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE d MMM HH:mm"; return f }()

    var body: some View {
        Page(title: "Approvals", subtitle: "What Wingsuit asks before doing. Paying, deleting and filling a secret are always asked, whatever you pick.") {
            Text("Rules").font(Look.label).foregroundStyle(Look.ink).padding(.top, 4)
            Text("Standing answers in your words. Say “always”, “never” or “for this task” when Wingsuit asks, tell it a rule in conversation, or add one here. Never beats always ask, which beats allow.").font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(Rule.Kind.allCases, id: \.self) { kind in
                let list = rules.filter { $0.kind == kind }
                if !list.isEmpty {
                    Text(kind.title).font(Look.small.weight(.medium)).foregroundStyle(kind == .deny ? Look.bad : Look.muted).padding(.top, 2)
                    Card(padding: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, r in
                            HStack(spacing: 12) {
                                Text(r.text).font(Look.body).foregroundStyle(Look.ink)
                                Spacer()
                                SmallButton(title: "Remove") { Rules.remove(r.id); rules = Rules.all }
                            }.padding(.horizontal, 14).padding(.vertical, 8)
                            if i < list.count - 1 { Hairline() }
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Picker("", selection: $newKind) { ForEach(Rule.Kind.allCases, id: \.self) { Text($0.title) } }.pickerStyle(.menu).labelsHidden().frame(width: 190)
                TextField("e.g. Send messages in Slack", text: $newRule).textFieldStyle(.roundedBorder).onSubmit(addRule)
                SmallButton(title: "Add", prominent: true) { addRule() }
            }
            Text("Before asking").font(Look.label).foregroundStyle(Look.ink).padding(.top, 10)
            Card(padding: 0) {
                ForEach(Array(Autonomy.allCases.enumerated()), id: \.offset) { i, a in
                    Button { autonomy = a; Policy.autonomy = a } label: {
                        HStack(spacing: 12) {
                            Image(systemName: autonomy == a ? "largecircle.fill.circle" : "circle").foregroundStyle(autonomy == a ? Look.accent : Look.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.title.components(separatedBy: ":").first ?? a.rawValue).font(Look.label).foregroundStyle(Look.ink)
                                Text(a.title.components(separatedBy: ": ").last ?? "").font(Look.small).foregroundStyle(Look.muted)
                            }
                            Spacer()
                        }
                        .padding(14).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if i < Autonomy.allCases.count - 1 { Hairline() }
                }
            }
            Text("Recent questions").font(Look.label).foregroundStyle(Look.ink).padding(.top, 10)
            if asks.isEmpty { Text("Wingsuit hasn't had to ask yet.").font(Look.body).foregroundStyle(Look.muted) }
            Card(padding: 0) {
                ForEach(Array(asks.enumerated()), id: \.offset) { i, e in
                    HStack(alignment: .top, spacing: 12) {
                        Text(Self.when.string(from: e.at)).font(Look.mono).foregroundStyle(Look.muted).frame(width: 120, alignment: .leading)
                        Text(e.text).font(Look.body).foregroundStyle(Look.ink)
                    }.padding(.horizontal, 14).padding(.vertical, 8)
                    if i < asks.count - 1 { Hairline() }
                }
            }
        }
        .onAppear { asks = Memory.shared.recent(from: Date().addingTimeInterval(-14 * 86400), to: Date(), limit: 50, kinds: ["ask"]); rules = Rules.all }
    }

    private func addRule() {
        let t = newRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Rules.add(newKind, t)
        newRule = ""
        rules = Rules.all
    }
}

// MARK: - Phone

struct PhoneView: View {
    var body: some View {
        Page(title: "Phone", subtitle: "An iPhone app is in the works.") {
            Card { Text("It will let you talk to Wingsuit, approve what it asks and see what it's doing from your phone.").font(Look.body).foregroundStyle(Look.ink) }
        }
    }
}

// MARK: - Routines

struct RoutinesView: View {
    @State private var routines = Routines.shared.all
    @State private var running = Routines.shared.running
    @State private var open: Set<UUID> = []
    private let tick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        Page(title: "Routines", subtitle: "Work Wingsuit does on a schedule. Ask for one in conversation: “every weekday at nine, read me my calendar and new mail”.") {
            if routines.isEmpty {
                Card {
                    Text("No routines yet.").font(Look.label).foregroundStyle(Look.ink)
                    Text("Say something like “every morning at 8, summarise my inbox” or “check the deploy page every 30 minutes and tell me if it goes red”. Routines run on this Mac while it's awake, pause while you're away for hours, and each run is kept under Activity.").font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                }
            }
            Card(padding: 0) {
                ForEach(Array(routines.enumerated()), id: \.element.id) { i, r in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            Switch(on: Binding(get: { r.enabled }, set: { Routines.shared.setEnabled(r.id, $0); reload() }))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title).font(Look.label).foregroundStyle(r.enabled ? Look.ink : Look.muted)
                                Text("\(r.schedule.text)\(r.enabled ? " · next \(Routines.describe(r.nextRun))" : " · paused")\(r.lastRun.map { " · last \(Routines.describe($0))" } ?? "")")
                                    .font(Look.small).foregroundStyle(Look.muted)
                            }
                            Spacer()
                            if running == r.id { Pill(text: "Running", color: Look.accent) }
                            SmallButton(title: open.contains(r.id) ? "Hide" : "Details") { if open.contains(r.id) { open.remove(r.id) } else { open.insert(r.id) } }
                            SmallButton(title: "Run now") { _ = Routines.shared.runNow(r.id); reload() }
                            SmallButton(title: "Remove", danger: true) { Routines.shared.remove(r.id); reload() }
                        }
                        if open.contains(r.id) {
                            Text(r.prompt).font(Look.body).foregroundStyle(Look.ink).textSelection(.enabled).padding(.leading, 50)
                            if let last = r.lastResult {
                                Text("Last result").font(Look.small.weight(.medium)).foregroundStyle(Look.muted).padding(.leading, 50).padding(.top, 2)
                                Text(last).font(Look.body).foregroundStyle(Look.muted).textSelection(.enabled).padding(.leading, 50)
                            }
                        }
                    }.padding(.horizontal, 14).padding(.vertical, 10)
                    if i < routines.count - 1 { Hairline() }
                }
            }
        }
        .onAppear(perform: reload)
        .onReceive(tick) { _ in reload() }
    }

    private func reload() { routines = Routines.shared.all; running = Routines.shared.running }
}

// MARK: - Apps

struct AppsView: View {
    @State private var mode = AppPolicy.mode
    @State private var allowed = AppPolicy.allowed
    @State private var denied = AppPolicy.denied

    var body: some View {
        Page(title: "Apps", subtitle: "Wingsuit works inside Mac apps through Accessibility, in the background. You approve each app once.") {
            Card(padding: 0) {
                modeRow(.background, "Work in the background", "Buttons, fields and menus are driven without touching your mouse. Wingsuit asks before taking over the screen.")
                Hairline()
                modeRow(.full, "Full control", "Wingsuit takes over the mouse and keyboard when it needs to, without asking each time.")
            }
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Close anything sensitive before approving an app: Wingsuit can read what's in its windows.").font(Look.small).foregroundStyle(Look.muted)
                    Text("Each app has a tier: Read (look only), Click (press buttons, no typing) or Full. Browsers and finance apps start at Read, terminals and code editors at Click, everything else Full. Wingsuit asks once before going past an app's tier.").font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
                }.padding(14)
            }
            Text("Approved").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            if allowed.isEmpty { Text("None yet. Wingsuit asks the first time it works in an app.").font(Look.body).foregroundStyle(Look.muted) }
            appList(allowed, blocked: false)
            Text("Blocked").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            if denied.isEmpty { Text("None. Blocked apps are refused without a question.").font(Look.body).foregroundStyle(Look.muted) }
            appList(denied, blocked: true)
            HStack(spacing: 8) {
                SmallButton(title: "Block an app…") { block() }
                SmallButton(title: "Forget all approvals", danger: true) { AppPolicy.forgetAll(); reload() }
            }.padding(.top, 6)
        }
    }

    private func modeRow(_ m: AppControlMode, _ title: String, _ detail: String) -> some View {
        Button { mode = m; AppPolicy.mode = m } label: {
            HStack(spacing: 12) {
                Image(systemName: mode == m ? "largecircle.fill.circle" : "circle").foregroundStyle(mode == m ? Look.accent : Look.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Look.label).foregroundStyle(Look.ink)
                    Text(detail).font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }.padding(14).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func appList(_ apps: [String: String], blocked: Bool) -> some View {
        if !apps.isEmpty {
            Card(padding: 0) {
                let rows = apps.sorted { $0.value < $1.value }
                ForEach(Array(rows.enumerated()), id: \.offset) { i, pair in
                    HStack(spacing: 12) {
                        Image(nsImage: icon(pair.key)).resizable().frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pair.value).font(Look.label).foregroundStyle(Look.ink)
                            if !blocked { Text(AppTiers.tier(id: pair.key, name: pair.value).detail).font(Look.small).foregroundStyle(Look.muted) }
                        }
                        Spacer()
                        if !blocked {
                            Picker("", selection: Binding(get: { AppTiers.tier(id: pair.key, name: pair.value).rawValue },
                                                          set: { AppTiers.set(pair.key, AppTier(rawValue: $0) ?? .full); reload() })) {
                                ForEach(AppTier.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                            }.pickerStyle(.segmented).labelsHidden().frame(width: 170)
                        }
                        SmallButton(title: blocked ? "Unblock" : "Ask again") { AppPolicy.forget(pair.key); AppTiers.reset(pair.key); reload() }
                    }.padding(.horizontal, 14).padding(.vertical, 8)
                    if i < rows.count - 1 { Hairline() }
                }
            }
        }
    }

    private func icon(_ bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    private func block() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose an app Wingsuit must never work in"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        AppPolicy.block(id, name: Apps.shared.displayName(url))
        reload()
    }

    private func reload() { allowed = AppPolicy.allowed; denied = AppPolicy.denied }
}

// MARK: - Memory

// The overnight knowledge run: which sources, when, and what it produced.
struct KnowledgeCard: View {
    @EnvironmentObject var ui: AppUI
    @State private var on = Knowledge.enabled
    @State private var sources = Knowledge.sources
    @State private var hour = Knowledge.hour
    @State private var local = LocalModel.preferred
    @State private var fullDisk = Knowledge.fullDiskAccess
    @State private var styleBusy = false
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        Text("What Wingsuit learns overnight").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
        Text("Each night Wingsuit reads the sources you turn on, writes what it learnt as Markdown files you can open and edit, and prepares cards for the morning. What it reads may be sent to the model you chose. Nothing runs until you say yes to a card.").font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
        Card(padding: 0) {
            Row(title: "Learn overnight", detail: Knowledge.shared.summaryLine()) { Switch(on: $on) }.padding(.horizontal, 14)
                .onChange(of: on) { v in Knowledge.enabled = v }
            Hairline()
            Row(title: "Runs at", detail: "If the Mac is asleep then, it runs first thing after it wakes. Wingsuit can't wake a sleeping Mac; a wake schedule in System Settings › Energy can.") {
                Picker("", selection: $hour) { ForEach([1, 2, 3, 4, 5, 6, 7], id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }.labelsHidden().frame(width: 90)
                    .onChange(of: hour) { v in Knowledge.hour = v }
            }.padding(.horizontal, 14)
            Hairline()
            ForEach(Knowledge.Source.allCases, id: \.self) { s in
                Row(title: s.title, detail: s.detail + (Knowledge.shared.updated(s).map { " · updated \(Knowledge.when.string(from: $0))" } ?? "")) {
                    HStack(spacing: 8) {
                        if Knowledge.shared.read(s) != nil { SmallButton(title: "Open") { NSWorkspace.shared.open(s.file) } }
                        if s.needsFullDisk && !fullDisk { SmallButton(title: "Grant access") { Knowledge.openFullDiskSettings() } }
                        Switch(on: Binding(get: { sources.contains(s) }, set: { v in if v { sources.insert(s) } else { sources.remove(s) }; Knowledge.sources = sources }))
                    }
                }.padding(.horizontal, 14)
                Hairline()
            }
            Row(title: "Use the on-device model", detail: LocalModel.status + " On, the nightly digests never leave this Mac; off, Claude reads each night's new items.") { Switch(on: $local) }.padding(.horizontal, 14)
                .onChange(of: local) { v in LocalModel.preferred = v }
            Hairline()
            Row(title: "How you write", detail: Knowledge.shared.style().isEmpty ? "Not studied yet. Wingsuit reads your sent mail and texts and keeps a short guide to your voice, used whenever it drafts for you." : "Studied \(Knowledge.shared.styleAge.map { Int($0 / 86400) } ?? 0) days ago. Used whenever Wingsuit drafts an email or text for you.") {
                HStack(spacing: 8) {
                    if !Knowledge.shared.style().isEmpty { SmallButton(title: "Open") { NSWorkspace.shared.open(Knowledge.styleURL) } }
                    SmallButton(title: styleBusy ? "Studying…" : "Study now") { styleBusy = true; Task { @MainActor in _ = await Knowledge.shared.learnStyle(); styleBusy = false; ui.knowledgeVersion += 1 } }
                }
            }.padding(.horizontal, 14)
            Hairline()
            Row(title: Knowledge.shared.running ? (Knowledge.shared.progress.isEmpty ? "Running…" : Knowledge.shared.progress) : "Run now", detail: Knowledge.shared.lastReport.isEmpty ? "Reads the sources above straight away." : Knowledge.shared.lastReport) {
                HStack(spacing: 8) {
                    SmallButton(title: "Open folder") { NSWorkspace.shared.activateFileViewerSelecting([Knowledge.dir]) }
                    SmallButton(title: "Run now", prominent: true) { Task { @MainActor in _ = await Knowledge.shared.run(); ui.knowledgeVersion += 1 } }
                }
            }.padding(.horizontal, 14)
        }
        .onReceive(tick) { _ in fullDisk = Knowledge.fullDiskAccess }
    }
}

struct MemoryView: View {
    @State private var on = Memory.enabled
    @State private var trail = Memory.keepsTrail
    @State private var lines: [String] = []
    @State private var draft = ""
    @State private var stats = ""
    @State private var importText = ""
    @State private var importing = false
    @State private var importResult = ""
    static let importPrompt = "List everything you remember about me: who I am, where I live, my work, my people, my preferences and habits, and any recurring plans. One fact per line, plain text, no commentary."

    private func runImport() {
        let text = importText
        guard text.count > 20, !importing else { return }
        importing = true
        Task { @MainActor in
            let n = await Memory.shared.importProfile(text)
            importing = false
            importResult = n == 0 ? "Nothing new found." : "Added \(n) facts."
            if n > 0 { importText = "" }
            load()
        }
    }

    var body: some View {
        Page(title: "Memory", subtitle: "What Wingsuit knows about you, kept in a file on this Mac. The short profile goes to the model you chose with each request, so it can be useful; the rest only when you ask about the past.") {
            Card(padding: 0) {
                Row(title: "Keep memory", detail: "Record what you say to Wingsuit and what it does, so it can recall it later.") { Switch(on: $on) }.padding(.horizontal, 14)
                    .onChange(of: on) { v in Memory.enabled = v }
                Hairline()
                Row(title: "Remember where I've been", detail: "Also note the app, window title and web page in front, through the day. Stays on this Mac until you ask about it.") { Switch(on: $trail) }.padding(.horizontal, 14)
                    .onChange(of: trail) { v in Memory.keepsTrail = v }
                Hairline()
                Row(title: "Timeline", detail: stats) {
                    HStack(spacing: 8) {
                        SmallButton(title: "Forget today", danger: true) { Memory.shared.deleteSince(Calendar.current.startOfDay(for: Date())); load() }
                        SmallButton(title: "Open folder") { NSWorkspace.shared.activateFileViewerSelecting([Memory.url]) }
                    }
                }.padding(.horizontal, 14)
            }
            KnowledgeCard()
            Text("Bring memory from another assistant").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            Card {
                Text("Ask ChatGPT, Claude or Gemini this, then paste its answer below. Wingsuit keeps the lasting facts and skips anything sensitive.").font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 10) {
                    Text(Self.importPrompt).font(Look.mono).foregroundStyle(Look.ink).textSelection(.enabled).padding(10).background(Look.faint).clipShape(RoundedRectangle(cornerRadius: 8))
                    SmallButton(title: "Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Self.importPrompt, forType: .string) }
                }
                TextEditor(text: $importText).font(Look.body).frame(height: 90).padding(6).background(Look.faint).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Look.line))
                HStack(spacing: 10) {
                    SmallButton(title: importing ? "Importing…" : "Import", prominent: true) { runImport() }
                    if !importResult.isEmpty { Text(importResult).font(Look.small).foregroundStyle(Look.muted) }
                }
            }
            Text("About you").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            Text("One fact per line. Wingsuit adds to this after sessions and when you say “remember…”. Edit or remove anything.").font(Look.small).foregroundStyle(Look.muted)
            Card(padding: 0) {
                if lines.isEmpty { Text("Nothing yet.").font(Look.body).foregroundStyle(Look.muted).padding(14) }
                ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                    HStack {
                        Text(l.trimmingCharacters(in: CharacterSet(charactersIn: "- "))).font(Look.body).foregroundStyle(Look.ink).textSelection(.enabled)
                        Spacer()
                        Button { lines.remove(at: i); save() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Look.muted) }.buttonStyle(.plain)
                    }.padding(.horizontal, 14).padding(.vertical, 8)
                    if i < lines.count - 1 { Hairline() }
                }
                Hairline()
                HStack {
                    TextField("Add a fact, e.g. “prefers window seats”", text: $draft).textFieldStyle(.plain).font(Look.body).onSubmit(add)
                    SmallButton(title: "Add", prominent: true) { add() }
                }.padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        lines = Memory.shared.profile().split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let n = Memory.shared.count()
        let size = (try? FileManager.default.attributesOfItem(atPath: Memory.url.path)[.size] as? Int) ?? 0
        stats = "\(n) entries · \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"
    }
    private func add() {
        let t = draft.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        _ = Memory.shared.remember(t)
        draft = ""
        load()
    }
    private func save() { Memory.shared.writeProfileLines(lines) }
}

// MARK: - Voice

struct VoiceView: View {
    @EnvironmentObject var ui: AppUI
    @ObservedObject private var george = George.shared
    @State private var voiceId = Voices.shown
    @State private var wake = UserDefaults.standard.bool(forKey: "wakeWordOn")
    @State private var conversing = UserDefaults.standard.object(forKey: "conversing") as? Bool ?? true
    @State private var onlyMe = UserDefaults.standard.object(forKey: "onlyMe") as? Bool ?? true
    @State private var engine = Sidecar.enabled
    @State private var cloud = UserDefaults.standard.object(forKey: "cloudEars") as? Bool ?? true
    @State private var processing = UserDefaults.standard.object(forKey: "voiceProcessing") as? Bool ?? true
    @State private var claudeOnly = UserDefaults.standard.bool(forKey: "claudeOnly")
    @State private var replies = Replies.mode

    var body: some View {
        Page(title: "Voice", subtitle: "How you reach Wingsuit and how it sounds.") {
            Card(padding: 0) {
                Row(title: "Talk", detail: "Hold ⌃⌥Space to talk, tap it for hands-free, or click the orb.") { Pill(text: "⌃⌥Space", color: Look.ink) }.padding(.horizontal, 14)
                Hairline()
                Row(title: "“Hey Wilco”", detail: "Wake word, experimental.") { Switch(on: $wake) }.padding(.horizontal, 14)
                    .onChange(of: wake) { v in UserDefaults.standard.set(v, forKey: "wakeWordOn"); ui.onSettingChanged("wakeWord") }
                Hairline()
                Row(title: "Continue the conversation", detail: "A few seconds of follow-ups after each answer, no wake word needed.") { Switch(on: $conversing) }.padding(.horizontal, 14)
                    .onChange(of: conversing) { v in UserDefaults.standard.set(v, forKey: "conversing"); ui.onSettingChanged("conversing") }
                Hairline()
                Row(title: "Answer only my voice", detail: "Wingsuit learns your voice in the first session and ignores other people.") { Switch(on: $onlyMe) }.padding(.horizontal, 14)
                    .onChange(of: onlyMe) { v in UserDefaults.standard.set(v, forKey: "onlyMe"); ui.onSettingChanged("onlyMe") }
                Hairline()
                Row(title: "Spoken replies", detail: "Quiet does simple things with a soft tick, and still speaks answers, problems and questions.") {
                    Picker("", selection: $replies) { ForEach(Replies.Mode.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.menu).labelsHidden().frame(width: 150)
                }.padding(.horizontal, 14)
                    .onChange(of: replies) { v in Replies.mode = v; ui.onSettingChanged("voiceReplies") }
                Hairline()
                Row(title: "Instant commands", detail: "“Open Safari”, “next tab” and learnt shortcuts run without the model.") { Switch(on: Binding(get: { !claudeOnly }, set: { claudeOnly = !$0 })) }.padding(.horizontal, 14)
                    .onChange(of: claudeOnly) { v in UserDefaults.standard.set(v, forKey: "claudeOnly"); ui.onSettingChanged("claudeOnly") }
            }
            Text("Wingsuit's voice").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            Card { GeorgeRow() }.onChange(of: george.ready) { _, _ in voiceId = Voices.shown }
            Card(padding: 0) {
                ForEach(Array(VOICES.enumerated()), id: \.offset) { i, v in
                    HStack(spacing: 12) {
                        Image(systemName: voiceId == v.id ? "largecircle.fill.circle" : "circle").foregroundStyle(voiceId == v.id ? Look.accent : Look.muted)
                            .onTapGesture { voiceId = v.id; UserDefaults.standard.set(v.id, forKey: "voiceId"); ui.onSettingChanged("voice") }
                        Text(v.name).font(Look.body).foregroundStyle(Look.ink)
                        Spacer()
                        SmallButton(title: "Preview") { ui.onPreviewVoice(v.id) }
                    }.padding(.horizontal, 14).padding(.vertical, 7)
                    if i < VOICES.count - 1 { Hairline() }
                }
                if !VOICES.contains(where: { $0.id == voiceId }), let name = UserDefaults.standard.string(forKey: "voiceName") {
                    Hairline()
                    HStack(spacing: 12) {
                        Image(systemName: "largecircle.fill.circle").foregroundStyle(Look.accent)
                        Text("\(name) · included in your ElevenLabs plan").font(Look.body).foregroundStyle(Look.ink)
                        Spacer()
                        SmallButton(title: "Preview") { ui.onPreviewVoice(voiceId) }
                    }.padding(.horizontal, 14).padding(.vertical, 7)
                }
                if Voices.macIsBasic, !george.ready {
                    Hairline()
                    Row(title: "Better Mac voice, free", detail: "This Mac only has Apple's basic voices. In Accessibility, open Read & Speak, then System Voice, then Manage Voices, and download one marked Premium or Enhanced. Wingsuit uses it by itself.") {
                        SmallButton(title: "Open Accessibility") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension")!) }
                    }.padding(.horizontal, 14)
                }
            }
            Text("Engine").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            Card(padding: 0) {
                Row(title: "Pipecat voice engine", detail: "Turn-taking, barge-in and speaker recognition. Changing this restarts Wingsuit.") { Switch(on: $engine) }.padding(.horizontal, 14)
                    .onChange(of: engine) { v in if v != Sidecar.enabled { Sidecar.enabled = v; ui.onRestart() } }
                Hairline()
                Row(title: "Cloud recognition", detail: "ElevenLabs Scribe for the built-in engine, only while you talk to Wingsuit.") { Switch(on: $cloud) }.padding(.horizontal, 14)
                    .onChange(of: cloud) { v in UserDefaults.standard.set(v, forKey: "cloudEars"); ui.onSettingChanged("cloud") }
                Hairline()
                Row(title: "Voice processing", detail: "Noise suppression and echo cancelling. Off is better at a distance.") { Switch(on: $processing) }.padding(.horizontal, 14)
                    .onChange(of: processing) { v in UserDefaults.standard.set(v, forKey: "voiceProcessing"); ui.onSettingChanged("voiceProcessing") }
                Hairline()
                Row(title: "Devices", detail: "\(AudioDevices.inputName()) → \(AudioDevices.outputName())\(Sidecar.outputIsHeadset() ? " (headset: echo guards relaxed)" : "")") {
                    SmallButton(title: "Mic mode…") { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
                }.padding(.horizontal, 14)
            }
        }
    }
}

@MainActor
enum AudioDevices {
    static func inputName() -> String { AVCaptureDevice.default(for: .audio)?.localizedName ?? "No microphone" }
    static func outputName() -> String { Sidecar.outputDeviceName() ?? "Speakers" }
}

// MARK: - Secrets

struct SecretsView: View {
    @State private var names = Vault.names()
    @State private var name = ""
    @State private var value = ""

    var body: some View {
        Page(title: "Secrets", subtitle: "Passwords and card numbers Wingsuit can fill without ever seeing them. They live in your keychain; Wingsuit asks before filling one.") {
            Card(padding: 0) {
                if names.isEmpty { Text("None saved yet.").font(Look.body).foregroundStyle(Look.muted).padding(14) }
                ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                    HStack {
                        Image(systemName: "key.fill").foregroundStyle(Look.muted).font(.system(size: 11))
                        Text(n).font(Look.label).foregroundStyle(Look.ink)
                        Text("••••••••").font(Look.small).foregroundStyle(Look.muted)
                        Spacer()
                        SmallButton(title: "Remove", danger: true) { Vault.delete(n); names = Vault.names() }
                    }.padding(.horizontal, 14).padding(.vertical, 8)
                    if i < names.count - 1 { Hairline() }
                }
            }
            Text("Add one").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            Card {
                HStack(spacing: 10) {
                    TextField("Name you'd say, e.g. GitHub password", text: $name).textFieldStyle(.roundedBorder)
                    SecureField("Value", text: $value).textFieldStyle(.roundedBorder)
                    SmallButton(title: "Save", prominent: true) {
                        let n = name.trimmingCharacters(in: .whitespaces)
                        guard !n.isEmpty, !value.isEmpty else { return }
                        if Vault.set(n, value) { name = ""; value = ""; names = Vault.names() }
                    }
                }
            }
        }
    }
}

// MARK: - Notifications

// Updates by text while the user is away, and replies by text back in.
struct PulseCard: View {
    @EnvironmentObject var ui: AppUI
    @State private var on = Pulse.enabled
    @State private var handle = Pulse.handle
    @State private var invite = Pulse.invitations
    @State private var from = Pulse.quietFrom
    @State private var to = Pulse.quietTo
    @State private var fullDisk = Knowledge.fullDiskAccess
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        Text("Wherever you are").font(Look.label).foregroundStyle(Look.ink)
        Text("Wingsuit texts you when you're away from the Mac: when it starts something slow, needs a yes, finishes, or has a summary. One message per thing, batched so a busy hour is one text. Reply in words and it carries on. Say “never update me about Slack” to make a rule.").font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
        Card(padding: 0) {
            Row(title: "Keep me posted by iMessage", detail: Pulse.shared.status.isEmpty ? "To your own number, so it reaches your phone and watch with nothing to install." : Pulse.shared.status) { Switch(on: $on) }.padding(.horizontal, 14)
                .onChange(of: on) { v in Pulse.enabled = v }
            Hairline()
            Row(title: "Your iMessage", detail: "The number or email your iMessage uses. Wingsuit texts this, and reads what you text back.") {
                TextField("+44 7… or you@icloud.com", text: $handle).textFieldStyle(.roundedBorder).frame(width: 220).onSubmit { Pulse.handle = handle }
                    .onChange(of: handle) { v in Pulse.handle = v }
            }.padding(.horizontal, 14)
            Hairline()
            Row(title: "Read my replies", detail: fullDisk ? "On. Texts you send back are read from Messages." : "Needs Full Disk Access, so Wingsuit can read what you text back.") {
                if !fullDisk { SmallButton(title: "Grant access") { Knowledge.openFullDiskSettings() } }
            }.padding(.horizontal, 14)
            Hairline()
            Row(title: "Invite me", detail: "Now and then while you're away, if cards or things needing attention are waiting: “Anything you want me to look at?” At most every four hours.") { Switch(on: $invite) }.padding(.horizontal, 14)
                .onChange(of: invite) { v in Pulse.invitations = v }
            Hairline()
            Row(title: "Quiet hours", detail: "No texts between these, except a question about something you just asked for.") {
                HStack(spacing: 6) {
                    Picker("", selection: $from) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }.labelsHidden().frame(width: 84).onChange(of: from) { v in Pulse.quietFrom = v }
                    Text("to").font(Look.small).foregroundStyle(Look.muted)
                    Picker("", selection: $to) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }.labelsHidden().frame(width: 84).onChange(of: to) { v in Pulse.quietTo = v }
                }
            }.padding(.horizontal, 14)
            Hairline()
            Row(title: "Test", detail: "Sends “Wingsuit here. This is what my updates look like.” to your iMessage.") {
                SmallButton(title: "Send a test", prominent: true) { Pulse.handle = handle; Pulse.shared.send("Wingsuit here. This is what my updates look like."); ui.knowledgeVersion += 1 }
            }.padding(.horizontal, 14)
        }
        .onReceive(tick) { _ in fullDisk = Knowledge.fullDiskAccess }
    }
}

struct NotificationsView: View {
    @State private var done = Notify.done
    @State private var needsYou = Notify.needsYou
    @State private var sound = Notify.sound
    @State private var awake = Notify.keepAwake

    var body: some View {
        Page(title: "Notifications", subtitle: "For when you've walked away from the Mac.") {
            PulseCard()
            Text("On this Mac").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            Card(padding: 0) {
                Row(title: "When Wingsuit finishes", detail: "A notification after a task that took a while.") { Switch(on: $done) }.padding(.horizontal, 14)
                    .onChange(of: done) { v in Notify.done = v; if v { Notify.request() } }
                Hairline()
                Row(title: "When Wingsuit needs you", detail: "A question waited for more than a few seconds.") { Switch(on: $needsYou) }.padding(.horizontal, 14)
                    .onChange(of: needsYou) { v in Notify.needsYou = v; if v { Notify.request() } }
                Hairline()
                Row(title: "Notification sound") { Switch(on: $sound) }.padding(.horizontal, 14)
                    .onChange(of: sound) { v in Notify.sound = v }
                Hairline()
                Row(title: "Keep the Mac awake while Wingsuit works", detail: "So a long task isn't cut off by sleep.") { Switch(on: $awake) }.padding(.horizontal, 14)
                    .onChange(of: awake) { v in Notify.keepAwake = v }
            }
            SmallButton(title: "Send a test notification") { Notify.request(); Notify.post("Wingsuit", "Notifications are working.") }
        }
    }
}

// MARK: - Permissions

struct PermissionsView: View {
    @State private var rows: [Permissions.RowInfo] = []
    @State private var timer: Timer?

    var body: some View {
        Page(title: "Permissions", subtitle: "What macOS lets Wingsuit do. Granting one that was off restarts Wingsuit so it takes effect.") {
            Card(padding: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                    HStack(spacing: 12) {
                        Dot(color: r.granted ? Look.ok : Look.bad)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).font(Look.label).foregroundStyle(Look.ink)
                            Text(r.why).font(Look.small).foregroundStyle(Look.muted)
                        }
                        Spacer()
                        if !r.granted { SmallButton(title: "Grant", prominent: true) { r.grant() } }
                    }.padding(.horizontal, 14).padding(.vertical, 9)
                    if i < rows.count - 1 { Hairline() }
                }
            }
            HStack(spacing: 8) {
                SmallButton(title: "Reset Accessibility & grant again") { Permissions.shared.resetAccessibilityGrant() }
                SmallButton(title: "Restart Wingsuit") { Permissions.shared.restart() }
            }
        }
        .onAppear {
            rows = Permissions.shared.status()
            timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in MainActor.assumeIsolated { rows = Permissions.shared.status() } }
        }
        .onDisappear { timer?.invalidate() }
    }
}

// MARK: - Usage

struct UsageView: View {
    @State private var days: [(String, [String: Int])] = []
    @State private var today: (heard: Int, said: Int, tools: Int, receipts: Int) = (0, 0, 0, 0)
    private static let f: NumberFormatter = { let n = NumberFormatter(); n.numberStyle = .decimal; return n }()
    private func n(_ v: Int) -> String { Self.f.string(from: NSNumber(value: v)) ?? "\(v)" }

    var body: some View {
        Page(title: "Usage", subtitle: "Counts, not estimates. Claude tokens come from both engines; speech characters from the voice engine.") {
            HStack(spacing: 12) {
                stat("Requests today", today.heard)
                stat("Replies", today.said)
                stat("Actions", today.tools)
                stat("Receipts", today.receipts)
            }
            Text("Claude and speech, by day").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            if days.isEmpty { Text("No usage recorded yet.").font(Look.body).foregroundStyle(Look.muted) }
            Card(padding: 0) {
                HStack {
                    Text("Day").frame(width: 110, alignment: .leading)
                    Text("Input").frame(width: 90, alignment: .trailing)
                    Text("Cached").frame(width: 90, alignment: .trailing)
                    Text("Output").frame(width: 90, alignment: .trailing)
                    Text("Speech chars").frame(width: 110, alignment: .trailing)
                }.font(Look.small.weight(.medium)).foregroundStyle(Look.muted).padding(.horizontal, 14).padding(.vertical, 8)
                ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                    Hairline()
                    HStack {
                        Text(d.0).frame(width: 110, alignment: .leading).foregroundStyle(Look.ink)
                        Text(n(d.1["in"] ?? 0)).frame(width: 90, alignment: .trailing)
                        Text(n(d.1["cache"] ?? 0)).frame(width: 90, alignment: .trailing)
                        Text(n(d.1["out"] ?? 0)).frame(width: 90, alignment: .trailing)
                        Text(n(d.1["tts"] ?? 0)).frame(width: 110, alignment: .trailing)
                    }.font(Look.mono).foregroundStyle(Look.muted).padding(.horizontal, 14).padding(.vertical, 7)
                }
            }
        }
        .onAppear {
            days = Usage.days()
            let (from, to) = Memory.period("today")
            let ev = Memory.shared.recent(from: from, to: to, limit: 5000, kinds: ["heard", "said", "tool", "receipt"])
            today = (ev.filter { $0.kind == "heard" }.count, ev.filter { $0.kind == "said" }.count, ev.filter { $0.kind == "tool" }.count, ev.filter { $0.kind == "receipt" }.count)
        }
    }

    private func stat(_ title: String, _ value: Int) -> some View {
        Card(padding: 14) {
            Text(n(value)).font(Look.number(30)).foregroundStyle(Look.ink)
            Text(title).font(Look.small).foregroundStyle(Look.muted)
        }
    }
}

// MARK: - General

struct GeneralView: View {
    @EnvironmentObject var ui: AppUI
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var debug = UserDefaults.standard.bool(forKey: "debug")
    @State private var showOrb = UserDefaults.standard.object(forKey: "showOrb") as? Bool ?? true
    @State private var dockIcon = AppWindow.dockIcon
    @State private var flies = Flight.on
    @State private var ownPointer = Hand.preferred
    @State private var wingCursor = WingCursor.on
    @State private var wingShow = WingCursor.show
    @State private var agents = Agents.on
    @State private var copied = false
    private var version: String { (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0") }

    var body: some View {
        Page(title: "General", subtitle: "Wingsuit \(version) · built for this Mac.") {
            Card(padding: 0) {
                Row(title: "Open at login") { Switch(on: $login) }.padding(.horizontal, 14)
                    .onChange(of: login) { v in
                        do { if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { log("login item: \(error)") }
                        login = SMAppService.mainApp.status == .enabled
                    }
                Hairline()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Character").font(Look.body).foregroundStyle(Look.ink)
                    LookPicker(size: 44)
                }.padding(14)
                Hairline()
                Row(title: "Show on screen", detail: "The floating character and caption bubble.") { Switch(on: $showOrb) }.padding(.horizontal, 14)
                    .onChange(of: showOrb) { v in UserDefaults.standard.set(v, forKey: "showOrb"); ui.onSettingChanged("showOrb") }
                Hairline()
                Row(title: "Fly to what he's pressing", detail: "When you can see the app he's working in.") { Switch(on: $flies) }.padding(.horizontal, 14)
                    .onChange(of: flies) { v in UserDefaults.standard.set(v, forKey: "flies") }
                Hairline()
                Row(title: "Show in Dock", detail: "Off, Wingsuit lives in the menu bar only; the Dock icon returns while this window is open.") { Switch(on: $dockIcon) }.padding(.horizontal, 14)
                    .onChange(of: dockIcon) { v in UserDefaults.standard.set(v, forKey: "dockIcon"); AppWindow.shared.applyDockPolicy() }
                Hairline()
                Row(title: "Own pointer", detail: "A click in an app that isn't in front waits for your hands to pause, borrows the mouse for a blink, then puts your cursor and front app back; a ghost pointer shows where. Off, Wingsuit brings the app forward and keeps it there.") { Switch(on: $ownPointer) }.padding(.horizontal, 14)
                    .onChange(of: ownPointer) { v in Hand.preferred = v }
                Hairline()
                Row(title: "Wingsuit on the pointer", detail: "Your pointer transforms and grows wings while Wingsuit has the mouse, and folds back when it's yours again.") { Switch(on: $wingCursor) }.padding(.horizontal, 14)
                    .onChange(of: wingCursor) { v in WingCursor.on = v }
                if wingCursor {
                    Hairline()
                    Row(title: "Full transformation", detail: "The pointer opens up large before the first click of a job, which takes about a second. Off, the wings just pop out and Wilco starts at once.") { Switch(on: $wingShow) }.padding(.horizontal, 14)
                        .onChange(of: wingShow) { v in WingCursor.show = v }
                }
                Hairline()
                Row(title: "Let other AI tools ask Wilco", detail: "Claude Code, Codex, Cursor and others on this Mac can give Wilco jobs, and read what he finds in your apps and browser. You're asked before anything is sent, paid or deleted.") {
                    HStack(spacing: 8) {
                        if agents { SmallButton(title: copied ? "Copied" : "Copy for Claude Code") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Agents.command, forType: .string); copied = true } }
                        Switch(on: $agents)
                    }
                }.padding(.horizontal, 14)
                    .onChange(of: agents) { v in Agents.on = v; ui.onSettingChanged("agentsMayAsk") }
                Hairline()
                Row(title: "Debug log", detail: "Records what Wingsuit hears. Takes effect after a restart.") { Switch(on: $debug) }.padding(.horizontal, 14)
                    .onChange(of: debug) { v in UserDefaults.standard.set(v, forKey: "debug") }
                Hairline()
                Row(title: "Files", detail: "Logs in ~/Library/Logs, data in ~/Library/Application Support/Wingsuit.") {
                    HStack(spacing: 8) {
                        SmallButton(title: "Open log") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Wingsuit.log")) }
                        SmallButton(title: "Data folder") { NSWorkspace.shared.open(Memory.url.deletingLastPathComponent()) }
                    }
                }.padding(.horizontal, 14)
            }
            HStack(spacing: 8) {
                SmallButton(title: "Welcome screen") { Welcome.shared.show() }
                SmallButton(title: "Watch the demo") { ui.onDemo {} }
                SmallButton(title: "Restart Wingsuit") { ui.onRestart() }
                SmallButton(title: "Quit Wingsuit", danger: true) { NSApp.terminate(nil) }
            }
        }
    }
}
