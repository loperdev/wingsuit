import AppKit
import SwiftUI

// The first minute: which model, which look, which permissions. Every step can be skipped, and so
// can the whole thing; it all lives in Settings afterwards.
@MainActor
final class Welcome: NSObject, NSWindowDelegate {
    static let shared = Welcome()
    private var window: NSWindow?
    var onDone: () -> Void = {}

    func show(step: Int = 0) {
        window?.orderOut(nil)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = true
        w.delegate = self
        w.contentView = NSHostingView(rootView: WelcomeView(step: step, finish: { [weak self] in self?.finish() }).environmentObject(AppUI.shared))
        w.center()
        window = w
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func finish() { window?.close() }

    // Closing it any way counts as done: it never nags twice.
    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        UserDefaults.standard.set(true, forKey: "welcomed")
        onDone()
        onDone = {}
        DispatchQueue.main.async { AppWindow.shared.applyDockPolicy() }
    }
    func snapshot(to path: String) {
        guard let v = window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

struct WelcomeView: View {
    @EnvironmentObject var ui: AppUI
    @State var step: Int
    let finish: () -> Void
    private let last = 4

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 6) { ForEach(0...last, id: \.self) { i in Capsule().fill(i <= step ? Look.accent : Look.line).frame(width: i == step ? 22 : 8, height: 6) } }
                Spacer()
                if step < last { Button("Skip setup", action: finish).buttonStyle(.plain).font(Look.small).foregroundStyle(Look.muted) }
            }.padding(.horizontal, 30).padding(.top, 40)
            Group {
                switch step {
                case 0: hello
                case 1: page("Choose who does the thinking", "Use your own key, or a model running on this Mac. The key stays in your keychain.") { ModelPicker() }
                case 2: page("Choose a companion", "Wilco in any colour, or nobody at all. You can change this whenever you like.") { LookPicker(size: 82) }
                case 3: page("Let Wingsuit see and press", "macOS asks for each of these. Wingsuit still asks you before working in a new app.") { PermissionList() }
                default: ready
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if step > 0 { SmallButton(title: "Back") { step -= 1 } }
                Spacer()
                if (1..<last).contains(step) { SmallButton(title: "Skip this") { step += 1 } }
                Button { if step == last { finish() } else { step += 1 } } label: {
                    Text(step == 0 ? "Get started" : step == last ? "Done" : "Continue").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 20).padding(.vertical, 9).background(Look.accent).clipShape(Capsule())
                }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 30).padding(.bottom, 26)
        }
        .frame(width: 620, height: 560).background(Look.paper).animation(.easeOut(duration: 0.18), value: step)
    }

    private func page<C: View>(_ title: String, _ line: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 26, weight: .medium, design: .serif)).foregroundStyle(Look.ink)
            Text(line).font(Look.body).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
            content().padding(.top, 12)
            Spacer(minLength: 0)
        }.padding(.horizontal, 30).padding(.top, 26).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hello: some View {
        VStack(spacing: 12) {
            Mascot(look: "", size: 190)
            Text("Hello. I'm Wilco.").font(.system(size: 34, weight: .medium, design: .serif)).foregroundStyle(Look.ink)
            Text("Say what you want done and it happens: in your apps, on the web, anywhere on this Mac. I ask before I send, pay or delete anything. “Wilco” is pilot for “will do”, so that's what I'll say.")
                .font(.system(size: 15)).foregroundStyle(Look.muted).multilineTextAlignment(.center).frame(width: 420)
            Link("Wingsuit by Fyltre", destination: URL(string: "https://www.fyltre.ai")!).font(Look.small).foregroundStyle(Look.muted).padding(.top, 4)
        }
    }

    private var ready: some View {
        VStack(spacing: 14) {
            Text("Try one of these").font(.system(size: 30, weight: .medium, design: .serif)).foregroundStyle(Look.ink)
            Text("Hold ⌃⌥Space, talk, and let go.").font(.system(size: 15)).foregroundStyle(Look.muted)
            VStack(spacing: 8) {
                ForEach(["Open Safari", "Put this window on the left", "Draft an email to Sam saying I'm running late"], id: \.self) { t in
                    Text("“\(t)”").font(.system(size: 15, design: .serif)).foregroundStyle(Look.ink).padding(.horizontal, 18).padding(.vertical, 10).frame(width: 400).background(Look.faint).clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }.padding(.vertical, 6)
            GeorgeRow().padding(12).frame(width: 440).background(RoundedRectangle(cornerRadius: 12).fill(Look.card))
            SmallButton(title: "Or watch a demo first. No key needed") {
                // The microphone question waits until the demo is over.
                let then = Welcome.shared.onDone
                Welcome.shared.onDone = {}
                finish()
                ui.onDemo(then)
            }
            Text("Press Esc twice to stop everything.").font(Look.small).foregroundStyle(Look.muted)
        }
    }
}

// The knitted body with a still face, for pictures of Wilco outside the live character.
struct Mascot: View {
    let look: String
    let size: CGFloat
    static func image(_ look: String) -> NSImage? {
        let url = look.isEmpty ? Bundle.main.url(forResource: "mascot", withExtension: "png") : Bundle.main.resourceURL?.appendingPathComponent("looks/\(look).png")
        return url.flatMap { NSImage(contentsOf: $0) }
    }
    var body: some View {
        ZStack {
            if let i = Mascot.image(look) { Image(nsImage: i).resizable().interpolation(.high) }
            ForEach([429.0, 595.0], id: \.self) { x in
                Circle().fill(Color.black).frame(width: size * 0.043).overlay(Circle().fill(.white).frame(width: size * 0.013).offset(x: -size * 0.007, y: -size * 0.008)).position(x: size * x / 1024, y: size * 435 / 1024)
            }
            Path { p in p.move(to: CGPoint(x: size * 0.484, y: size * 0.437)); p.addQuadCurve(to: CGPoint(x: size * 0.516, y: size * 0.437), control: CGPoint(x: size * 0.5, y: size * 0.455)) }
                .stroke(Color(red: 0.2, green: 0.08, blue: 0.1), style: StrokeStyle(lineWidth: max(1, size * 0.008), lineCap: .round))
        }.frame(width: size, height: size)
    }
}

struct LookPicker: View {
    let size: CGFloat
    @EnvironmentObject var ui: AppUI
    @AppStorage("look") private var look = ""
    static let all = [("", "Original"), ("baby-blue", "Baby blue"), ("cobalt", "Cobalt"), ("teal", "Teal"), ("mint", "Mint"), ("forest-green", "Forest"), ("lavender", "Lavender"), ("plum", "Plum"), ("pastel-pink", "Pink"), ("red", "Red"), ("none", "No character")]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
            ForEach(Self.all, id: \.0) { id, name in
                Button { look = id; ui.onSettingChanged("look") } label: {
                    VStack(spacing: 2) {
                        if id == "none" { Image(systemName: "eye.slash").font(.system(size: size * 0.3, weight: .light)).foregroundStyle(Look.muted).frame(width: size, height: size) } else { Mascot(look: id, size: size) }
                        Text(name).font(.system(size: 10.5)).foregroundStyle(look == id ? Look.ink : Look.muted).lineLimit(1)
                    }.padding(.vertical, 6).frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 12).fill(look == id ? Look.faint : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(look == id ? Look.accent : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(name)
            }
        }
    }
}

struct ModelPicker: View {
    @EnvironmentObject var ui: AppUI
    @State private var chosen = LLM.provider.name
    @State private var key = ""
    @State private var model = UserDefaults.standard.string(forKey: "strongModel") ?? ""
    @State private var base = UserDefaults.standard.string(forKey: "baseURL") ?? ""
    @State private var result: String?
    @State private var good = false
    @State private var busy = false
    private var p: LLM.Provider { LLM.all.first { $0.name == chosen } ?? LLM.all[0] }
    private var local: Bool { p.keyName.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(LLM.all, id: \.name) { q in
                    Button { chosen = q.name; key = ""; model = ""; base = ""; result = nil } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(q.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Look.ink)
                            Text(q.keyName.isEmpty ? "On this Mac, no key" : q.name == "openrouter" ? "One key, most models" : q.name == "custom" ? "OpenAI-style address" : "Your own key").font(.system(size: 11)).foregroundStyle(Look.muted)
                        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12).fill(chosen == q.name ? Look.faint : Look.card))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(chosen == q.name ? Look.accent : Look.line, lineWidth: chosen == q.name ? 1.5 : 1)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if !local { SecureField(envValue(p.keyName) == nil ? "Paste your \(p.title) key" : "A key is saved. Paste a new one to replace it.", text: $key).textFieldStyle(.roundedBorder) }
            if chosen == "custom" { TextField("Address, such as https://example.com/v1", text: $base).textFieldStyle(.roundedBorder) }
            TextField(p.strong.isEmpty ? "Model name" : "Model: \(p.strong)", text: $model).textFieldStyle(.roundedBorder)
            HStack(spacing: 10) {
                SmallButton(title: busy ? "Checking…" : "Save and check", prominent: true) { save() }.disabled(busy)
                if let result { Text(result).font(Look.small).foregroundStyle(good ? Look.ok : Look.bad).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(chosen, forKey: "provider")
        for k in ["strongModel", "fastModel"] { if model.isEmpty { d.removeObject(forKey: k) } else { d.set(model, forKey: k) } }
        if base.isEmpty { d.removeObject(forKey: "baseURL") } else { d.set(base, forKey: "baseURL") }
        if !key.isEmpty { Keys.set(p.keyName, key); key = "" }
        LLM.reload()
        busy = true; result = nil
        Task {
            let why = await LLM.test()
            busy = false; good = why == nil
            result = why ?? "It works. \(LLM.provider.strong) is ready."
            if good { ui.onSettingChanged("model") }
        }
    }
}

struct ModelsView: View {
    @State private var eleven = ""
    @State private var saved = envValue("ELEVENLABS_API_KEY") != nil
    @State private var fresh = false
    @State private var checking = false
    @State private var said: String?
    @EnvironmentObject var ui: AppUI
    private func saveVoice() {
        guard !eleven.isEmpty else { return }
        saved = Keys.set("ELEVENLABS_API_KEY", eleven)
        eleven = ""; checking = true; said = nil; fresh = false
        Task {
            let r = await Voices.settle()
            checking = false; said = r.said; fresh = r.ok
            if r.ok { ui.onSettingChanged("voice") }
        }
    }
    var body: some View {
        Page(title: "Models", subtitle: "Who does the thinking, and whose voice you hear. Keys stay in your keychain.") {
            Card { ModelPicker() }
            Text("Voice").font(Look.label).foregroundStyle(Look.ink).padding(.top, 6)
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    GeorgeRow()
                    Hairline()
                    Text("Wingsuit works without any of this, in this Mac's own voice. George sounds much better and is free. ElevenLabs is quicker and lets you interrupt, with your own key.").font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
                    HStack { SecureField(saved ? "A key is saved. Paste a new one to replace it." : "ElevenLabs key (optional)", text: $eleven).textFieldStyle(.roundedBorder); SmallButton(title: checking ? "Checking…" : "Save and check") { saveVoice() }.disabled(checking) }
                    if let said { Text(said).font(Look.small).foregroundStyle(fresh ? Look.ok : Look.bad).fixedSize(horizontal: false, vertical: true) }
                    if fresh { HStack { Text(Sidecar.uv == nil && Sidecar.bundled == nil ? "To interrupt it mid-sentence too, run: brew install uv" : "Restart to talk with the full voice engine.").font(Look.small).foregroundStyle(Look.muted); Spacer(); SmallButton(title: "Restart Wingsuit", prominent: true) { ui.onRestart() } } }
                }
            }
        }
    }
}

struct PermissionList: View {
    @State private var rows = Permissions.shared.status()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 8) {
            ForEach(rows.filter { ["Microphone", "Speech Recognition", "Accessibility", "Screen Recording"].contains($0.name) }, id: \.name) { r in
                HStack(spacing: 12) {
                    Image(systemName: r.granted ? "checkmark.circle.fill" : "circle").foregroundStyle(r.granted ? Look.ok : Look.muted).font(.system(size: 18))
                    VStack(alignment: .leading, spacing: 2) { Text(r.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Look.ink); Text(r.why).font(.system(size: 11.5)).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true) }
                    Spacer(minLength: 8)
                    if !r.granted { SmallButton(title: "Allow", prominent: true) { r.grant() } }
                }.padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Look.card)).overlay(RoundedRectangle(cornerRadius: 12).stroke(Look.line))
            }
        }.onReceive(tick) { _ in rows = Permissions.shared.status() }
    }
}
