import AppKit
import AVFoundation
import CoreAudio

// The Pipecat voice engine (sidecar.py): hearing, turn-taking, Claude and speech run there.
// This side streams the microphone to it, plays what comes back, runs the tools it asks for, and
// keeps the Mac's own echo cancellation in the loop (the mic stays in Listener's engine).
@MainActor
final class Sidecar: NSObject, URLSessionWebSocketDelegate {
    // Reached from the audio thread (feed) and from Listener's recognisers, so not actor-bound.
    nonisolated(unsafe) static let shared = Sidecar()
    static let port = 47842
    nonisolated static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "sidecar") as? Bool ?? usable }
        set { UserDefaults.standard.set(newValue, forKey: "sidecar") }
    }

    // On by itself once there's a voice key and something to run it with.
    nonisolated static let usable = envValue("ELEVENLABS_API_KEY") != nil && (bundled != nil || uv != nil)
    nonisolated static var uv: String? {
        ["/opt/homebrew/bin/uv", "/usr/local/bin/uv", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/uv").path]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated override init() { super.init() }
    // Run with uv when no runtime is bundled: from a checkout if one is named, else from inside the app.
    static let dir = ProcessInfo.processInfo.environment["WINGSUIT_VOICE_DIR"].map { URL(fileURLWithPath: $0) } ?? (Bundle.main.resourceURL ?? URL(fileURLWithPath: ".")).appendingPathComponent("sidecar")
    static let configURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/sidecar.json")
    static let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Wingsuit-sidecar.log")

    var onTranscript: (String, Bool) -> Void = { _, _ in }
    var onBot: (String) -> Void = { _ in }
    var onState: (String) -> Void = { _ in }
    var onIdle: () -> Void = {}
    var onConnected: (Bool) -> Void = { _ in }
    // The sidecar gave up on a tool call (the user cut in): stop any work it started.
    var onCancel: () -> Void = {}
    // Instant handling: given the user's words, either nil (let the model have it) or a runner
    // that does the thing and returns what to say. Set by the app.
    var instant: (String) -> (() async -> String)? = { _ in nil }
    // Something was done without a word: the app's tick and nod.
    // A job for the hands; set by the app to Brain.job.
    var job: (String, String) async -> (String, Bool) = { _, _ in ("Not available.", true) }
    var onQuiet: (String) -> Void = { _ in }
    // A turn finished: the words, the tools that ran, and the reply, for learning shortcuts.
    var onTurnDone: (String, [(String, [String: Any])], String) -> Void = { _, _, _ in }
    // Runs one of Wingsuit's tools; set by the app to Brain.execute.
    var execute: (String, [String: Any]) async -> (String, Bool) = { _, _ in ("Not available.", true) }
    // Runs one computer-toolset action; set by the app to Brain.executeComputer.
    var executeComputer: (String, [String: Any]) async -> (text: String?, image: String?, isError: Bool) = { _, _ in ("Not available.", nil, true) }
    // The members of Anthropic's computer toolset, which arrive as ordinary tool calls.
    static let computerMembers: Set<String> = ["screenshot", "zoom", "left_click", "right_click", "middle_click", "double_click", "triple_click", "left_click_drag", "left_mouse_down", "left_mouse_up", "mouse_move", "type", "key", "hold_key", "scroll", "wait", "cursor_position"]
    var context: () -> String = { "" }

    private(set) var connected = false
    private(set) var sessionOpen = false
    // Read on the audio thread: whether mic audio should be forwarded right now.
    nonisolated(unsafe) private(set) var streaming = false
    // While a test file is being injected the live mic stays out, or the two would interleave.
    nonisolated(unsafe) private var injecting = false
    // The phone's microphone is the session's ears while it's held: the Mac's own mic stays quiet.
    nonisolated(unsafe) var phoneMic = false
    let player = PCMPlayer()

    private var process: Process?
    private var socket: URLSessionWebSocketTask?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
    private var retry: DispatchWorkItem?
    private var stopping = false

    // While the pop-up is up, what the user says is its answer, not a new request.
    var onAnswer: (String) -> Void = { _ in }
    func asking(_ on: Bool) { send(["type": "asking", "on": on]) }

    // A tool that needs a spoken yes records its question here; the user's next words answer it.
    var pendingAsk: (question: String, at: Date)?
    // The last yes, and the question it answered: it never covers a different one.
    var approved: (question: String, at: Date)?
    private var lastQuestion = ""

    // Does a yes to one question answer another? The same step in other words, yes; another app,
    // or something sent, paid or deleted that wasn't in the first question, no.
    nonisolated static func covers(_ yes: String, _ new: String) -> Bool {
        if yes == new { return true }
        if new.hasPrefix("Can I work in") { return false }
        let filler: Set<String> = ["can", "from", "now", "work", "need", "take", "over", "screen", "moment", "shall", "should", "want", "this", "that", "with", "your", "you", "the", "and", "for", "okay", "like", "would", "may", "app", "into", "there"]
        func key(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !filler.contains($0) }) }
        // Borrowing the mouse is part of working in an app the user just said yes to.
        if new.contains("take over the screen") { return yes.hasPrefix("Can I work in") || yes.contains("take over the screen") }
        // Being let into an app is never a yes to what happens there.
        if yes.hasPrefix("Can I work in") { return false }
        let a = key(yes), b = key(new)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return Double(a.intersection(b).count) / Double(min(a.count, b.count)) >= 0.5
    }
    // When Wingsuit last asked the user something out loud, and what they said after it.
    private(set) var lastQuestionAt = Date.distantPast
    var onDetail: (String) -> Void = { _ in }
    // A yes the user gave to Wingsuit's own spoken question moments ago, if any.
    func recentYes(to question: String) -> String? {
        guard Date().timeIntervalSince(lastQuestionAt) < 30, Sidecar.covers(lastQuestion, question), let said = userSaid(after: lastQuestionAt), isYes(said) else { return nil }
        lastQuestionAt = .distantPast
        return said
    }
    private var transcripts: [(at: Date, text: String)] = []
    func userSaid(after date: Date) -> String? { transcripts.first { $0.at > date }?.text }

    // MARK: Lifecycle

    func start(config: [String: Any]) {
        stopping = false
        do {
            try FileManager.default.createDirectory(at: Sidecar.configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]).write(to: Sidecar.configURL)
        } catch {
            log("sidecar: couldn't write config: \(error)")
            return
        }
        launch()
        connect()
    }

    func stop() {
        stopping = true
        retry?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        process?.terminate()
        process = nil
        streaming = false
        sessionOpen = false
        connected = false
    }

    // The runtime bundled inside Wingsuit.app (Contents/Resources/sidecar) when the build included it.
    nonisolated static var bundled: (python: String, script: String)? {
        guard let res = Bundle.main.resourceURL?.appendingPathComponent("sidecar") else { return nil }
        let python = res.appendingPathComponent("runtime/bin/python3.12").path
        let script = res.appendingPathComponent("sidecar.py").path
        return FileManager.default.isExecutableFile(atPath: python) && FileManager.default.fileExists(atPath: script) ? (python, script) : nil
    }

    // What the voice engine can't start without, in words for the user; nil when it has everything.
    nonisolated static var missing: String? {
        if envValue("ELEVENLABS_API_KEY") == nil { return "The voice engine needs an ElevenLabs key. Add it in Wingsuit's settings, or turn the voice engine off." }
        if LLM.key == nil { return "I need your \(LLM.provider.title) key first. Add it in Wingsuit's settings." }
        return nil
    }
    private var toldMissing = false

    private func launch() {
        // Without its keys the engine quits at once, so wait for them rather than start it over and over.
        if let why = Sidecar.missing {
            if !toldMissing { log("sidecar: waiting. \(why)"); toldMissing = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.stopping, self.process == nil else { return }
                self.launch()
            }
            return
        }
        toldMissing = false
        let uv = Sidecar.uv
        let bundled = Sidecar.bundled
        guard bundled != nil || uv != nil else {
            log("sidecar: no bundled runtime and uv not installed")
            return
        }
        // A sidecar left behind by an earlier Wingsuit (force-quit, crash) would hold the port.
        let stale = Process()
        stale.executableURL = URL(fileURLWithPath: "/bin/sh")
        stale.arguments = ["-c", "lsof -ti tcp:\(Sidecar.port) -sTCP:LISTEN | xargs kill 2>/dev/null; true"]
        try? stale.run()
        stale.waitUntilExit()
        let p = Process()
        let common = ["--config", Sidecar.configURL.path, "--port", String(Sidecar.port), "--parent", String(ProcessInfo.processInfo.processIdentifier)] + (DEBUG ? ["--verbose"] : [])
        if let bundled {
            p.executableURL = URL(fileURLWithPath: bundled.python)
            p.arguments = [bundled.script] + common
            log("sidecar: using bundled runtime")
        } else {
            p.executableURL = URL(fileURLWithPath: uv!)
            p.currentDirectoryURL = Sidecar.dir
            p.arguments = ["run", "--frozen", "--quiet", "python", "sidecar.py"] + common
        }
        var env = ProcessInfo.processInfo.environment
        // Never inside the app bundle: writing there breaks its signature, and the permissions with it.
        env["UV_PROJECT_ENVIRONMENT"] = Sidecar.configURL.deletingLastPathComponent().appendingPathComponent("voice-env").path
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        for key in [LLM.provider.keyName, "ELEVENLABS_API_KEY"] where !key.isEmpty { if let v = envValue(key) { env[key] = v } }
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        if !FileManager.default.fileExists(atPath: Sidecar.logURL.path) { FileManager.default.createFile(atPath: Sidecar.logURL.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: Sidecar.logURL) {
            h.seekToEndOfFile()
            p.standardOutput = h
            p.standardError = h
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard let self else { return }
                log("sidecar: exited (\(proc.terminationStatus))")
                self.process = nil
                self.connected = false
                if !self.stopping {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                        guard let self, !self.stopping, self.process == nil else { return }
                        self.launch()
                    }
                }
            }
        }
        do {
            try p.run()
            process = p
            log("sidecar: started (pid \(p.processIdentifier))")
        } catch {
            log("sidecar: couldn't start: \(error)")
        }
    }

    private func connect() {
        guard !stopping else { return }
        let task = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(Sidecar.port)")!)
        socket = task
        task.resume()
        receive(task)
    }

    private func scheduleReconnect() {
        guard !stopping else { return }
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        Task { @MainActor in
            guard webSocketTask === self.socket else { return }
            self.connected = true
            log("sidecar: connected")
            self.send(["type": "audio_rate", "rate": 16000])
            self.audioDeviceChanged()
            self.onConnected(true)
            self.sendMute()
        }
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        Task { @MainActor in self.dropped(webSocketTask) }
    }

    private func dropped(_ task: URLSessionWebSocketTask) {
        guard task === socket else { return }
        socket = nil
        if connected {
            log("sidecar: disconnected")
            onConnected(false)
        }
        connected = false
        streaming = false
        sessionOpen = false
        player.stop()
        scheduleReconnect()
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, task === self.socket else { return }
                switch result {
                case .success(.data(let d)):
                    self.player.play(d)
                    self.receive(task)
                case .success(.string(let s)):
                    if let obj = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] { self.handle(obj) }
                    self.receive(task)
                case .failure:
                    self.dropped(task)
                @unknown default:
                    self.receive(task)
                }
            }
        }
    }

    // MARK: Messages

    func send(_ msg: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: msg), let s = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(s)) { _ in }
    }

    // Called on the audio thread with 16 kHz mono samples.
    nonisolated func feed(_ samples: UnsafeBufferPointer<Int16>) {
        guard streaming, !injecting, !phoneMic, let base = samples.baseAddress else { return }
        let data = Data(bytes: base, count: samples.count * 2)
        Task { @MainActor in
            guard self.streaming, let socket = self.socket else { return }
            socket.send(.data(data)) { _ in }
        }
    }

    private func handle(_ msg: [String: Any]) {
        switch msg["type"] as? String {
        case "transcript":
            let text = msg["text"] as? String ?? ""
            let final = msg["final"] as? Bool ?? false
            if final {
                transcripts.append((Date(), text))
                if transcripts.count > 20 { transcripts.removeFirst() }
                log("sidecar heard: \(text)")
            }
            onTranscript(text, final)
        case "bot":
            let text = msg["text"] as? String ?? ""
            log("sidecar says: \(text)")
            if text.trimmingCharacters(in: .whitespaces).hasSuffix("?") { lastQuestionAt = Date(); lastQuestion = text }
            onBot(text)
        case "detail":
            onDetail(msg["text"] as? String ?? "")
        case "other":
            log("sidecar: someone else (\(msg["score"] ?? "")): \(msg["text"] ?? "")")
            onDetail("(someone else) \(msg["text"] as? String ?? "")")
        case "voice":
            log("sidecar: voice \(msg["status"] ?? "")")
            onDetail("I've learnt your voice; I'll only answer you now.")
        case "state":
            onState(msg["value"] as? String ?? "")
        case "interrupt":
            if player.isPlaying { log("sidecar: interrupted while speaking") }
            player.stop()
        case "idle":
            // An idle that lands just after the hotkey was pressed loses: the user is about to talk.
            if sessionOpen, Date().timeIntervalSince(lastOpenAt) > 1.5 {
                log("sidecar: session idle, closed")
                sessionOpen = false
                streaming = false
                send(["type": "session", "open": false])
                onIdle()
            }
        case "context?":
            send(["type": "context", "text": context()])
        case "usage":
            Usage.add(input: msg["prompt"] as? Int ?? 0, output: msg["completion"] as? Int ?? 0, cacheRead: msg["cache_read"] as? Int ?? 0, ttsChars: msg["tts_chars"] as? Int ?? 0)
        case "answer":
            onAnswer(msg["text"] as? String ?? "")
        case "tool_cancel":
            onCancel()
        case "final?":
            let id = msg["id"] as? Int ?? 0
            let text = msg["text"] as? String ?? ""
            if let run = instant(text) {
                send(["type": "final", "id": id, "handled": true])
                log("instant: \(text)")
                Task { [weak self] in
                    let reply = await run()
                    // A job's own words (an answer, a problem, a question) start with "say:".
                    let words = reply.hasPrefix("say:") ? String(reply.dropFirst(4)) : nil
                    let quiet = words == nil && Replies.quiet && !failedReply(reply)
                    if quiet { self?.onQuiet(reply) }
                    self?.send(["type": "final_reply", "id": id, "reply": words ?? reply, "quiet": quiet])
                }
            } else {
                send(["type": "final", "id": id, "handled": false])
            }
        case "turn_done":
            let tools = (msg["tools"] as? [[String: Any]] ?? []).map { ($0["name"] as? String ?? "", $0["input"] as? [String: Any] ?? [:]) }
            onTurnDone(msg["text"] as? String ?? "", tools, msg["reply"] as? String ?? "")
        case "tool_call":
            let id = msg["id"] as? String ?? ""
            let name = msg["name"] as? String ?? ""
            let input = msg["input"] as? [String: Any] ?? [:]
            Task { [weak self] in
                guard let self else { return }
                if Sidecar.computerMembers.contains(name) {
                    let r = await self.executeComputer(name, input)
                    // A click that came back with the page as it is now has been checked.
                    var msg: [String: Any] = ["type": "tool_result", "id": id, "is_error": r.isError, "seen": r.text?.contains("Words on the screen") == true]
                    if let image = r.image {
                        msg["content"] = [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image]]]
                    } else {
                        msg["content"] = r.text ?? "OK"
                    }
                    self.send(msg)
                    return
                }
                if name == "screen_job" {
                    // Its report is already worded for speech, so it's said as it is.
                    let (out, isError) = await self.job(input["task"] as? String ?? "", input["app"] as? String ?? "")
                    let quiet = out.isEmpty && Replies.quiet
                    if quiet { self.onQuiet("") }
                    self.send(["type": "tool_result", "id": id, "content": out.isEmpty ? "Done." : out, "is_error": isError, "quiet": quiet, "say": quiet || isError ? "" : out.isEmpty ? "Done." : out])
                    return
                }
                let last = input["last"] as? Bool == true && Replies.silent.contains(name)
                let (out, isError) = await self.execute(name, last && Replies.quiet ? input : input.filter { $0.key != "last" })
                let quiet = last && !isError && Replies.quiet && !Replies.needsWords(out)
                if quiet { self.onQuiet("") }
                self.send(["type": "tool_result", "id": id, "content": out, "is_error": isError, "quiet": quiet])
            }
        default:
            break
        }
    }

    // MARK: Audio device

    // Headphones have no path from speaker to mic, so the echo gates can relax and voice
    // activity alone can cut Wingsuit off. Called by Listener whenever its engine (re)starts.
    func sendMute() { send(["type": "mute", "on": Replies.mode == .never]) }

    func audioDeviceChanged() {
        let headset = Sidecar.outputIsHeadset()
        log("sidecar: output is \(headset ? "a headset" : "speakers")")
        send(["type": "device", "headset": headset])
    }

    static func outputDeviceName() -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        var nAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var nSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &nAddr, 0, nil, &nSize, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    static func outputIsHeadset() -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr, device != 0 else { return false }
        var transport: UInt32 = 0
        var tAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(device, &tAddr, 0, nil, &tSize, &transport) == noErr,
           transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE { return true }
        var nAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var nSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &nAddr, 0, nil, &nSize, &name) == noErr, let n = name?.takeRetainedValue() as String? else { return false }
        let lower = n.lowercased()
        return ["airpods", "headphone", "headset", "buds", "earphone"].contains { lower.contains($0) }
    }

    // MARK: Session

    private(set) var lastOpenAt = Date.distantPast

    // mic: whether the Mac's own microphone feeds the session. A request from the phone or by
    // text opens it without, so an empty desk isn't listened to.
    func openSession(mic: Bool = true) {
        guard connected else { return }
        lastOpenAt = Date()
        if sessionOpen { if mic, !streaming { streaming = true }; return }
        log("sidecar: session open\(mic ? "" : " (Mac mic off)")")
        sessionOpen = true
        streaming = mic
        transcripts = []
        send(["type": "session", "open": true])
        send(["type": "context", "text": context()])
    }

    // Words that arrived as text (the phone page): they join the conversation as the user's turn.
    func userText(_ text: String, mic: Bool = false) {
        guard connected else { return }
        // Speaking refreshes what Claude knows of the screen; typing has to as well.
        if sessionOpen { send(["type": "context", "text": context()]) } else { openSession(mic: mic) }
        lastOpenAt = Date()
        // It counts as heard: a pending question takes it as the answer, like spoken words.
        transcripts.append((Date(), text))
        if transcripts.count > 20 { transcripts.removeFirst() }
        send(["type": "user_text", "text": text])
    }

    // 16 kHz 16-bit mono from the phone's mic, straight into the session.
    func injectPCM(_ data: Data) {
        guard connected else { return }
        if !sessionOpen { openSession(mic: false) }
        lastOpenAt = Date()
        guard sessionOpen, let socket else { return }
        socket.send(.data(data)) { _ in }
    }

    // After the phone's mic is released: a stretch of silence, so the engine hears the turn end.
    func injectSilence(_ seconds: Double) {
        guard sessionOpen, let socket else { return }
        let frame = Data(count: 640)   // 20 ms of 16 kHz 16-bit silence
        Task { @MainActor in
            for _ in 0..<Int(seconds * 50) where self.sessionOpen && self.socket === socket {
                socket.send(.data(frame)) { _ in }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }

    func closeSession() {
        guard sessionOpen else { return }
        sessionOpen = false
        streaming = false
        player.stop()
        send(["type": "session", "open": false])
    }

    // The hotkey while Wingsuit talks or thinks: stop, and listen.
    func interrupt() {
        player.stop()
        send(["type": "interrupt"])
    }

    // Debug harness: play an audio file into the session as if it came from the microphone,
    // in real time, so the whole path can be driven without a person in the room.
    func inject(_ url: URL) {
        guard sessionOpen, let socket else { return log("sidecar: inject needs an open session") }
        guard let file = try? AVAudioFile(forReading: url) else { return log("sidecar: can't read \(url.lastPathComponent)") }
        let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let whole = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return }
        do { try file.read(into: whole) } catch { return log("sidecar: inject read failed: \(error)") }
        let outCap = AVAudioFrameCount(Double(whole.frameLength) * 16000 / file.processingFormat.sampleRate + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outCap) else { return }
        var given = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return whole
        }
        guard err == nil, let pcm = out.int16ChannelData?[0] else { return log("sidecar: inject convert failed") }
        let data = Data(bytes: pcm, count: Int(out.frameLength) * 2)
        log("sidecar: injecting \(url.lastPathComponent) (\(String(format: "%.1f", Double(out.frameLength) / 16000)) s)")
        Task { @MainActor in
            self.injecting = true
            defer { self.injecting = false }
            let step = 640  // 20 ms
            var i = 0
            while i < data.count, self.streaming, self.socket === socket {
                socket.send(.data(data[i..<min(i + step, data.count)])) { _ in }
                i += step
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }
}

// Plays 24 kHz 16-bit mono PCM as it arrives, through Listener's engine: with voice processing
// on, that engine's output is the echo canceller's reference, so Wingsuit doesn't hear itself.
@MainActor
final class PCMPlayer {
    private var engine: AVAudioEngine?
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
    private var inFlight = 0
    private var generation = 0
    private(set) var level: Float = 0
    var isPlaying: Bool { inFlight > 0 }

    nonisolated init() {}

    // Listener calls this each time it builds a fresh engine (start-up, device changes).
    func use(engine: AVAudioEngine) {
        stop()
        if let old = self.engine, old.attachedNodes.contains(node) { old.detach(node) }
        self.engine = engine
        engine.attach(node)
        // A voice-processing engine only initialises its output if the mixer→output link is made
        // explicitly in the output's own format before anything else is wired to the mixer.
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: engine.outputNode.inputFormat(forBus: 0))
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func play(_ data: Data) {
        guard let engine, engine.isRunning else { return log("player: engine not running, dropping audio") }
        if !node.isPlaying {
            node.play()
            log("player: playing")
        }
        let n = data.count / 2
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return }
        buf.frameLength = AVAudioFrameCount(n)
        let dst = buf.floatChannelData![0]
        var sum: Float = 0
        data.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<n {
                let v = Float(src[i]) / 32768
                dst[i] = v
                sum += v * v
            }
        }
        let rms = sqrt(sum / Float(n))
        inFlight += 1
        let gen = generation
        node.scheduleBuffer(buf) { [weak self] in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                self.inFlight = max(0, self.inFlight - 1)
                if self.inFlight == 0 { self.level = 0 }
            }
        }
        level = min(1, rms * 4)
    }

    func stop() {
        generation += 1
        node.stop()
        node.reset()
        inFlight = 0
        level = 0
    }
}

// When Wingsuit speaks: by default not for an action the user can see happen.
@MainActor
enum Replies {
    enum Mode: String, CaseIterable { case quiet = "Quiet", always = "Always speak", never = "Never speak" }

    static var mode: Mode {
        get { UserDefaults.standard.string(forKey: "voiceReplies").flatMap(Mode.init) ?? .quiet }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "voiceReplies") }
    }

    // Away from the Mac nothing on screen reaches the user, so the outcome is said. Someone talking
    // hands-free may not have touched the mouse for a while, so a short idle doesn't count as away.
    static var quiet: Bool {
        if mode != .quiet { return mode == .never }
        return !InputGuard.screenLocked && CGDisplayIsAsleep(CGMainDisplayID()) == 0 && VoiceRegister.idleSeconds() < 900
    }

    // Tools whose effect shows on screen. Claude marks the one that finishes a request with last: true.
    static let silent: Set<String> = ["open_app", "open_url", "chrome_switch_tab", "chrome_close_tab", "media", "open_file", "press_keys", "run_applescript", "run_shell", "app_menu", "app_press", "page_click", "mail_draft", "make_slides"]

    static func needsWords(_ out: String) -> Bool {
        out.range(of: "\\bOK\\b.*\\?|need|not approved|\\bask\\b|error|fail|couldn.t|can.t|not found|no such", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func marked(_ tools: [[String: Any]]) -> [[String: Any]] {
        tools.map { t in
            guard let name = t["name"] as? String, silent.contains(name), var schema = t["input_schema"] as? [String: Any], var props = schema["properties"] as? [String: Any] else { return t }
            props["last"] = ["type": "boolean", "description": "true when this call finishes what the user asked and there is nothing to tell them"]
            schema["properties"] = props
            var t = t
            t["input_schema"] = schema
            return t
        }
    }
}
