import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers
import AVFoundation
import Speech
import WebKit
import SwiftUI

// Debug entry points: `Wingsuit --parse "text"` prints the parsed command; `Wingsuit --run "text"` also performs it.
let args = CommandLine.arguments
#if CHECKS
runChecks()
#endif
if args.count == 3, args[1] == "--parse" || args[1] == "--run" {
    let cmd = parse(args[2])
    print(cmd, Brain.directJob(args[2]).map { "· job in \($0)" } ?? (reflex(cmd) ? "· instant" : "· Claude"))
    if args[1] == "--run" {
        execute(cmd) { result in
            print(result)
            exit(0)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(10))
    }
    exit(0)
}

// `Wingsuit --covers "question answered yes" "new question"`: would that yes be taken for the new one?
if args.count == 4, args[1] == "--covers" {
    print(Sidecar.covers(args[2], args[3]) ? "covered" : "asks again")
    exit(0)
}

// `Wingsuit --george "text" out.wav` has George read something into a file.
if args.count == 4, args[1] == "--george" {
    Task { @MainActor in
        let t0 = Date()
        let d = await George.shared.wav(args[2])
        try? d?.write(to: URL(fileURLWithPath: args[3]))
        print(d.map { "\($0.count) bytes" } ?? "nothing", String(format: "(%.2fs)", Date().timeIntervalSince(t0)))
        exit(d == nil ? 1 : 0)
    }
    RunLoop.main.run()
}

// `Wingsuit --mcp` lets another AI tool ask the running app to do things (see Agents).
if args.count == 2, args[1] == "--mcp" { Agents.serve() }

// `Wingsuit --read path` prints what reading a file or folder finds.
if args.count == 3, args[1] == "--read" {
    Task { print(await Files.read(args[2]).0); exit(0) }
    RunLoop.main.run()
}

// `Wingsuit --voice` tries the chosen ElevenLabs voice and says what would be used.
if args.count >= 2, args[1] == "--voice" {
    Task { @MainActor in print(await Voices.settle().said, "· Mac voice:", Voices.mac()?.name ?? "none"); exit(0) }
    RunLoop.main.run()
}

// `Wingsuit --film script.json out.mp4` makes a film from a script.
if args.count == 4, args[1] == "--film" {
    Task { @MainActor in
        do {
            let t0 = Date(), f = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as? [String: Any] ?? [:]
            let (url, notes) = try await Film.make(f, name: f["name"] as? String ?? "film", to: URL(fileURLWithPath: args[3]))
            print(url.path, String(format: "%.0f seconds of film in %.0fs", Film.seconds(f), Date().timeIntervalSince(t0)), notes.joined(separator: " "))
            exit(0)
        } catch { print((error as? Film.Problem)?.text ?? "\(error)"); exit(1) }
    }
    RunLoop.main.run()
}

// `Wingsuit --redact "text"` shows what the context snapshot would send.
if args.count == 3, args[1] == "--redact" {
    print(redactSecrets(args[2]))
    exit(0)
}

// `Wingsuit --decide "state" "question" "a,b,c"` runs one decision-layer question.
if args.count == 5, args[1] == "--decide" {
    let sem = DispatchSemaphore(value: 0)
    Task {
        let t0 = Date()
        if let d = await Decide.shared.choice(state: args[2], question: args[3], options: args[4].split(separator: ",").map(String.init)) {
            print(d.choice, String(format: "%.2f", d.confidence), d.probabilities, String(format: "(%.2fs)", Date().timeIntervalSince(t0)))
        } else { print("no decision") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// `Wingsuit --risk shell|script "text"` prints how the safety policy classifies a command.
if args.count == 4, args[1] == "--risk" {
    let r = args[2] == "shell" ? shellRisk(args[3]) : scriptRisk(args[3])
    print(r)
    exit(0)
}

// `Wingsuit --browser method '{json}' [method '{json}' …]` starts the helper server, waits for the
// Chrome extension to connect, then runs each call and prints the result.
if args.count >= 2, args[1] == "--browser" {
    MainActor.assumeIsolated {
        Browser.shared.start()
        print("waiting for the extension on 127.0.0.1:\(Browser.port)…")
        Task { @MainActor in
            let until = Date().addingTimeInterval(90)
            while !Browser.shared.connected, Date() < until { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard Browser.shared.connected else { print("no extension connected"); exit(1) }
            print("connected")
            var rest = Array(args.dropFirst(2))
            while rest.count >= 2 {
                let method = rest.removeFirst()
                let json = rest.removeFirst()
                let params = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
                let t0 = Date()
                do {
                    let r = try await Browser.shared.call(method, params)
                    let data = try JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys])
                    print("▶ \(method) \(json) (\(String(format: "%.2fs", Date().timeIntervalSince(t0))))\n\(String(decoding: data, as: UTF8.self).prefix(3000))")
                } catch { print("▶ \(method) \(json) → ERROR \(error.localizedDescription)") }
            }
            exit(0)
        }
    }
    RunLoop.main.run()
}

// `Wingsuit --think "request" ["follow-up" …]` runs requests through the brain in one conversation.
if args.count >= 3, args[1] == "--think" {
    MainActor.assumeIsolated {
        Browser.shared.start()
        // WINGSUIT_WAIT_EXT=1: give the Chrome extension a moment to reconnect before the first request.
        if ProcessInfo.processInfo.environment["WINGSUIT_WAIT_EXT"] != nil {
            let until = Date().addingTimeInterval(20)
            while !Browser.shared.connected, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
            print(Browser.shared.connected ? "extension connected" : "extension NOT connected")
        }
        let brain = Brain()
        brain.onProgress = { print("  …", $0) }
        brain.onSentence = { print("  SPOKEN:", $0) }
        // WINGSUIT_ASK=yes makes the harness approve confirmations; the default declines them.
        brain.ask = { q in
            let a = ProcessInfo.processInfo.environment["WINGSUIT_ASK"] ?? "no"
            print("  ASK:", q, "→ answering \(a)")
            return a
        }
        var queue = Array(args.dropFirst(2))
        @MainActor func next() {
            guard !queue.isEmpty else {
                // A film carries on after the reply: wait for it, or it would be lost.
                guard Film.busy else { exit(0) }
                Task { @MainActor in while Film.busy { try? await Task.sleep(nanoseconds: 500_000_000) }; print("FILM:", Film.status); exit(0) }
                return
            }
            var text = queue.removeFirst()
            let followUp = text.hasPrefix("~")
            if followUp { text.removeFirst() }
            print(followUp ? "HEARD (follow-up):" : "YOU:", text)
            let t0 = Date()
            brain.handle(text, followUp: followUp) { reply in
                print("WILCO:", reply, String(format: "(%.1fs)", Date().timeIntervalSince(t0)))
                next()
            }
        }
        next()
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { if !Film.busy { exit(1) } }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }
    exit(1)
}

// `Wingsuit --tool name '{"json": "input"}' [name json …]` runs tools directly, one after another,
// with the app's own permissions. WINGSUIT_ASK=yes approves any question; the default declines.
// Accessibility is granted to Wingsuit as an app, not to a terminal's child process, so launch it as
// `open -n -W --env WINGSUIT_TOOL_OUT=/path Wingsuit.app --args --tool …` and read the results there.
// `--tool -` takes them one per line from stdin instead ({"name": …, "input": …}) and answers each with a line of JSON.
if args.count >= 3, args[1] == "--tool" {
    MainActor.assumeIsolated {
        let outPath = ProcessInfo.processInfo.environment["WINGSUIT_TOOL_OUT"]
        func emit(_ s: String) {
            print(s)
            guard let outPath, let h = FileHandle(forWritingAtPath: outPath) ?? (FileManager.default.createFile(atPath: outPath, contents: nil) ? FileHandle(forWritingAtPath: outPath) : nil) else { return }
            h.seekToEndOfFile()
            h.write(Data((s + "\n").utf8))
            h.closeFile()
        }
        let brain = Brain()
        brain.onProgress = { emit("  … \($0)") }
        brain.ask = { q in
            let a = ProcessInfo.processInfo.environment["WINGSUIT_ASK"] ?? "no"
            emit("  ASK: \(q) → answering \(a)")
            return a
        }
        var rest = Array(args.dropFirst(2))
        let lines = rest == ["-"]
        Task { @MainActor in
            while lines, let line = await Task.detached(operation: { readLine() }).value {
                guard let call = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], let name = call["name"] as? String else { continue }
                let input = call["input"] as? [String: Any] ?? [:]
                var out: [String: Any]
                if Sidecar.computerMembers.contains(name) {
                    let r = await brain.executeComputer(name, input)
                    out = ["text": r.text ?? "", "image": r.image ?? "", "error": r.isError]
                } else {
                    let r = await brain.execute(name, input)
                    out = ["text": r.0, "error": r.1]
                }
                if let d = try? JSONSerialization.data(withJSONObject: out), let s = String(data: d, encoding: .utf8) { print("RESULT " + s); fflush(stdout) }
            }
            while rest.count >= 2 {
                let name = rest.removeFirst()
                let json = rest.removeFirst()
                let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
                let t0 = Date()
                let (out, isError) = await brain.execute(name, input)
                emit("\(name)\(isError ? " ERROR" : "") (\(String(format: "%.1fs", Date().timeIntervalSince(t0)))): \(out)")
            }
            exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (lines ? 900 : 120)) { exit(1) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }
    exit(1)
}

enum OrbState { case idle, awake, working, paused, error }

// After Wingsuit answers, it keeps listening this long without "Hey Wilco" (if "Continue conversation"
// is on), for at most MAX_FOLLOW_UPS turns before the wake word is needed again.
let CONVERSATION: TimeInterval = 8
let MAX_FOLLOW_UPS = 3

// How a request reached Wingsuit: follow-ups may be other people talking nearby, so they are checked.
enum Source { case wake, followUp, manual }

// Debug-only log (it records speech), enabled with WINGSUIT_DEBUG=1.
let DEBUG: Bool = {
    if let env = ProcessInfo.processInfo.environment["WINGSUIT_DEBUG"] {
        UserDefaults.standard.set(env == "1", forKey: "debug")
        return env == "1"
    }
    return UserDefaults.standard.bool(forKey: "debug")
}()
private let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Wingsuit.log")
// For making demos: WINGSUIT_NO_MIC=1 never opens the microphone. Requests are typed or posted.
let NO_MIC = ProcessInfo.processInfo.environment["WINGSUIT_NO_MIC"] != nil

func log(_ s: String) {
    guard DEBUG else { return }
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
    if let h = try? FileHandle(forWritingTo: logURL) {
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        try? h.close()
    } else {
        try? line.write(to: logURL, atomically: true, encoding: .utf8)
    }
}

// MARK: - Listener

// Listens continuously with on-device recognition. Hearing "hey wilco" wakes it; the rest of the
// utterance is the command, which runs once speech pauses. Recognition tasks are recycled so a
// long-running transcript never accumulates (or re-triggers on old words).
final class Listener {
    var onState: (OrbState) -> Void = { _ in }
    var onHeard: (String) -> Void = { _ in }
    var onCommand: (String, Source) -> Void = { _, _ in }
    // Follow-ups since the last "Hey Wilco" / orb click; the chain stops at MAX_FOLLOW_UPS.
    private(set) var followUps = 0
    var onError: (String) -> Void = { _ in }
    var onFollowUpEnded: () -> Void = {}
    var onNotice: (String) -> Void = { _ in }
    var onBargeIn: () -> Void = {}
    var playbackLevel: () -> Float = { 0 }
    var expectingAnswer = false
    private var barging = false
    private var echo = ""
    // Barge-in gate: an interruption must be
    // sustained (~0.5 s, forgiving dips between words) and louder than the echo of Wingsuit's own
    // voice that is expected at the current playback level. How much playback leaks into the mic
    // is learned in the opening moments of each reply, before anyone would interrupt.
    private var recent: [(at: Date, level: Float)] = []
    private var bleedRatio: Float = 0.3
    private var learnUntil = Date.distantPast

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-GB")) ?? SFSpeechRecognizer()
    private var engine = AVAudioEngine()
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var configObserver: NSObjectProtocol?
    private var timer: Timer?
    private var segmentStart = Date()
    private var awakeAt: Date?
    private var manual = false
    private var followUp = false
    // A hands-free request the user started on purpose (tap of the hotkey, orb click): not a follow-up.
    private var direct = false
    // "Hey Wilco" is opt-in for v1; the hotkey, right ⌥ and the orb always work.
    var wakeWordOn = UserDefaults.standard.bool(forKey: "wakeWordOn")
    private var followWindow: TimeInterval = 6
    private var ignoring = false
    private var command = ""
    private var lastChange = Date()
    private(set) var running = false

    // SpeechAnalyzer (macOS 26) state. The analyzer runs continuously; "recycling" just resets the
    // transcript we assemble from its results, ignoring any results for audio from before the reset.
    private var transcriber: AnyObject?
    private var analyzerLocale: Locale?
    private var analyzer: AnyObject?
    // The previous analyzer shutting down, and a counter so a stop() during start-up wins.
    private var finishing: Task<Void, Never>?
    private var analyzerGen = 0
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var monoFormat: AVAudioFormat?
    private var convertErrors = 0
    private var target: AVAudioFormat?
    private var framesFed: Int64 = 0
    private var resetAt: Double = 0
    private var finalized = ""
    private var volatile = ""
    private var resultsTask: Task<Void, Never>?
    private let porcupine = WakeWord()
    private var wakeSkip = 0

    // Speech detection (Apple SpeechDetector): knows the user is talking even before any words
    // are recognised, so a request ends when they stop speaking, and "didn't catch that" is possible.
    private var detector: AnyObject?
    private var detectorTask: Task<Void, Never>?
    private(set) var speechNow = false
    private var lastSpeechAt = Date.distantPast
    private var heardSpeech = false
    private var retried = false
    var onDidntCatch: () -> Void = {}

    // Cloud recognition (Scribe) for requests the user started; keeps ~0.6 s of pre-roll so words
    // spoken while the connection opens aren't lost.
    private let cloud = CloudEars()
    private var cloudOwns = false
    private var preroll: [Int16] = []
    var useCloud = UserDefaults.standard.object(forKey: "cloudEars") as? Bool ?? true

    // With voice processing off, Wingsuit applies its own gain so distant speech still reaches the recognizer.
    var voiceProcessing = UserDefaults.standard.object(forKey: "voiceProcessing") as? Bool ?? true
    private var softGain: Float = 1
    private var usingAnalyzer: Bool { transcriber != nil }

    // "Hey Wilco" and the ways recognisers mishear it, plus an utterance that simply starts with "Wilco".
    private let wake = try! NSRegularExpression(pattern: "(?i)(?:\\b(?:hey|hay|hi|here|hear|ok|okay)[\\s,.!]+(?:wilco|wilko|willco|will co|will go|willow|wingsuit|wing suit)\\b|^\\s*(?:wilco|wingsuit)\\b)[\\s,.!?]*")

    func start() {
        SFSpeechRecognizer.requestAuthorization { status in
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                DispatchQueue.main.async {
                    guard status == .authorized, mic else {
                        self.onState(.error)
                        return self.onError("Wingsuit needs Microphone and Speech Recognition access in System Settings › Privacy & Security.")
                    }
                    Task { @MainActor in
                        await self.prepareAnalyzer()
                        self.begin()
                    }
                }
            }
        }
    }

    @MainActor private func prepareAnalyzer() async {
        guard transcriber == nil, SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-GB")) else {
            if transcriber == nil { log("SpeechAnalyzer unavailable; using SFSpeechRecognizer") }
            return
        }
        let tr = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        do {
            // Apple returns an install request even when the model is present (status "supported",
            // locale listed as installed); that call finishes in under a second. Only mention a
            // download if it is actually taking a while, and clear the message afterwards.
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [tr]) {
                var announced = false
                let notice = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard !Task.isCancelled else { return }
                    announced = true
                    self.onHeard("Downloading Apple's speech model (one time)…")
                }
                try await install.downloadAndInstall()
                notice.cancel()
                if announced { onNotice("Speech model ready. Say “Hey Wilco”.") }
            }
            transcriber = tr
            analyzerLocale = locale
            log("using SpeechAnalyzer (\(locale.identifier))")
        } catch {
            log("SpeechAnalyzer setup failed: \(error.localizedDescription); using SFSpeechRecognizer")
        }
    }

    private func startAnalyzer(input format: AVAudioFormat) async {
        guard transcriber != nil, let locale = analyzerLocale else { return }
        let gen = analyzerGen
        // A module serves one analyzer. Re-attaching the old transcriber to a new analyzer while the
        // old one was still winding down crashed inside Speech (TranscriberCommon.worker.setter)
        // every time the audio device changed, so: wait for the old analyzer, then fresh modules.
        await finishing?.value
        finishing = nil
        guard gen == analyzerGen, running else { return }
        let tr = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        transcriber = tr
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let det = SpeechDetector(detectionOptions: .init(sensitivityLevel: .high), reportResults: true)
        let modules: [any SpeechModule] = [tr, det]
        let an = SpeechAnalyzer(modules: modules)
        detector = det
        // Voice processing reports several input channels; the recognizer gets channel 0 as mono.
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false)!
        let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules, considering: mono) ?? mono
        guard gen == analyzerGen, running else { return }
        log("audio: mic \(format.channelCount)ch \(Int(format.sampleRate)) Hz → analyzer \(best.channelCount)ch \(Int(best.sampleRate)) Hz \(best.commonFormat.rawValue)")
        await MainActor.run { Sidecar.shared.audioDeviceChanged() }
        lock.withLock {
            target = best
            monoFormat = mono
            converter = AVAudioConverter(from: mono, to: best)
            feed = cont
            framesFed = 0
        }
        analyzer = an
        do { try await an.start(inputSequence: stream) } catch {
            log("analyzer start failed: \(error.localizedDescription)")
            return
        }
        resultsTask = Task { [weak self] in
            do {
                for try await r in tr.results {
                    let text = String(r.text.characters)
                    let start = r.range.start.seconds
                    let final = r.isFinal
                    await MainActor.run { self?.analyzed(text, final: final, start: start) }
                }
            } catch {
                log("analyzer results ended: \(error.localizedDescription)")
            }
        }
        detectorTask = Task { [weak self] in
            do {
                for try await r in det.results {
                    let speech = r.speechDetected
                    await MainActor.run { self?.detected(speech) }
                }
            } catch {
                log("speech detector ended: \(error.localizedDescription)")
            }
        }
    }

    private func detected(_ speech: Bool) {
        speechNow = speech
        if speech {
            lastSpeechAt = Date()
            if awakeAt != nil, !barging { heardSpeech = true }
        }
    }

    // Runs on the audio thread: convert the mic's buffer to the analyzer's format and feed it.
    private var levelSum: Float = 0
    private var levelCount = 0
    private var levelPeak: Float = 0
    private var levelSince = Date()

    // Debug: average and peak mic level every ~2 s, to see whether speech is reaching us loudly enough.
    // Smoothed mic level 0..1 for the orb (and the barge-in gate).
    private(set) var micLevel: Float = 0

    private func meter(_ buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var sum: Float = 0
        var peak: Float = 0
        for i in 0..<Int(buffer.frameLength) {
            let v = abs(ch[i])
            sum += v * v
            peak = max(peak, v)
        }
        let rms = sqrt(sum / Float(buffer.frameLength))
        let norm = min(1, max(0, (20 * log10(max(rms, 1e-6)) + 55) / 40))
        DispatchQueue.main.async {
            self.micLevel += (norm - self.micLevel) * (norm > self.micLevel ? 0.55 : 0.18)
            self.track(norm)
        }
        guard DEBUG else { return }
        lock.withLock {
            levelSum += rms
            levelCount += 1
            levelPeak = max(levelPeak, peak)
            if Date().timeIntervalSince(levelSince) >= 2 {
                levelSince = Date()
                let avg = levelSum / Float(levelCount)
                log(String(format: "mic level avg %.1f dB, peak %.1f dB", 20 * log10(max(avg, 1e-6)), 20 * log10(max(levelPeak, 1e-6))))
                levelSum = 0
                levelCount = 0
                levelPeak = 0
            }
        }
    }

    private func feedAnalyzer(_ buffer: AVAudioPCMBuffer) {
        guard let (conv, fmt, cont, monoFmt) = lock.withLock({ () -> (AVAudioConverter, AVAudioFormat, AsyncStream<AnalyzerInput>.Continuation, AVAudioFormat)? in
            guard let c = converter, let t = target, let f = feed, let m = monoFormat else { return nil }
            return (c, t, f, m)
        }) else { return }
        guard let src = buffer.floatChannelData?[0], let mono = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: buffer.frameLength) else { return }
        mono.frameLength = buffer.frameLength
        let dst = mono.floatChannelData![0]
        dst.update(from: src, count: Int(buffer.frameLength))
        if !voiceProcessing {
            // Simple automatic gain: lift quiet (distant) speech towards ~-24 dBFS, never above 8x.
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += dst[i] * dst[i] }
            let rms = sqrt(sum / Float(max(1, buffer.frameLength)))
            if rms > 0.002 { softGain += (min(8, max(1, 0.063 / rms)) - softGain) * 0.1 }
            for i in 0..<Int(buffer.frameLength) { dst[i] = max(-1, min(1, dst[i] * softGain)) }
        }
        let cap = AVAudioFrameCount(Double(buffer.frameLength) * fmt.sampleRate / buffer.format.sampleRate + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: cap) else { return }
        var given = false
        var error: NSError?
        conv.convert(to: out, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return mono
        }
        if let error, convertErrors < 3 {
            convertErrors += 1
            log("convert error: \(error.localizedDescription)")
        }
        guard out.frameLength > 0 else { return }
        if let pcm = out.int16ChannelData?[0] {
            let samples = UnsafeBufferPointer(start: pcm, count: Int(out.frameLength))
            if porcupine.active { porcupine.feed(samples) }
            if cloud.open { cloud.feed(samples) }
            Sidecar.shared.feed(samples)
            CallNotes.shared.micBuffer(out)
            lock.withLock {
                preroll.append(contentsOf: samples)
                if preroll.count > 9600 { preroll.removeFirst(preroll.count - 9600) }
            }
        }
        cont.yield(AnalyzerInput(buffer: out))
        lock.withLock { framesFed += Int64(out.frameLength) }
    }

    private func analyzed(_ text: String, final: Bool, start: Double) {
        // With the voice engine on, the mic is only forwarded; nothing is recognised here.
        guard running, !Sidecar.enabled, start >= resetAt - 0.25 else { return }
        if final {
            finalized += text
            volatile = ""
        } else {
            volatile = text
        }
        heard((finalized + volatile).trimmingCharacters(in: .whitespaces))
    }

    func stop() {
        running = false
        closeCloud()
        detectorTask?.cancel()
        feed?.finish()
        lock.withLock {
            feed = nil
            converter = nil
        }
        resultsTask?.cancel()
        analyzerGen += 1
        if let an = analyzer as? SpeechAnalyzer {
            let previous = finishing
            finishing = Task {
                await previous?.value
                await an.cancelAndFinishNow()
            }
        }
        analyzer = nil
        timer?.invalidate()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        lock.withLock { request = nil }
        onState(.paused)
    }

    private func openCloud() {
        guard useCloud, usingAnalyzer, envValue("ELEVENLABS_API_KEY") != nil else { return }
        cloudOwns = false
        cloud.start(preroll: lock.withLock { preroll })
    }

    private func closeCloud() {
        if cloud.open { cloud.close() }
        cloudOwns = false
    }

    // Scribe's transcript for the current request; once it speaks, it owns the request.
    private func cloudHeard(_ text: String) {
        guard awakeAt != nil, !barging, !Sidecar.enabled else { return }
        cloudOwns = true
        log("cloud heard: \(text)")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != command {
            command = trimmed
            lastChange = Date()
            onHeard(trimmed)
        }
    }

    // Push-to-talk / orb click: treat everything said as a command, no wake word needed.
    func beginManual() {
        guard running else { return }
        followUps = 0
        manual = true
        awakeAt = Date()
        command = ""
        heardSpeech = false
        retried = false
        recycle()
        openCloud()
        onState(.awake)
    }

    // After Wingsuit speaks: keep listening without the wake word for a few seconds, like a conversation.
    func listenFor(_ seconds: TimeInterval, fresh: Bool = false, direct isDirect: Bool = false, cloud useCloud: Bool = true) {
        guard running else { return }
        if fresh { followUps = 0 }
        direct = isDirect
        followUp = true
        followWindow = seconds
        awakeAt = Date()
        command = ""
        heardSpeech = false
        retried = false
        recycle()
        if useCloud { openCloud() } else { closeCloud() }
        onState(.awake)
    }

    // While Wingsuit thinks or speaks, keep listening: real speech from the user interrupts it.
    // `saying` is what Wingsuit is saying, so leftover echo of its own voice is not mistaken for the user.
    func whileSpeaking(_ saying: String) {
        echo = saying
        guard !barging else { return }
        barging = true
        // On-device only while Wingsuit talks: barge-in needs no cloud stream.
        listenFor(600, cloud: false)
    }

    func doneSpeaking() {
        barging = false
        echo = ""
    }

    func botStartedSpeaking() { learnUntil = Date().addingTimeInterval(0.75) }

    private func track(_ level: Float) {
        let now = Date()
        let bot = playbackLevel()
        if now < learnUntil, bot > 0.1 { bleedRatio = bleedRatio * 0.7 + min(1.5, level / bot) * 0.3 }
        recent.append((now, level))
        recent.removeAll { now.timeIntervalSince($0.at) > 1 }
    }

    // Loud playback through speakers used to push this above 1.0, which no voice can reach; a
    // raised voice at normal distance meters around 0.55, so the bar stops there.
    private func echoBar() -> Float { min(0.55, max(0.35, playbackLevel() * bleedRatio * 2)) }

    private func sustainedSpeech() -> Bool {
        let bar = echoBar()
        let window = recent.filter { Date().timeIntervalSince($0.at) <= 0.5 }
        guard window.count >= 3 else { return false }
        return Double(window.filter { $0.level >= bar }.count) / Double(window.count) >= 0.6
    }

    // Only distinctive words count: "can I tell" overlapping "I can… tell me" is a person, not echo.
    private static let filler: Set<String> = ["i", "a", "an", "the", "to", "of", "and", "or", "but", "so", "in", "on", "at", "it", "is", "are", "was", "be", "do", "did", "you", "your", "me", "my", "we", "he", "she", "they", "that", "this", "what", "can", "could", "would", "will", "just", "tell", "um", "uh", "yeah", "yes", "no", "ok", "okay", "like", "for", "with", "not", "have", "has", "if", "then", "there", "here", "now", "something", "anything"]
    private func isEcho(_ heard: String) -> Bool {
        let said = Set(words(echo)).subtracting(Listener.filler)
        let w = words(heard).filter { !Listener.filler.contains($0) }
        guard w.count >= 2, !said.isEmpty else { return false }
        let hits = w.filter(said.contains).count
        return hits >= 2 && Double(hits) / Double(w.count) >= 0.6
    }

    private func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "[^a-z0-9' ]", with: " ", options: .regularExpression).split(separator: " ").map(String.init)
    }

    // How long a pause ends the request: short after a finished sentence, long after "and…", "um…".
    private func endpoint(_ text: String) -> TimeInterval {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasSuffix(".") || t.hasSuffix("?") || t.hasSuffix("!") { return 0.7 }
        let trailing: Set<String> = ["and", "or", "but", "so", "then", "um", "uh", "er", "erm", "the", "a", "an", "to", "for", "with", "of", "in", "on", "at", "my", "your", "this", "that", "please", "like"]
        return trailing.contains(words(t).last ?? "") ? 1.8 : 1.1
    }

    // Wingsuit's own voice must not be heard as a command.
    func ignore(_ on: Bool) {
        ignoring = on
        if !on, running { recycle() }
    }

    func endConversation() {
        closeCloud()
        awakeAt = nil
        followUp = false
        direct = false
        barging = false
        command = ""
        recycle()
        onState(.idle)
    }

    // Key released (or orb/⌥ let go). Recognition lags speech by about a second, so don't send yet:
    // keep listening hands-free and send once the user has finished. If nothing was said yet
    // (a quick press, then talking), this simply carries on listening for up to 10 s.
    func endManual() {
        guard manual else { return }
        manual = false
        direct = true
        followUp = true
        followWindow = 10
        awakeAt = Date()
        lastChange = Date()
    }

    private func begin() {
        guard usingAnalyzer || recognizer?.isAvailable == true else {
            onState(.error)
            return onError("Speech recognition isn't available right now.")
        }
        // Fresh engine and the hardware's current format: Bluetooth mics change sample rate when they wake.
        engine = AVAudioEngine()
        // The voice engine's playback goes through this engine so echo cancellation covers it; the
        // player must be wired before voice processing is enabled or the output unit fails to init.
        MainActor.assumeIsolated { Sidecar.shared.player.use(engine: engine) }
        let input = engine.inputNode
        // FaceTime-style voice processing: automatic gain (normal speaking distance works),
        // noise suppression, and echo cancellation so Wingsuit doesn't hear its own voice.
        if voiceProcessing {
            do {
                try input.setVoiceProcessingEnabled(true)
                input.isVoiceProcessingAGCEnabled = true
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                log("voice processing on")
            } catch {
                log("voice processing unavailable: \(error.localizedDescription)")
            }
        } else {
            softGain = 1
            log("voice processing off (raw mic + software gain)")
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            onState(.error)
            return onError("No microphone input is available.")
        }
        let analyzing = usingAnalyzer
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.meter(buffer)
            if analyzing { self.feedAnalyzer(buffer) } else { self.lock.withLock { self.request }?.append(buffer) }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            onState(.error)
            return onError("Couldn't start the microphone: \(error.localizedDescription)")
        }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.running else { return }
            self.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.start() }
        }
        running = true
        if analyzing {
            if !porcupine.active, let status = porcupine.start() {
                log(status == "ok" ? "wake word: Porcupine (Hey Wilco model)" : "wake word: \(status)")
                if status != "ok" { onError(status) }
            }
            porcupine.onDetected = { [weak self] in self?.wakeDetected() }
            cloud.onText = { [weak self] text in DispatchQueue.main.async { self?.cloudHeard(text) } }
            cloud.onFail = { [weak self] why in
                DispatchQueue.main.async {
                    log("cloud ears failed: \(why); using on-device recognition")
                    self?.cloudOwns = false
                }
            }
            Task { await self.startAnalyzer(input: format) }
        }
        recycle()
        onState(.idle)
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func recycle() {
        segmentStart = Date()
        if usingAnalyzer {
            let (frames, rate) = lock.withLock { (framesFed, target?.sampleRate ?? 16000) }
            resetAt = Double(frames) / rate
            finalized = ""
            volatile = ""
            wakeSkip = 0
            return
        }
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if recognizer?.supportsOnDeviceRecognition == true { req.requiresOnDeviceRecognition = true }
        lock.withLock { request = req }
        segmentStart = Date()
        let started = segmentStart
        task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.segmentStart == started else { return }
                if let result { self.heard(result.bestTranscription.formattedString) }
                if error != nil || result?.isFinal == true {
                    if self.awakeAt != nil, !self.command.isEmpty { self.fire() } else if self.running { self.recycle() }
                }
            }
        }
    }

    // Porcupine heard "Hey Wilco". Words already in the transcript belong to before the wake.
    private func wakeDetected() {
        guard wakeWordOn, running, !ignoring, awakeAt == nil else { return }
        awakeAt = Date()
        followUps = 0
        command = ""
        wakeSkip = words(finalized + volatile).count
        log("wake word (Porcupine)")
        onState(.awake)
    }

    private func heard(_ text: String) {
        if ignoring || Sidecar.enabled { return }
        if cloudOwns, awakeAt != nil { return }
        log("heard\(awakeAt == nil ? "" : " (awake)"): \(text)")
        let ns = text as NSString
        var remainder: String?
        if manual {
            remainder = text
        } else if followUp {
            let m = wake.matches(in: text, range: NSRange(location: 0, length: ns.length)).last
            remainder = m.map { ns.substring(from: $0.range.location + $0.range.length) } ?? text
        } else if !wakeWordOn, awakeAt == nil {
            return
        } else if porcupine.active {
            // Porcupine decides when Wingsuit wakes; the text after the wake point is the command.
            guard awakeAt != nil else { return }
            if let m = wake.matches(in: text, range: NSRange(location: 0, length: ns.length)).last {
                remainder = ns.substring(from: m.range.location + m.range.length)
            } else {
                remainder = text.split(separator: " ").dropFirst(wakeSkip).joined(separator: " ")
            }
        } else if let m = wake.matches(in: text, range: NSRange(location: 0, length: ns.length)).last {
            remainder = ns.substring(from: m.range.location + m.range.length)
            if awakeAt == nil {
                awakeAt = Date()
                followUps = 0
                log("wake word")
                onState(.awake)
            }
        } else if awakeAt != nil {
            // The recognizer often starts a fresh transcript after "Hey Wilco", so later text has no
            // wake phrase in it; once awake, that text is the command.
            remainder = text
        }
        guard let remainder, awakeAt != nil else { return }
        let trimmed = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        if barging {
            if isEcho(trimmed) { return }
            let w = words(trimmed)
            let short: Set<String> = ["stop", "cancel", "wait", "yes", "no", "yeah", "yep", "nope", "ok", "okay", "sure"]
            // Three words in a row, or one clear command word: other people's half-sentences mustn't cut Wingsuit off.
            guard w.count >= 3 || (w.count <= 2 && w.contains(where: short.contains)) else { return }
            let playback = playbackLevel()
            let silent = playback < 0.05
            // Echo cancellation keeps Wingsuit's own voice out of the transcript, and isEcho catches the
            // rest, so a recognised stop word is the user, whatever the loudness meter says. The same
            // goes for an answer while Wingsuit is still asking its question.
            let interrupt: Set<String> = ["stop", "wait", "cancel", "pause", "hold", "hang", "enough", "quiet", "shush", "shut"]
            let answer: Set<String> = ["yes", "no", "yeah", "yep", "nope", "ok", "okay", "sure", "go", "do", "don't", "dont"]
            let clear = w.contains(where: interrupt.contains) || (expectingAnswer && w.contains(where: answer.contains))
            guard silent || clear || sustainedSpeech() || (w.count == 1 && short.contains(w[0]) && playback < 0.1) else {
                log(String(format: "barge-in rejected (not sustained / under echo bar): %@ · playback %.2f bar %.2f mic %.2f", trimmed, playback, echoBar(), micLevel))
                return
            }
            barging = false
            echo = ""
            log("barge-in: \(trimmed)")
            onBargeIn()
            openCloud()
        }
        if trimmed != command {
            command = trimmed
            lastChange = Date()
            onHeard(trimmed)
        }
    }

    private func tick() {
        guard running else { return }
        if let awakeAt, !manual {
            // End of request: words have stopped changing AND the user has stopped speaking.
            let stillSpeaking = detector != nil && (speechNow || Date().timeIntervalSince(lastSpeechAt) < 0.5)
            if !command.isEmpty, !stillSpeaking, Date().timeIntervalSince(lastChange) > endpoint(command) { return fire() }
            // They spoke but nothing was understood: say so once, rather than timing out silently.
            if command.isEmpty, heardSpeech, !barging, !stillSpeaking, Date().timeIntervalSince(lastSpeechAt) > 1.8 {
                heardSpeech = false
                if !retried, direct || manual || followUps == 0 {
                    retried = true
                    log("speech heard but no words")
                    self.awakeAt = Date()
                    return onDidntCatch()
                }
            }
            if command.isEmpty, Date().timeIntervalSince(awakeAt) > (followUp ? followWindow : 6) {
                self.awakeAt = nil
                let wasFollowUp = followUp
                followUp = false
                closeCloud()
                onState(.idle)
                recycle()
                if wasFollowUp { onFollowUpEnded() }
                return
            }
        } else if awakeAt == nil, Date().timeIntervalSince(segmentStart) > 45 {
            recycle()
        }
    }

    private func fire() {
        let cmd = command
        // "Hey", "Wilco", "Hey Wilco" on their own are the start of a request, not a request.
        let bare = cmd.lowercased().replacingOccurrences(of: "[^a-z ]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        // Room noise makes recognizers invent filler turns ("Okay.", "Yeah."); in a follow-up
        // window they are not requests unless Wingsuit just asked a yes/no question.
        let fillers: Set<String> = ["um", "uh", "hmm", "mm", "er", "erm", ""]
        if !manual, !expectingAnswer, fillers.contains(bare) {
            command = ""
            log("ignored filler: \(cmd)")
            return
        }
        if ["hey", "hi", "hey wilco", "wilco", "hi wilco", "ok wilco", "okay wilco", "hay", "hey wingsuit", "wingsuit"].contains(bare) {
            command = ""
            awakeAt = Date()
            log("ignored bare wake fragment: \(cmd)")
            return
        }
        let source: Source = manual || direct ? .manual : followUp ? .followUp : .wake
        if source == .followUp { followUps += 1 }
        direct = false
        awakeAt = nil
        followUp = false
        command = ""
        closeCloud()
        if running { recycle() }
        if cmd.isEmpty { onState(.idle) } else { onCommand(cmd, source) }
    }
}

// MARK: - Voice out

// Speaks a reply sentence by sentence: each sentence's audio is fetched (ElevenLabs Flash, ~0.3 s)
// as soon as it arrives, while earlier ones play. Falls back to the Mac voice per sentence.
// stop() cuts it off at once for barge-in.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private final class Item {
        let text: String
        var data: Data?
        var failed = false
        var attempts = 0
        var task: URLSessionDataTask?
        init(_ text: String) { self.text = text }
    }

    // ElevenLabs allows only a few simultaneous requests on the Starter plan: a fourth sentence sent at
    // the same moment gets a 429, and used to come out in the Mac voice. Two at a time, in order.
    private let maxInFlight = 2
    private var inFlight = 0
    private var waitingToFetch: [Item] = []

    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var queue: [Item] = []
    private var playing = false
    private var ended = true
    private var finished: (() -> Void)?
    private(set) var spoken = ""
    var isSpeaking: Bool { playing || !queue.isEmpty }
    var voiceId = UserDefaults.standard.string(forKey: "voiceId") ?? VOICES[0].id {
        didSet { UserDefaults.standard.set(voiceId, forKey: "voiceId") }
    }
    // Looked up each time, so a voice downloaded in System Settings is used straight away.
    private var systemVoice: AVSpeechSynthesisVoice? { Voices.mac() }
    private var settled = false
    // A refused voice is replaced once per run; this sentence still comes out in the Mac voice.
    private func settleVoice() {
        guard !settled else { return }
        settled = true
        Task { @MainActor in if await Voices.settle().changed { AppUI.shared.onSettingChanged("voice") } }
    }

    override init() {
        super.init()
        synth.delegate = self
    }

    // A whole reply at once.
    func say(_ text: String, done: @escaping () -> Void) {
        begin(done: done)
        enqueue(text)
        end()
    }

    func begin(done: @escaping () -> Void) {
        stop()
        finished = done
        ended = false
        spoken = ""
    }

    func enqueue(_ text: String) {
        spoken += " " + text
        let george = Voices.engine(voiceId, key: envValue("ELEVENLABS_API_KEY") != nil, george: George.installed) == .george
        for part in george ? George.pieces(text) : [text] {
            let item = Item(part)
            queue.append(item)
            fetch(item)
        }
        playNext()
    }

    // No more sentences are coming; `done` runs once everything queued has played.
    func end() {
        ended = true
        playNext()
    }

    // Current playback loudness 0..1 (the orb swells with it).
    func level() -> Float {
        guard let p = player, p.isPlaying else { return synth.isSpeaking ? 0.5 : 0 }
        p.updateMeters()
        return min(1, max(0, (p.averagePower(forChannel: 0) + 45) / 40))
    }

    func stop() {
        for i in queue { i.task?.cancel() }
        queue = []
        waitingToFetch = []
        inFlight = 0
        // A ~30 ms fade instead of a hard stop, which pops.
        if let p = player, p.isPlaying {
            p.setVolume(0, fadeDuration: 0.03)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { p.stop() }
        }
        player = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        playing = false
        ended = true
        finished = nil
    }

    private func fetch(_ item: Item) {
        let saved = envValue("ELEVENLABS_API_KEY")
        guard Voices.engine(voiceId, key: saved != nil, george: George.installed) == .eleven, let key = saved else { return local(item) }
        guard inFlight < maxInFlight else {
            waitingToFetch.append(item)
            return
        }
        inFlight += 1
        item.attempts += 1
        var req = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceId)?output_format=mp3_44100_128")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": item.text, "model_id": TTS_MODEL])
        let t0 = Date()
        item.task = URLSession.shared.dataTask(with: req) { [weak self] data, resp, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if (error as? URLError)?.code == .cancelled { return }
                self.inFlight = max(0, self.inFlight - 1)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if error == nil, status == 200, let data {
                    item.data = data
                    log(String(format: "elevenlabs %.2fs", Date().timeIntervalSince(t0)))
                } else if item.attempts < 3, self.queue.contains(where: { $0 === item }) {
                    // Rate-limited or a blip: try again shortly rather than switching voices.
                    log("elevenlabs \(status == 0 ? (error?.localizedDescription ?? "error") : "HTTP \(status)"), retry \(item.attempts)")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(item.attempts)) { [weak self] in
                        guard let self, self.queue.contains(where: { $0 === item }) else { return }
                        self.fetch(item)
                    }
                } else {
                    log("elevenlabs failed: \(status) \(error?.localizedDescription ?? "")")
                    self.local(item)
                    if (400..<500).contains(status), status != 401, status != 429 { self.settleVoice() }
                }
                self.startWaitingFetches()
                self.playNext()
            }
        }
        item.task?.resume()
    }

    // A voice on this Mac: George if he's here and wanted, else the Mac's own.
    private func local(_ item: Item) {
        guard voiceId != "system", George.installed else { item.failed = true; return }
        Task { @MainActor [weak self] in
            item.data = await George.shared.wav(item.text)
            item.failed = item.data == nil
            guard let self, self.queue.contains(where: { $0 === item }) else { return }
            self.playNext()
        }
    }

    private func startWaitingFetches() {
        while inFlight < maxInFlight, !waitingToFetch.isEmpty {
            let next = waitingToFetch.removeFirst()
            guard queue.contains(where: { $0 === next }) else { continue }
            fetch(next)
        }
    }

    private func playNext() {
        guard !playing else { return }
        guard let item = queue.first else {
            if ended, let f = finished {
                finished = nil
                DispatchQueue.main.async { f() }
            }
            return
        }
        if let data = item.data, let p = try? AVAudioPlayer(data: data) {
            queue.removeFirst()
            playing = true
            p.delegate = self
            p.isMeteringEnabled = true
            player = p
            p.play()
        } else if item.failed || item.data != nil {
            queue.removeFirst()
            playing = true
            let u = AVSpeechUtterance(string: item.text)
            u.voice = systemVoice
            u.rate = 0.53
            synth.speak(u)
        }
    }

    private func done() {
        playing = false
        player = nil
        playNext()
    }

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) { done() }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { done() }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {}
}

// MARK: - Orb

// The character in a transparent web view. The web view never takes the mouse:
// this view handles click (listen) and drag (move) itself.
final class OrbView: NSView {
    var state: OrbState = .idle {
        didSet {
            push()
            guard state != oldValue else { return }
            // The wake word was heard: a visible reaction. An error leaves a badge until things move on.
            if state == .awake { eval("wake()") }
            if state == .error { badge = "blocked" } else if oldValue == .error, badge == "blocked" { badge = "none" }
        }
    }
    var speaking = false
    var userLevel: Float = 0
    var botLevel: Float = 0
    var asking = false
    // A badge that stays until the user has seen it: "done", "blocked" or "none".
    var badge = "none" { didSet { if badge != oldValue { eval("setBadge('\(badge)')") } } }
    // Costume: none | hood | armour. Gaze: -1…1 in x and y (y down), where the character looks.
    // Armour means Wingsuit has the screen, and the screen's edge glows to say so.
    var mode = "none" { didSet { if mode != oldValue { eval("setMode('\(mode)')"); Glow.shared.set(mode == "armour"); WingCursor.real.hold(mode == "armour") } } }
    var gaze = CGPoint.zero { didSet { if gaze != oldValue { eval(String(format: "setGaze(%.2f, %.2f)", gaze.x, gaze.y)) } } }
    // The mouse, relative to the character, in units of about 500 px: it looks wherever the cursor goes.
    var cursor = CGPoint.zero { didSet { if cursor != oldValue { eval(String(format: "setCursor(%.2f, %.2f)", cursor.x, cursor.y)) } } }
    var onClick: () -> Void = {}
    var onMenu: (NSEvent) -> Void = { _ in }
    var onEvent: (String) -> Void = { _ in }
    private let events = EventBridge()
    private let web: WKWebView
    private var downAt = NSPoint.zero
    private var pressAt = NSPoint.zero
    private var dragging = false
    private var lastPushed = ""

    override init(frame: NSRect) {
        let config = WKWebViewConfiguration()
        // The character is an ES module page (three.js) loaded from the bundle: file URLs must be
        // allowed to import each other.
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        config.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
        // The page's console lines land in Wingsuit's log (the page posts them to "log").
        config.userContentController.add(ConsoleBridge(), name: "log")
        // The page tells the app about moments it stages itself (the tour's screen glow).
        config.userContentController.add(events, name: "event")
        web = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: config)
        super.init(frame: frame)
        events.handler = { [weak self] e in self?.onEvent(e) }
        web.setValue(false, forKey: "drawsBackground")
        web.autoresizingMask = [.width, .height]
        addSubview(web)
        if let url = Bundle.main.url(forResource: "mascot", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        // The system's Reduce Motion setting calms the hops and springs.
        let pushMotion = { [weak self] in self?.eval("setReduceMotion(\(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { pushMotion() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in pushMotion() }
    }

    required init?(coder: NSCoder) { fatalError() }

    // Debug: WINGSUIT_ORB_SNAPSHOT=/path.png saves what the orb looks like a few seconds after launch.
    func snapshot(to path: String) {
        web.takeSnapshot(with: nil) { image, _ in
            guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    final class ConsoleBridge: NSObject, WKScriptMessageHandler {
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { log("orb: \(String(describing: m.body).prefix(300))") }
    }
    final class EventBridge: NSObject, WKScriptMessageHandler {
        var handler: (String) -> Void = { _ in }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { handler(String(describing: m.body)) }
    }

    func eval(_ js: String) {
        // Cursor updates start before the page has loaded; those misses are expected and not worth a log line.
        web.evaluateJavaScript(js) { _, error in if let error, !js.hasPrefix("setCursor") { log("orb js: \(error.localizedDescription) in \(js.prefix(80))") } }
    }
    // Debug: the same, with the result in the log.
    func evalLog(_ js: String) {
        web.evaluateJavaScript(js) { result, error in log("◎ \(js.prefix(80)) → \(error.map { "error: \($0.localizedDescription)" } ?? String(describing: result ?? "nil"))") }
    }

    // A task finished well: a hop and a tick.
    func celebrate() { eval("celebrate()") }

    // Called ~30 times a second with fresh levels.
    func push() {
        let name: String = switch state {
        case .idle: speaking ? "speaking" : "idle"
        case .awake: speaking ? "speaking" : "listening"
        case .working: speaking ? "speaking" : "thinking"
        case .paused: "paused"
        case .error: "error"
        }
        let js = String(format: "setOrb('%@', %.3f, %.3f, %@)", name, userLevel, botLevel, asking ? "true" : "false")
        guard js != lastPushed else { return }
        lastPushed = js
        web.evaluateJavaScript(js, completionHandler: nil)
    }

    // A click is a click unless the pointer clearly travels; small wobble must not move the orb.
    override func mouseDown(with event: NSEvent) {
        pressAt = NSEvent.mouseLocation
        downAt = pressAt
        dragging = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let w = window else { return }
        let p = NSEvent.mouseLocation
        if !dragging, hypot(p.x - pressAt.x, p.y - pressAt.y) < 6 { return }
        dragging = true
        w.setFrameOrigin(NSPoint(x: w.frame.origin.x + p.x - downAt.x, y: w.frame.origin.y + p.y - downAt.y))
        downAt = p
    }
    override func mouseUp(with event: NSEvent) {
        if dragging {
            UserDefaults.standard.set(NSStringFromPoint(window?.frame.origin ?? .zero), forKey: "orbOrigin")
            if let f = window?.frame { characterLocation = NSPoint(x: f.midX, y: f.midY) }
        } else {
            onClick()
        }
        dragging = false
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) { onMenu(event) }
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// ⌥⇧Space: "look at this". A crosshair appears; the user clicks something on screen, and what they
// pointed at (the app, the control, its text, a close-up) goes into the next request's context,
// and Wingsuit listens for what they want done with it.
@MainActor
final class Pointer {
    static let shared = Pointer()
    struct Pointed { let text: String; let at: Date; let point: CGPoint }
    private(set) var last: Pointed?
    private var panel: NSPanel?
    private var monitor: Any?
    var onPicked: (Pointed) -> Void = { _ in }
    var onCancel: () -> Void = {}

    final class CrossView: NSView {
        var hint = "Click what you mean · Esc to cancel"
        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.withAlphaComponent(0.08).setFill()
            bounds.fill()
            let p = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
            let line = NSBezierPath()
            line.move(to: NSPoint(x: 0, y: p.y)); line.line(to: NSPoint(x: bounds.width, y: p.y))
            line.move(to: NSPoint(x: p.x, y: 0)); line.line(to: NSPoint(x: p.x, y: bounds.height))
            line.lineWidth = 1
            NSColor(red: 0.23, green: 0.78, blue: 1, alpha: 0.9).setStroke()
            line.stroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: p.x - 14, y: p.y - 14, width: 28, height: 28))
            ring.lineWidth = 2
            ring.stroke()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
            let size = (hint as NSString).size(withAttributes: attrs)
            let box = NSRect(x: bounds.midX - size.width / 2 - 12, y: bounds.maxY - 90, width: size.width + 24, height: size.height + 12)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
            (hint as NSString).draw(at: NSPoint(x: box.minX + 12, y: box.minY + 6), withAttributes: attrs)
        }
        override func mouseMoved(with event: NSEvent) { needsDisplay = true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    }

    func begin() {
        guard panel == nil, AXIsProcessTrusted() else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.acceptsMouseMovedEvents = true
        let view = CrossView(frame: NSRect(origin: .zero, size: screen.frame.size))
        p.contentView = view
        p.orderFrontRegardless()
        p.makeKey()
        panel = p
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown, .mouseMoved]) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            if e.type == .mouseMoved { view.needsDisplay = true; return nil }
            if e.type == .keyDown { if e.keyCode == 53 { self.end(); self.onCancel() }; return nil }
            let at = NSEvent.mouseLocation
            self.end()
            Task { @MainActor in await self.pick(at) }
            return nil
        }
    }

    private func end() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func attr(_ el: AXUIElement, _ key: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, key as CFString, &v) == .success ? v : nil
    }

    func pick(_ at: NSPoint) async {
        // Give the overlay a moment to leave so the hit test sees the real window beneath.
        try? await Task.sleep(nanoseconds: 120_000_000)
        let total = NSScreen.screens.map { $0.frame.maxY }.max() ?? 0
        let cg = CGPoint(x: at.x, y: total - at.y)
        var lines: [String] = []
        var el: AXUIElement?
        if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(cg.x), Float(cg.y), &el) == .success, let el {
            var pid: pid_t = 0
            AXUIElementGetPid(el, &pid)
            let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "an app"
            let role = (attr(el, kAXRoleAttribute) as? String ?? "element").replacingOccurrences(of: "AX", with: "").lowercased()
            var label = ""
            for key in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue"] { if let s = attr(el, key) as? String, !s.isEmpty { label = s; break } }
            var value = ""
            if let v = attr(el, kAXValueAttribute) as? String { value = v } else if let n = attr(el, kAXValueAttribute) as? NSNumber { value = n.stringValue }
            if attr(el, kAXSubroleAttribute) as? String == "AXSecureTextField" { value = "" }
            var title = ""
            if let win = attr(el, kAXWindowAttribute), CFGetTypeID(win) == AXUIElementGetTypeID() { title = attr(win as! AXUIElement, kAXTitleAttribute) as? String ?? "" }
            lines.append("In \(app)\(title.isEmpty ? "" : ", window “\(title.prefix(80))”"): a \(role)\(label.isEmpty ? "" : " labelled “\(label.prefix(80))”")\(value.isEmpty ? "" : " containing “\(redactSecrets(String(value.prefix(300))))”").")
            // Nearby text helps when the element itself is blank (an icon, a cell).
            if let parent = attr(el, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() {
                let kids = attr(parent as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? []
                let near = kids.prefix(12).compactMap { k -> String? in
                    let s = (attr(k, kAXValueAttribute) as? String) ?? (attr(k, kAXTitleAttribute) as? String) ?? ""
                    return s.isEmpty ? nil : String(s.prefix(60))
                }
                if !near.isEmpty { lines.append("Next to it: \(near.joined(separator: " · "))") }
            }
        } else {
            lines.append("A spot on the screen with nothing readable under it.")
        }
        let pointed = Pointed(text: lines.joined(separator: "\n"), at: Date(), point: cg)
        last = pointed
        commandLog("pointed at: \(pointed.text.prefix(120))")
        onPicked(pointed)
    }

    // For the context: what was pointed at, if it was recent.
    func contextLine() -> String? {
        guard let p = last, Date().timeIntervalSince(p.at) < 180 else { return nil }
        return "The user pointed at this \(Int(Date().timeIntervalSince(p.at))) s ago (“this”/“that” means it; zoom on \(Int(p.point.x)),\(Int(p.point.y)) in a screenshot of that screen to see it):\n\(p.text)"
    }
}

// Screen recording of the character's display, for demos: video plus Wingsuit's own voice and the mic.
@MainActor
final class Recorder: NSObject, SCRecordingOutputDelegate {
    static let shared = Recorder()
    private var stream: SCStream?
    private var output: SCRecordingOutput?

    func start(_ url: URL) async {
        guard stream == nil else { return log("⏺ already recording") }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let id = Vision.characterDisplay
            guard let d = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else { return log("⏺ no display") }
            let cfg = SCStreamConfiguration()
            let scale = Int(NSScreen.screens.first { $0.frame.contains(characterLocation) }?.backingScaleFactor ?? 2)
            cfg.width = d.width * scale
            cfg.height = d.height * scale
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            cfg.showsCursor = true
            cfg.capturesAudio = true
            cfg.captureMicrophone = !NO_MIC
            let rc = SCRecordingOutputConfiguration()
            rc.outputURL = url
            rc.outputFileType = .mov
            rc.videoCodecType = .h264
            try? FileManager.default.removeItem(at: url)
            let out = SCRecordingOutput(configuration: rc, delegate: self)
            let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg, delegate: nil)
            try s.addRecordingOutput(out)
            try await s.startCapture()
            stream = s
            output = out
            log("⏺ recording \(url.path)")
        } catch { log("⏺ start failed: \(error)") }
    }

    func stop() async {
        guard let s = stream else { return }
        do { try await s.stopCapture() } catch { log("⏺ stop: \(error)") }
        stream = nil
        output = nil
        log("⏺ stopped")
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) { log("⏺ failed: \(error)") }
}

// A soft, pulsing border around every screen while Wingsuit has the mouse and keyboard: the user can
// always see at a glance that the screen is being driven, and when that stops.
@MainActor
final class Glow {
    static let shared = Glow()
    private var windows: [NSWindow] = []

    func set(_ on: Bool) {
        if on, windows.isEmpty { show() } else if !on, !windows.isEmpty { hide() }
    }

    private var pulse: Timer?
    private var startedAt = Date()

    final class EdgeView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let colour = NSColor(red: 0.23, green: 0.78, blue: 1, alpha: 1)
            let shadow = NSShadow()
            shadow.shadowColor = colour
            shadow.shadowBlurRadius = 22
            shadow.shadowOffset = .zero
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2.5, dy: 2.5), xRadius: 14, yRadius: 14)
            path.lineWidth = 5
            colour.setStroke()
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func show() {
        for screen in NSScreen.screens {
            let w = floatingPanel(screen.frame)
            w.level = .screenSaver
            w.ignoresMouseEvents = true
            w.contentView = EdgeView(frame: NSRect(origin: .zero, size: screen.frame.size))
            w.alphaValue = 0
            w.orderFrontRegardless()
            windows.append(w)
        }
        startedAt = Date()
        let slow = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        pulse = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = Date().timeIntervalSince(self.startedAt)
                let fade = min(1, t / 0.35)
                let wave = slow ? 0.85 : 0.72 + 0.28 * sin(t * 2.6)
                self.windows.forEach { $0.alphaValue = fade * wave }
            }
        }
        log("glow on: \(windows.map { "\($0.frame) visible=\($0.isVisible)" })")
    }

    private func hide() {
        pulse?.invalidate()
        pulse = nil
        let gone = windows
        windows = []
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.4; gone.forEach { $0.animator().alphaValue = 0 } }, completionHandler: { gone.forEach { $0.orderOut(nil) } })
    }
}

func floatingPanel(_ rect: NSRect) -> Panel {
    let p = Panel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    p.hidesOnDeactivate = false
    return p
}

// MARK: - App

// Buttons that work on the first click, without the panel taking focus from the user's app.
final class FirstClickView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct PopCard: View {
    let title: String
    let detail: String
    let yes: String
    let no: String
    let answer: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Look.ink).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.system(size: 12)).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                SmallButton(title: no) { answer("no") }
                SmallButton(title: yes, prominent: true) { answer("yes") }
            }.padding(.top, 6)
        }
        .padding(16).frame(width: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.paper))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Look.ink.opacity(0.12), lineWidth: 1))
    }
}

@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let listener = Listener()
    let brain = Brain()
    let speaker = Speaker()
    var confirmWaiter: ((String) -> Void)?
    var conversing = UserDefaults.standard.object(forKey: "conversing") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(conversing, forKey: "conversing")
            conversationItem?.state = conversing ? .on : .off
        }
    }
    var conversationItem: NSMenuItem?
    var claudeOnly = UserDefaults.standard.bool(forKey: "claudeOnly") {
        didSet {
            UserDefaults.standard.set(claudeOnly, forKey: "claudeOnly")
            instantItem?.state = claudeOnly ? .off : .on
            claudeItem?.state = claudeOnly ? .on : .off
        }
    }
    var instantItem: NSMenuItem?
    var claudeItem: NSMenuItem?
    var startedAt = Date()
    var followUpSource: Source = .wake
    var lastReply = ""
    var decided = false
    private(set) var jobRunning = false

    func runJob(_ task: String, _ app: String) async -> (String, Bool) {
        jobRunning = true
        orb.state = .working
        say("Wilco", sticky: true)
        if Sidecar.enabled, Replies.mode != .never { Sidecar.shared.send(["type": "say", "text": "Wilco."]) }
        defer { jobRunning = false }
        return await brain.job(task, app: app)
    }

    enum Addressed { case me, someoneElse, acknowledgement }

    // Was a follow-up (heard without the hotkey) meant for Wingsuit? A calibrated choice; only a very
    // confident "someone else" is ignored. Anything the layer can't answer in time counts as for Wingsuit.
    func addressedToMe(_ text: String) async -> Addressed {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let words = trimmed.split(separator: " ").count
        let lastWasQuestion = lastReply.components(separatedBy: "\n---").first?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") ?? false
        // Plainly for Wingsuit: an answer to its question, a short question, or an instruction.
        if lastWasQuestion && words <= 12 { return .me }
        if trimmed.hasSuffix("?") && words <= 15 { return .me }
        if parse(trimmed) != .unknown(trimmed) { return .me }
        let state = """
        Wingsuit is a voice assistant on the user's Mac. It just said: "\(lastReply.components(separatedBy: "\n---").first ?? lastReply)"
        A few seconds later the microphone heard: "\(trimmed)"
        Other people may be in the room, on a call, or the user may be thinking aloud.
        """
        let d = await Decide.shared.choice(state: state, question: "Who is this utterance addressed to?", options: ["wilco", "someone_else_or_self", "acknowledgement_only"])
        guard let d else { return .me }
        log("addressed: \(d.choice) \(String(format: "%.2f", d.confidence))")
        if d.choice == "someone_else_or_self", d.confidence >= 0.95 { return .someoneElse }
        if d.choice == "acknowledgement_only", d.confidence >= 0.8 { return .acknowledgement }
        return .me
    }
    var waitTimers: [DispatchWorkItem] = []
    let orbPanel = floatingPanel(NSRect(x: 0, y: 0, width: 150, height: 170))
    let orb = OrbView(frame: NSRect(x: 0, y: 0, width: 150, height: 170))
    let bubble = floatingPanel(NSRect(x: 0, y: 0, width: 320, height: 44))
    let label = NSTextField(wrappingLabelWithString: "")
    var status: NSStatusItem!
    var trayState: Marks.TrayState = .idle
    var pauseItem: NSMenuItem!
    let appsMenu = NSMenu()
    var hideTimer: Timer?
    var hotkeyDown = false
    let hotkey = Hotkey()
    let pointKey = Hotkey()
    var wakeItem: NSMenuItem?

    // Wilco in the chosen colour, or no character at all: captions and the menu bar then do the talking.
    func applyLook() {
        let on = UserDefaults.standard.object(forKey: "showOrb") as? Bool ?? true
        let look = UserDefaults.standard.string(forKey: "look") ?? ""
        guard on, look != "none" else { return orbPanel.orderOut(nil) }
        orbPanel.orderFrontRegardless()
        for wait in [0.0, 1.5] { DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.orb.eval("setLook('\(look)')") } }
    }

    // Esc twice within a second: everything stops, whatever it was.
    private var lastEsc = Date.distantPast
    private func watchEscape() {
        let seen: (NSEvent) -> Void = { [weak self] e in
            guard let self, e.keyCode == 53, !e.isARepeat else { return }
            if Date().timeIntervalSince(self.lastEsc) < 1 { self.lastEsc = .distantPast; self.stopEverything() } else { self.lastEsc = Date() }
        }
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { e in MainActor.assumeIsolated { seen(e) } }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in MainActor.assumeIsolated { seen(e) }; return e }
    }
    func stopEverything() {
        log("stopped with Esc Esc")
        popAnswer?("no")
        brain.cancel()
        speaker.stop()
        if Sidecar.enabled { Sidecar.shared.interrupt() }
        orb.state = .idle
        earcon("Pop")
        say("Stopped.")
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        orbPanel.contentView = orb
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let saved = UserDefaults.standard.string(forKey: "orbOrigin").map(NSPointFromString)
        // The panel grew with the character: a saved spot from an older build may now hang off the edge.
        var origin = saved ?? NSPoint(x: screen.maxX - orbPanel.frame.width - 12, y: screen.minY + 120)
        origin.x = min(max(screen.minX, origin.x), screen.maxX - orbPanel.frame.width)
        origin.y = min(max(screen.minY, origin.y), screen.maxY - orbPanel.frame.height)
        orbPanel.setFrameOrigin(origin)
        applyLook()
        orb.onClick = { [weak self] in self?.manualToggle() }
        // Right-click on the character opens the same menu as the menu bar item: full-screen apps hide
        // the menu bar, and a crowded one can hide the item.
        orb.onEvent = { [weak self] e in
            switch e {
            case "glow:on": Glow.shared.set(true)
            case "glow:off": Glow.shared.set(self?.orb.mode == "armour")
            case "showcase:done": log("showcase: done")
            default: break
            }
        }
        orb.onMenu = { [weak self] event in
            guard let self, let menu = self.status.menu else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: self.orb)
        }
        if let path = ProcessInfo.processInfo.environment["WINGSUIT_ORB_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.orb.snapshot(to: path) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.3) {
                self.orb.state = .awake
                self.orb.userLevel = 0.8
                self.orb.push()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.orb.snapshot(to: path.replacingOccurrences(of: ".png", with: "-listening.png")) }
        }
        listener.playbackLevel = { [weak self] in self?.speaker.level() ?? 0 }
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            let speaking = self.speaker.isSpeaking || Sidecar.shared.player.isPlaying
            if speaking, !self.orb.speaking { self.listener.botStartedSpeaking() }
            self.listener.expectingAnswer = self.confirmWaiter != nil
            self.orb.speaking = speaking
            self.orb.asking = AppUI.shared.ask != nil
            let mouse = NSEvent.mouseLocation, pf = self.orbPanel.frame
            self.orb.cursor = CGPoint(x: ((mouse.x - pf.midX) / 500 * 50).rounded() / 50, y: ((pf.midY - mouse.y) / 400 * 50).rounded() / 50)
            self.orb.userLevel = max(self.listener.micLevel, self.listener.speechNow ? 0.55 : 0)
            self.orb.botLevel = max(self.speaker.level(), Sidecar.shared.player.level)
            self.orb.push()
            // The window's view of the same state, written only when it changes.
            let ui = AppUI.shared
            let status = !self.listener.running ? "Paused" : speaking ? "Speaking" : self.orb.state == .working ? "Working" : self.orb.state == .awake ? "Listening" : "Idle"
            if ui.status != status {
                ui.status = status
                Notify.working(status == "Working")
            }
            // The menu bar face follows along: round eyes while listening, a dot when it needs you.
            let tray: Marks.TrayState = self.orb.asking ? .needsYou : !self.listener.running ? .paused : self.orb.state == .error ? .error : speaking ? .speaking : self.orb.state == .working ? .working : self.orb.state == .awake ? .listening : self.orb.badge == "done" ? .done : .idle
            if tray != self.trayState {
                self.trayState = tray
                self.status.button?.image = Marks.menuBar(tray)
            }
            // A "done" badge is for work finished while the user was away; it clears once they're back.
            if self.orb.badge == "done", AppWindow.shared.isKey || self.orb.state != .idle || self.orbPanel.frame.insetBy(dx: -20, dy: -20).contains(mouse) {
                self.orb.badge = "none"
            }
            if ui.listening != self.listener.running { ui.listening = self.listener.running }
            if AppWindow.shared.isVisible {
                let level = Double(self.orb.userLevel)
                if abs(ui.micLevel - level) > 0.04 { ui.micLevel = level }
            }
        }

        let box = NSVisualEffectView()
        box.material = .hudWindow
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 14
        label.font = .systemFont(ofSize: 13.5, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        bubble.contentView = box

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = Marks.menuBar()
        status.button?.toolTip = "Wingsuit"
        // Where the item landed: a crowded bar on a notched Mac silently drops items that don't fit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let f = self?.status.button?.window?.frame else { return log("status item: no window") }
            let shown = NSScreen.screens.contains { $0.frame.intersects(f) }
            log("status item at \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)) \(shown ? "on screen" : "OFF SCREEN (menu bar full?)")")
        }
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Wingsuit", action: #selector(openWindow), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(NSMenuItem(title: "Hold ⌃⌥Space to talk · tap it for hands-free · or click the orb", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        let callItem = NSMenuItem(title: "Take notes on this call", action: #selector(toggleCallNotes(_:)), keyEquivalent: "")
        callItem.target = self
        menu.addItem(callItem)
        pauseItem = NSMenuItem(title: "Pause listening", action: #selector(togglePause), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Wingsuit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        status.menu = menu
        NSApp.mainMenu = mainMenu()

        // The window: what it can trigger, and settings it changes that live objects must pick up.
        let ui = AppUI.shared
        ui.listening = listener.running
        ui.onTalk = { [weak self] in self?.hotkeyPressed() }
        ui.onStop = { [weak self] in
            guard let self else { return }
            self.speaker.stop()
            // An emergency stop also ends any takeover: the next one is asked for again.
            self.brain.revokeTakeover()
            if self.confirmWaiter == nil { self.brain.cancel() }
            if Sidecar.enabled { Sidecar.shared.interrupt() }
            self.orb.state = .idle
            self.say("Stopped.")
        }
        ui.onRestart = { Permissions.shared.restart() }
        ui.onDemo = { [weak self] after in self?.runDemo(after: after) }
        moveCharacterHook = { [weak self] place in self?.moveCharacter(place) ?? "" }
        brain.moveCharacter = { [weak self] place in self?.moveCharacter(place) ?? "" }
        characterLocation = NSPoint(x: orbPanel.frame.midX, y: orbPanel.frame.midY)
        // The character dresses for the job and looks at the app it is working in.
        AppControl.shared.onPress = { [weak self] r in self?.fly(to: r) }
        brain.onMode = { [weak self] m in self?.orb.mode = m }
        brain.onGuide = { [weak self] words in
            self?.say(words, sticky: true)
            guard Replies.mode != .never else { return }
            if Sidecar.enabled { Sidecar.shared.send(["type": "say", "text": words]) } else { self?.speak(words) {} }
        }
        brain.onGaze = { [weak self] point in
            guard let self else { return }
            guard let p = point, let screen = self.orbPanel.screen ?? NSScreen.main else { return self.orb.gaze = .zero }
            // Accessibility points have a top-left origin; the panel's frame a bottom-left one.
            let target = NSPoint(x: p.x, y: screen.frame.maxY - p.y)
            let o = NSPoint(x: self.orbPanel.frame.midX, y: self.orbPanel.frame.midY)
            let dx = (target.x - o.x) / max(1, screen.frame.width / 2)
            let dy = (o.y - target.y) / max(1, screen.frame.height / 2)
            self.orb.gaze = CGPoint(x: max(-1, min(1, dx * 1.5)), y: max(-1, min(1, dy * 1.5)))
        }
        ui.onPreviewVoice = { [weak self] id in
            guard let self else { return }
            let keep = self.speaker.voiceId
            self.speaker.voiceId = id
            let name = VOICES.first { $0.id == id }?.name.components(separatedBy: " ·").first ?? "this"
            self.speaker.say(id == "system" ? "This is the Mac's own voice." : id == "george" && !George.installed ? "Press Get George first, and then you'll hear me." : "Hi, I'm \(name). This is how I'll sound.") { [weak self] in
                if self?.speaker.voiceId == id, UserDefaults.standard.string(forKey: "voiceId") != id { self?.speaker.voiceId = keep }
            }
        }
        ui.onSettingChanged = { [weak self] key in
            guard let self else { return }
            let d = UserDefaults.standard
            switch key {
            case "wakeWord": self.listener.wakeWordOn = d.bool(forKey: "wakeWordOn")
            case "conversing": self.conversing = d.object(forKey: "conversing") as? Bool ?? true
            case "voiceReplies": Sidecar.shared.sendMute()
            case "agentsMayAsk": if Agents.on { self.openToAgents() } else { Agents.shut() }
            case "claudeOnly": self.claudeOnly = d.bool(forKey: "claudeOnly")
            case "cloud": self.listener.useCloud = d.object(forKey: "cloudEars") as? Bool ?? true
            case "voiceProcessing":
                self.listener.voiceProcessing = d.object(forKey: "voiceProcessing") as? Bool ?? true
                self.listener.stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.listener.start() }
            case "onlyMe", "voice":
                self.speaker.voiceId = d.string(forKey: "voiceId") ?? VOICES[0].id
                // The voice engine takes its voice and speaker setting at launch: relaunch just it.
                if Sidecar.enabled { Sidecar.shared.stop(); self.startSidecar() }
            case "look": self.applyLook()
            case "model":
                LLM.reload()
                if Sidecar.enabled { Sidecar.shared.stop(); self.startSidecar() }
            case "showOrb":
                if d.object(forKey: "showOrb") as? Bool ?? true { self.applyLook() } else { self.orbPanel.orderOut(nil); self.bubble.orderOut(nil) }
            default: break
            }
        }

        listener.onState = { [weak self] s in
            log("state: \(s)")
            self?.orb.state = s
        }
        listener.onHeard = { [weak self] text in self?.say(text.isEmpty ? "Listening…" : text, sticky: true) }
        listener.onError = { [weak self] msg in
            log("error: \(msg)")
            self?.say(msg)
        }
        listener.onCommand = { [weak self] text, source in self?.run(text, source: source) }
        listener.onNotice = { [weak self] text in self?.say(text) }
        listener.onDidntCatch = { [weak self] in
            guard let self else { return }
            self.say("Sorry, I didn't catch that. Say it again?", sticky: true)
            self.speaker.say("Sorry, I didn't catch that.") {}
        }
        listener.onBargeIn = { [weak self] in
            guard let self else { return }
            // Answering a confirmation mid-question must not cancel the task waiting for that answer.
            if self.confirmWaiter == nil { self.brain.cancel() }
            self.speaker.stop()
            self.orb.state = .awake
            self.say("Listening…", sticky: true)
        }
        brain.onSentence = { [weak self] sentence in
            guard let self else { return }
            self.speaker.enqueue(sentence)
            self.listener.whileSpeaking(self.speaker.spoken)
        }
        listener.onFollowUpEnded = { [weak self] in
            // With the pop-up still there, a click can answer long after the listening has ended.
            guard let self, self.popPanel == nil, let w = self.confirmWaiter else { return }
            self.confirmWaiter = nil
            AppUI.shared.ask = nil
            w("")
        }
        brain.onProgress = { [weak self] text in
            self?.orb.state = .working
            self?.say(text, sticky: true)
            AppUI.shared.step(text)
        }
        brain.ask = { [weak self] question in
            if Sidecar.enabled {
                // The question becomes Wingsuit's reply; the user's next words are the answer, and the
                // tool asks again with the same question to collect it.
                let s = Sidecar.shared
                // Claude re-phrases the summary slightly on the second call, so any pending ask
                // from the last two minutes is answered by what the user said after it.
                if let p = s.pendingAsk, Date().timeIntervalSince(p.at) < 120, Sidecar.covers(p.question, question), let said = s.userSaid(after: p.at) {
                    s.pendingAsk = nil
                    AppUI.shared.ask = nil
                    if isYes(said) { s.approved = (question, Date()) }
                    return said
                }
                // A yes a moment ago covers the guard inside the tool it approved (one question, not two),
                // whether the tool asked or Claude asked in its own words first.
                if let y = s.approved, Date().timeIntervalSince(y.at) < 15, Sidecar.covers(y.question, question) { return "yes" }
                if let said = s.recentYes(to: question) {
                    s.approved = (question, Date())
                    return said
                }
                guard let self else { return "" }
                let said = await self.popUp(question)
                if isYes(said) { s.approved = (question, Date()) }
                return said
            }
            return await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
                guard let self else { return c.resume(returning: "") }
                let finish: (String) -> Void = { [weak self] a in
                    guard let self, let w = self.confirmWaiter else { return }
                    self.confirmWaiter = nil
                    self.listener.endConversation()
                    w(a)
                }
                let card = self.showCard(question, answer: finish)
                self.confirmWaiter = { [weak self] a in
                    card.orderOut(nil)
                    if self?.popPanel === card { self?.popPanel = nil }
                    AppUI.shared.ask = nil
                    log("pop-up answered: \(a.isEmpty ? "no answer" : a)")
                    c.resume(returning: a)
                }
                self.showAsk(question, answer: finish)
                self.say(question, sticky: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in if self?.popPanel === card { finish("") } }
                if VoiceRegister.current().kind == .away { self.speak(question) { self.listener.listenFor(10) } } else { self.listener.listenFor(10) }
                self.listener.ignore(false)
            }
        }
        // A first run meets the welcome screen before any system question about the microphone.
        if NO_MIC { log("microphone off for this run") } else if UserDefaults.standard.bool(forKey: "welcomed") { listener.start() } else { Welcome.shared.onDone = { [weak self] in self?.listener.start() } }
        if LLM.key != nil { Decide.shared.warmUp() }
        if Sidecar.enabled {
            startSidecar()
            Task { @MainActor in if await Voices.settle().changed { AppUI.shared.onSettingChanged("voice") } }
        }
        CallNotes.shared.addNote = { [weak self] title, body in _ = await self?.brain.execute("add_note", ["title": title, "body": body]) }
        CallNotes.shared.onStatus = { [weak self] text in if !text.isEmpty { self?.say(text, sticky: true) } }
        // The day's trail: what's in front, noted when it changes.
        Memory.shared.trail()

        // Routines run through the built-in Claude loop as if the user had just asked, and are
        // spoken, shown in the bubble and the window, and notified like any finished task.
        Routines.shared.canRunNow = { [weak self] in
            guard let self else { return false }
            return !self.brain.busy && self.confirmWaiter == nil && !(Sidecar.enabled && Sidecar.shared.sessionOpen) && !InputGuard.screenLocked
        }
        Routines.shared.runner = { [weak self] r, done in
            guard let self else { return done("") }
            self.orb.state = .working
            AppUI.shared.heard("Routine: \(r.title)")
            let prompt = "[Routine “\(r.title)”, running on its schedule (\(r.schedule.text)); the user didn't just ask for it. Do it now and report briefly, as you would have been asked to.]\n\(r.prompt)"
            self.brain.handle(prompt) { [weak self] reply in
                guard let self else { return done(reply) }
                self.orb.state = .idle
                let spoken = reply.components(separatedBy: "\n---").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? reply
                AppUI.shared.said(reply)
                self.say(spoken, sticky: true)
                if Sidecar.enabled { Sidecar.shared.send(["type": "say", "text": "\(r.title): \(spoken)"]) } else { self.speak("\(r.title): \(spoken)") {} }
                if r.notify, !AppWindow.shared.isKey { Notify.post("Wingsuit · \(r.title)", spoken) }
                self.markDone()
                done(reply)
            }
        }
        Routines.shared.start()
        openToAgents()

        // The overnight knowledge run waits for a quiet moment; a card the user approves runs
        // like a request they'd just made.
        Knowledge.shared.busy = { [weak self] in
            guard let self else { return true }
            return self.brain.busy || self.confirmWaiter != nil || (Sidecar.enabled && Sidecar.shared.sessionOpen)
        }
        Knowledge.shared.onChange = { AppUI.shared.knowledgeVersion += 1 }
        Knowledge.shared.start()
        AppUI.shared.onCard = { [weak self] card in self?.runCard(card) }

        // The pulse: updates by text while the user is away, replies by text back in.
        Pulse.shared.reply = { [weak self] text in self?.answerFromAfar(text) }
        Pulse.shared.working = { [weak self] in
            guard let self else { return false }
            return self.brain.busy || self.orb.state == .working || Ledger.shared.current?.status == "running"
        }
        Pulse.shared.speak = { [weak self] text in
            guard let self else { return }
            AppUI.shared.note(text)
            self.say(text, sticky: true)
            if Sidecar.enabled { Sidecar.shared.send(["type": "say", "text": text]) } else { self.speak(text) {} }
        }
        Pulse.shared.onChange = { AppUI.shared.knowledgeVersion += 1 }
        Pulse.shared.start()
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { Memory.shared.trail() } }
        Browser.shared.onStatus = { [weak self] on in
            AppUI.shared.chromeConnected = on
            if on { self?.say("Chrome helper connected") }
        }
        Browser.shared.start()
        log("permissions: \(Permissions.shared.summary)")
        watchEscape()
        if !UserDefaults.standard.bool(forKey: "welcomed") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { Welcome.shared.show() }
        } else if !Permissions.shared.allGranted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Permissions.shared.show() }
        }
        if DEBUG {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("ai.fyltre.wingsuit.say"), object: nil, queue: .main) { [weak self] note in
                guard let text = note.object as? String else { return }
                // Debug harness: "⌃⌥Space" stands in for the hotkey.
                if text == "⌃⌥Space" { self?.hotkeyPressed() }
                else if text == "▷ demo" { self?.runDemo() }
                else if text.hasPrefix("♪ ") { self?.speak(String(text.dropFirst(2))) {} }
                else if text.hasPrefix("▶ ") { Sidecar.shared.inject(URL(fileURLWithPath: String(text.dropFirst(2)))) }
                // "✎ words": typed instead of spoken, through the voice engine.
                else if text.hasPrefix("✎ ") { Sidecar.shared.userText(String(text.dropFirst(2))) }
                else if text == "☎︎ start" { Task { log("call notes: \(await CallNotes.shared.start())") } }
                else if text == "☎︎ stop" { Task { log("call notes: \(await CallNotes.shared.stop())") } }
                // "◎ setOrb('listening',0.6,0,false)" runs JavaScript in the character; "◎snap /path.png" saves a picture of it.
                // "◎welcome 2 /path.png": one step of the welcome screen, saved as a picture.
                else if text.hasPrefix("◎welcome "), case let a = text.split(separator: " "), a.count == 3 {
                    Welcome.shared.show(step: Int(a[1]) ?? 0)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Welcome.shared.snapshot(to: String(a[2])) }
                }
                else if text.hasPrefix("◎snap ") { self?.orb.snapshot(to: String(text.dropFirst(6))) }
                // "◎shot /path.png": the character as it is on screen, captured from the display.
                else if text.hasPrefix("◎shot ") {
                    guard let self else { return }
                    let path = String(text.dropFirst(6))
                    let frame = self.orbPanel.frame
                    let screen = self.orbPanel.screen ?? NSScreen.main
                    let screenID = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
                    let screenFrame = screen?.frame ?? .zero
                    Task {
                        do {
                            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                            guard let d = content.displays.first(where: { $0.displayID == screenID }) ?? content.displays.first else { return log("shot: no display") }
                            let config = SCStreamConfiguration()
                            // Panel frames have a bottom-left origin in global space; capture rects a top-left one within the display.
                            config.sourceRect = CGRect(x: frame.minX - screenFrame.minX, y: screenFrame.maxY - frame.maxY, width: frame.width, height: frame.height)
                            log("shot: display \(screenID) rect \(config.sourceRect)")
                            let scale = Int(screen?.backingScaleFactor ?? 2)
                            config.width = Int(frame.width) * scale
                            config.height = Int(frame.height) * scale
                            config.showsCursor = false
                            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: config)
                            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        } catch { log("shot: \(error)") }
                    }
                }
                else if text.hasPrefix("◎ ") { self?.orb.evalLog(String(text.dropFirst(2))) }
                else if text == "ℹ︎" {
                    guard let self else { return }
                    let w = self.status.button?.window
                    log("status item: visible=\(self.status.isVisible) window=\(w.map { "\($0.frame) visible=\($0.isVisible) occlusion=\($0.occlusionState.rawValue)" } ?? "nil") screens=\(NSScreen.screens.map { $0.frame })")
                }
                // "⚙ mode armour" / "⚙ state awake" / "⚙ badge done": set the character's Swift-side state directly.
                // "⚙ shot /path.png": the character's whole display, Wingsuit's own windows included.
                else if text.hasPrefix("⚙ ") {
                    guard let self else { return }
                    let parts = text.dropFirst(2).split(separator: " ", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { return }
                    switch parts[0] {
                    case "mode": self.orb.mode = parts[1]
                    // "⚙ showcase x": the tour of every look, as "show me your states" would start it.
                    case "showcase": log("showcase: \(self.moveCharacter("showcase"))")
                    // "⚙ window memory": open Wingsuit's window on a section.
                    case "window": AppWindow.shared.show(AppWindow.Section(rawValue: parts[1].capitalized))
                    case "badge": self.orb.badge = parts[1]
                    // "⚙ ask Shall I empty the Bin?": a question for the user, everywhere a real one would go (window, pulse, phone).
                    case "ask": self.showAsk(parts[1], answer: nil)
                    // "⚙ pulse test": one text to the user through Pulse's own send, result in the log.
                    case "pulse": if parts[1] == "test" { log("⚙ pulse test: \(Pulse.shared.send("Wingsuit here. This is what my updates look like.") ? "sent" : "failed")") }
                    case "context": try? snapshot().write(toFile: parts[1], atomically: true, encoding: .utf8)
                    // "⚙ point 400,300": as if the user had pointed at that screen point (bottom-left origin, points).
                    case "point":
                        let xy = parts[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                        if xy.count == 2 { Task { @MainActor in await Pointer.shared.pick(NSPoint(x: xy[0], y: xy[1])); log("⚙ point: \(Pointer.shared.contextLine() ?? "nothing")") } }
                    // "⚙ tool routine {"action":"list"}": one tool call inside the running app; the result goes to the log.
                    case "tool":
                        let bits = parts[1].split(separator: " ", maxSplits: 1).map(String.init)
                        let args = (bits.count == 2 ? try? JSONSerialization.jsonObject(with: Data(bits[1].utf8)) as? [String: Any] : nil) ?? [:]
                        Task { @MainActor in let (out, err) = await self.brain.execute(bits[0], args); log("⚙ tool \(bits[0])\(err ? " ERROR" : ""): \(out)") }
                    case "tray":
                        for (name, st) in [("idle", Marks.TrayState.idle), ("listening", .listening), ("working", .working), ("speaking", .speaking), ("paused", .paused), ("needs", .needsYou), ("error", .error), ("done", .done)] {
                            let img = Marks.menuBar(st)
                            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 72, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                            NSGraphicsContext.saveGraphicsState()
                            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                            NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 80, height: 72).fill()
                            img.draw(in: NSRect(x: 0, y: 0, width: 80, height: 72))
                            NSGraphicsContext.restoreGraphicsState()
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(parts[1])-\(name).png"))
                        }
                    // "⚙ knowledge all|notes|mail|calendar|messages|notifications|style": one run, now; result to the log.
                    case "knowledge":
                        Task { @MainActor in
                            let k = Knowledge.shared
                            let bits = parts[1].split(separator: " ").map(String.init)
                            if bits[0] == "style" { log("⚙ knowledge style: \(await k.learnStyle())") }
                            else { log("⚙ knowledge: \(await k.run(sources: Knowledge.Source(rawValue: bits[0]).map { [$0] }, hours: bits.count > 1 ? Int(bits[1]) ?? 26 : 26))") }
                        }
                    // "⚙ hand Calculator|7": click an item by label in an app with Wingsuit's own pointer, then log the
                    // app's static texts, window and caret, to see whether the click landed without the app coming forward.
                    case "hand":
                        let bits = parts[1].split(separator: "|", maxSplits: 1).map(String.init)
                        guard bits.count == 2, let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == bits[0] }) else { return log("⚙ hand: no app") }
                        Task { @MainActor in
                            var r = ""
                            // "@x,y" clicks a screen point (top-left origin) straight through Wingsuit's own pointer.
                            if bits[1].hasPrefix("@"), case let xy = bits[1].dropFirst().split(separator: ",").compactMap({ Double($0) }), xy.count == 2 {
                                await Hand.click(CGPoint(x: xy[0], y: xy[1]), pid: app.processIdentifier)
                                r = "clicked @\(xy[0]),\(xy[1]) (window \(Hand.window(at: CGPoint(x: xy[0], y: xy[1]), pid: app.processIdentifier).map(String.init) ?? "none"))"
                            } else {
                                _ = await AppControl.shared.list(app)
                                guard let i = AppControl.shared.index(label: bits[1]) else { return log("⚙ hand: no item “\(bits[1])”") }
                                r = await AppControl.shared.clickCentre(i)
                            }
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            func a(_ el: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(el, k as CFString, &v) == .success ? v : nil }
                            func texts(_ el: AXUIElement, _ depth: Int, _ out: inout [String]) {
                                if out.count > 6 || depth > 14 { return }
                                if a(el, kAXRoleAttribute) as? String == "AXStaticText", let v = a(el, kAXValueAttribute) as? String, !v.isEmpty { out.append(v) }
                                for c in (a(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { texts(c, depth + 1, &out) }
                            }
                            var out: [String] = []
                            let root = AXUIElementCreateApplication(app.processIdentifier)
                            texts(root, 0, &out)
                            let title = (a(root, kAXFocusedWindowAttribute)).flatMap { a($0 as! AXUIElement, kAXTitleAttribute) as? String } ?? "?"
                            var caret = "?"
                            if let el = a(root, kAXFocusedUIElementAttribute), let rv = a(el as! AXUIElement, kAXSelectedTextRangeAttribute) {
                                var range = CFRange(); AXValueGetValue(rv as! AXValue, .cfRange, &range); caret = "\(range.location),\(range.length)"
                            }
                            log("⚙ hand: \(r) · front now \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") · window “\(title)” · caret \(caret) · texts \(out)")
                        }
                    case "state":
                        let states: [String: OrbState] = ["idle": .idle, "awake": .awake, "working": .working, "paused": .paused, "error": .error]
                        if let s = states[parts[1]] { self.orb.state = s }
                    case "shot":
                        let id = Vision.characterDisplay
                        Task {
                            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                                  let d = content.displays.first(where: { $0.displayID == id }) else { return log("⚙ shot: no display") }
                            let config = SCStreamConfiguration()
                            config.width = d.width; config.height = d.height; config.showsCursor = false
                            if let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: config) {
                                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: parts[1]))
                                log("⚙ shot wrote \(parts[1])")
                            }
                        }
                    default: break
                    }
                }
                // "⏺ start /path.mov" / "⏺ stop": record the character's display, with Wingsuit's voice and the mic.
                else if text.hasPrefix("⏺ ") {
                    let arg = String(text.dropFirst(2))
                    Task { @MainActor in
                        if arg == "stop" { await Recorder.shared.stop() } else if arg.hasPrefix("start ") { await Recorder.shared.start(URL(fileURLWithPath: String(arg.dropFirst(6)))) }
                    }
                }
                // "⇢ other screen": move the character as a voice command would.
                else if text.hasPrefix("⇢ ") { log("move: \(self?.moveCharacter(String(text.dropFirst(2))) ?? "")") }
                // "📷 /path.jpg": what a screenshot tool call would show right now.
                else if text.hasPrefix("📷 ") {
                    let path = String(text.dropFirst(2))
                    Task { @MainActor in
                        guard let self else { return }
                        let r = await self.brain.executeComputer("screenshot", [:])
                        if let b64 = r.image, let data = Data(base64Encoded: b64) { try? data.write(to: URL(fileURLWithPath: path)); log("📷 wrote \(path)") } else { log("📷 failed: \(r.text ?? "")") }
                    }
                }
                // "▣ live /path.png": open the window on that section and save a picture of it.
                else if text.hasPrefix("▣ ") {
                    var parts = text.dropFirst(2).split(separator: " ", maxSplits: 1).map(String.init)
                    // "light:voice" previews the light appearance.
                    if let first = parts.first, first.hasPrefix("light:") || first.hasPrefix("dark:") {
                        AppWindow.shared.appearance(light: first.hasPrefix("light:"))
                        parts[0] = String(first.split(separator: ":").last ?? "")
                    }
                    let section = AppWindow.Section.allCases.first { $0.rawValue.lowercased() == parts.first?.lowercased() }
                    AppWindow.shared.show(section)
                    if parts.count == 2 { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { AppWindow.shared.snapshot(to: parts[1]) } }
                }
                else { self?.run(text) }
            }
        }

        // Right Option held = talk without the wake word. Global key monitoring needs Accessibility,
        // which typing needs anyway; the local monitor covers clicks on the orb's own panels.
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in self?.flags(e) }
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.flags(e)
            return e
        }
        hotkey.onPress = { [weak self] in self?.hotkeyPressed() }
        hotkey.onRelease = { [weak self] in self?.hotkeyReleased() }
        // ⌥⇧Space: point at something on screen, then say what to do with it.
        pointKey.onPress = { [weak self] in
            guard let self else { return }
            Pointer.shared.onPicked = { [weak self] p in
                guard let self else { return }
                self.say("Got it. What about this?", sticky: true)
                if !self.manualActive { self.manualToggle() }
            }
            Pointer.shared.begin()
        }
        // Carbon's optionKey | shiftKey.
        if pointKey.register(modifiers: UInt32(0x0800 | 0x0200), id: 2) { log("hotkey ⌥⇧Space registered (point at something)") }
        let hotkeyOK = hotkey.register()
        log(hotkeyOK ? "hotkey ⌃⌥Space registered" : "hotkey ⌃⌥Space unavailable (taken by another app?)")
        say(hotkeyOK ? "Hold ⌃⌥Space and talk, or tap it once. Try: open Slack · switch to Chrome · type hello" : "⌃⌥Space is taken by another app; hold right ⌥ or click the orb to talk.")
    }

    func flags(_ e: NSEvent) {
        guard e.keyCode == 61 else { return }
        let down = e.modifierFlags.contains(.option)
        if down, !hotkeyDown {
            hotkeyDown = true
            listener.beginManual()
            say("Listening…", sticky: true)
        } else if !down, hotkeyDown {
            hotkeyDown = false
            listener.endManual()
        }
    }

    var manualActive = false
    func manualToggle() {
        if !listener.running { return togglePause() }
        if Sidecar.enabled { return sidecarHotkey() }
        listener.listenFor(10, fresh: true, direct: true)
        earcon("Tink")
        say("Listening… just say it", sticky: true)
    }

    @objc func useInstant() { claudeOnly = false; say("⚡ Instant + Claude: known commands run instantly") }
    @objc func useClaude() { claudeOnly = true; say("✦ Claude for everything: Claude handles every request") }

    @objc func showPermissions() { Permissions.shared.show() }

    @objc func openWindow() { AppWindow.shared.show() }

    // The app menu, shown when Wingsuit is the front app: ⌘, opens the window, ⌘W closes it, and the
    // Edit menu gives the window's text fields copy and paste.
    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Wingsuit", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openWindow), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Wingsuit", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Wingsuit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem(); appItem.submenu = appMenu; main.addItem(appItem)

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem(); editItem.submenu = edit; main.addItem(editItem)

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let windowItem = NSMenuItem(); windowItem.submenu = window; main.addItem(windowItem)
        return main
    }

    // Right-click on the Dock icon.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Wingsuit", action: #selector(openWindow), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let talk = NSMenuItem(title: "Talk", action: #selector(dockTalk), keyEquivalent: "")
        talk.target = self
        menu.addItem(talk)
        let pause = NSMenuItem(title: pauseItem.title, action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        return menu
    }
    @objc private func dockTalk() { hotkeyPressed() }

    // MARK: Moving the character

    // "Come here", "go to the top right", "go to the other screen", "hide": the window glides there
    // while the character leans into the move and lands with a little squash.
    func moveCharacter(_ place: String) -> String {
        let p = place.lowercased().trimmingCharacters(in: .whitespaces)
        if p == "settings" { AppWindow.shared.show(); return "Here's my window." }
        if p == "showcase" { orb.eval("showcase()"); return "Here's every look I have." }
        let size = orbPanel.frame.size
        let current = orbPanel.screen ?? NSScreen.main ?? NSScreen.screens[0]
        var screen = current
        var origin: NSPoint
        var said: String
        func corner(_ sc: NSScreen, _ which: String) -> NSPoint {
            let f = sc.visibleFrame
            let x = which.contains("left") ? f.minX + 12 : f.maxX - size.width - 12
            let y = which.contains("top") ? f.maxY - size.height - 12 : f.minY + 12
            return NSPoint(x: x, y: y)
        }
        switch p {
        case "hide":
            orbPanel.orderOut(nil); bubble.orderOut(nil)
            return "Out of the way. Say “come back” when you want me."
        case "show":
            applyLook()
            orb.celebrate()
            return "Here I am."
        case "cursor", "mouse", "here":
            let m = NSEvent.mouseLocation
            screen = NSScreen.screens.first { $0.frame.contains(m) } ?? current
            origin = NSPoint(x: m.x + 28, y: m.y - size.height / 2)
            said = "Coming."
        case "top left", "top right", "bottom left", "bottom right":
            origin = corner(current, p)
            said = "Moving to the \(p)."
        case "other screen", "other display", "other monitor", "next screen":
            guard let other = NSScreen.screens.first(where: { $0 != current }) else { return "There's only one screen." }
            screen = other
            origin = corner(other, "bottom right")
            said = "Over to \(other.localizedName)."
        case "window", "beside window", "next to window":
            guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != Bundle.main.bundleIdentifier,
                  let c = AppControl.shared.windowCentre(front) else { return "I can't find a window to sit by." }
            // Accessibility points have a top-left origin; find the window's screen and sit to its right.
            let total = NSScreen.screens.map { $0.frame.maxY }.max() ?? 0
            let centre = NSPoint(x: c.x, y: total - c.y)
            screen = NSScreen.screens.first { $0.frame.contains(centre) } ?? current
            let ax = AXUIElementCreateApplication(front.processIdentifier)
            var win: AnyObject?, posV: AnyObject?, sizeV: AnyObject?
            var pos = CGPoint.zero, wsize = CGSize.zero
            if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win) == .success, let w = win,
               AXUIElementCopyAttributeValue(w as! AXUIElement, kAXPositionAttribute as CFString, &posV) == .success,
               AXUIElementCopyAttributeValue(w as! AXUIElement, kAXSizeAttribute as CFString, &sizeV) == .success {
                AXValueGetValue(posV as! AXValue, .cgPoint, &pos); AXValueGetValue(sizeV as! AXValue, .cgSize, &wsize)
            }
            let right = NSPoint(x: pos.x + wsize.width + 8, y: total - pos.y - size.height - 8)
            origin = right.x + size.width <= screen.visibleFrame.maxX ? right : NSPoint(x: pos.x - size.width - 8, y: right.y)
            said = "Right here by \(front.localizedName ?? "it")."
        default:
            if p.hasPrefix("screen:") || p.hasPrefix("display:") {
                let name = String(p.split(separator: ":", maxSplits: 1).last ?? "").trimmingCharacters(in: .whitespaces)
                guard let sc = NSScreen.screens.first(where: { $0.localizedName.lowercased().contains(name) }) ?? (name.contains("main") || name.contains("built") || name.contains("laptop") ? NSScreen.main : nil) else {
                    return "I don't know a screen called \(name). I can see: \(NSScreen.screens.map(\.localizedName).joined(separator: ", "))."
                }
                screen = sc
                origin = corner(sc, "bottom right")
                said = "Over to \(sc.localizedName)."
            } else {
                return "I can go to the cursor, a corner, the other screen, or beside this window."
            }
        }
        let f = screen.visibleFrame
        origin.x = min(max(f.minX, origin.x), f.maxX - size.width)
        origin.y = min(max(f.minY, origin.y), f.maxY - size.height)
        let from = orbPanel.frame.origin
        let dx = origin.x - from.x, dy = origin.y - from.y
        let distance = hypot(dx, dy)
        let duration = min(1.1, max(0.35, distance / 1600))
        applyLook()
        orb.eval(String(format: "travel(%.2f, %.2f, %.2f)", dx == 0 ? 0 : (dx > 0 ? 1 : -1), dy == 0 ? 0 : (dy > 0 ? -1 : 1), duration))
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            orbPanel.animator().setFrame(NSRect(origin: origin, size: size), display: true)
        } completionHandler: { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(NSStringFromPoint(self.orbPanel.frame.origin), forKey: "orbOrigin")
            characterLocation = NSPoint(x: self.orbPanel.frame.midX, y: self.orbPanel.frame.midY)
            self.bubble.orderOut(nil)
        }
        return said
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        AppWindow.shared.show()
        return false
    }

    // A question in the window too, with buttons when the built-in engine is waiting for the
    // answer; and a notification if nobody answers for a while.
    // Work finished while the user was elsewhere: the tick stays on the character until they're back.
    // Words from the phone page or a text: an answer to the open question, else a new request.
    func answerFromAfar(_ text: String) {
        if let answer = AppUI.shared.ask?.answer {
            answer(text)
            AppUI.shared.ask = nil
        } else if Sidecar.enabled {
            AppUI.shared.heard(text)
            Sidecar.shared.userText(text)
        } else if let w = confirmWaiter {
            confirmWaiter = nil
            w(text)
        } else {
            AppUI.shared.heard(text)
            orb.state = .working
            brain.handle(text) { [weak self] reply in
                guard let self else { return }
                self.orb.state = .idle
                AppUI.shared.said(reply)
                self.say(reply.components(separatedBy: "\n---").first ?? reply, sticky: true)
                self.markDone()
            }
        }
    }

    // Claude Code and friends, asking through `Wingsuit --mcp`. One job at a time, in plain sight.
    func openToAgents() {
        Agents.open { [weak self] request in
            await withCheckedContinuation { c in
                Task { @MainActor in
                    guard let self else { return c.resume(returning: "Wingsuit is shutting down.") }
                    self.agentAsks(request) { c.resume(returning: $0) }
                }
            }
        }
    }
    private func agentAsks(_ request: [String: Any], _ done: @escaping (String) -> Void) {
        if request["stop"] != nil {
            guard agentJob != nil else { return done("Nothing of yours is running.") }
            brain.cancel()
            agentDone("Stopped, as you asked.")
            return done("Stopped.")
        }
        if request["status"] != nil { return done(agentJob.map { "Working on: \($0)" } ?? (agentLast.isEmpty ? "Free. Nothing done for you yet." : "Free. Last job: \(agentLast)")) }
        guard let task = request["do"] as? String else { return done("Nothing asked.") }
        let who = request["from"] as? String ?? "an AI tool"
        guard !InputGuard.screenLocked else { return done("The Mac is locked, so Wilco can't work on it. Try again when the user is back.") }
        guard !brain.busy, agentJob == nil, confirmWaiter == nil, !jobRunning, !(Sidecar.enabled && Sidecar.shared.sessionOpen) else { return done("Wilco is busy with the user just now. Try again in a minute.") }
        agentJob = String(task.prefix(200))
        agentAnswer = done
        orb.state = .working
        AppUI.shared.heard("\(who): \(task)")
        say("\(who) asked: \(task.prefix(80))", sticky: true)
        commandLog("asked by \(who): \(task.prefix(200))")
        // Their side gives up after a few minutes; the job carries on, and status says how it went.
        DispatchQueue.main.asyncAfter(deadline: .now() + 240) { [weak self] in
            guard let self, self.agentJob == String(task.prefix(200)), let a = self.agentAnswer else { return }
            self.agentAnswer = nil
            a("Still working on it. Ask wingsuit_status in a minute.")
        }
        brain.handle(Agents.prompt(task, from: who), guest: true) { [weak self] reply in
            AppUI.shared.said(reply)
            self?.say(reply.components(separatedBy: "\n---").first ?? reply)
            self?.agentDone(redactSecrets(reply))
        }
    }
    private func agentDone(_ reply: String) {
        guard agentJob != nil else { return }
        agentJob = nil
        agentLast = reply
        orb.state = .idle
        markDone()
        agentAnswer?(reply)
        agentAnswer = nil
    }

    // One overnight card the user said yes to, in the window or by voice.
    func runCard(_ card: Knowledge.Card) {
        let prompt = Knowledge.prompt(for: card)
        AppUI.shared.heard("Card: \(card.title)")
        if Sidecar.enabled && Sidecar.shared.sessionOpen {
            Sidecar.shared.userText(prompt)
            return
        }
        orb.state = .working
        brain.handle(prompt) { [weak self] reply in
            guard let self else { return }
            self.orb.state = .idle
            let spoken = reply.components(separatedBy: "\n---").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? reply
            AppUI.shared.said(reply)
            self.say(spoken, sticky: true)
            if Sidecar.enabled { Sidecar.shared.send(["type": "say", "text": spoken]) } else { self.speak(spoken) {} }
            self.markDone()
        }
    }

    func markDone() {
        let mouse = NSEvent.mouseLocation
        guard !AppWindow.shared.isKey, !orbPanel.frame.insetBy(dx: -40, dy: -40).contains(mouse) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.orb.state == .idle else { return }
            self.orb.badge = "done"
        }
    }

    var demoing = false
    private var agentJob: String?
    private var agentLast = ""
    private var agentAnswer: ((String) -> Void)?
    private var popPanel: Panel?
    private var popAnswer: ((String) -> Void)?

    func showCard(_ question: String, answer: @escaping (String) -> Void) -> NSPanel {
        let access = question.hasPrefix("Can I work in ")
        let app = access ? String(question.dropFirst(14)).replacingOccurrences(of: " from now on?", with: "") : ""
        let card = PopCard(title: access ? "Let Wingsuit work in \(app)?" : question,
                           detail: access ? "It can press, type and use the mouse there. You'll only be asked once." : "Nothing happens until you answer.",
                           yes: access ? "Allow" : "Yes", no: access ? "Don't Allow" : "No") { answer($0) }
        let host = FirstClickView(rootView: card)
        let size = host.fittingSize
        let v = (NSScreen.screens.first { $0.frame.intersects(orbPanel.frame) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let p = floatingPanel(NSRect(x: v.midX - size.width / 2, y: v.maxY - size.height - 18, width: size.width, height: size.height))
        p.hasShadow = true
        p.contentView = host
        p.orderFrontRegardless()
        popPanel = p
        earcon("Tink")
        log("pop-up: \(question)")
        return p
    }

    // The question as a small card with two buttons. The step that needs it waits right here, so a
    // click (or a spoken yes) carries straight on. Nothing is said unless nobody is there to see it.
    func popUp(_ question: String) async -> String {
        popAnswer?("")   // one at a time
        let p = showCard(question) { [weak self] in self?.popAnswer?($0) }
        Sidecar.shared.asking(true)
        if VoiceRegister.current().kind == .away { Sidecar.shared.send(["type": "say", "text": question]) }
        let said: String = await withCheckedContinuation { c in
            var done = false
            let finish: (String) -> Void = { [weak self] a in
                guard !done else { return }
                done = true
                self?.popAnswer = nil
                c.resume(returning: a)
            }
            popAnswer = finish
            Sidecar.shared.onAnswer = finish
            showAsk(question) { finish($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { finish("") }
        }
        Sidecar.shared.asking(false)
        p.orderOut(nil)
        if popPanel === p { popPanel = nil }
        AppUI.shared.ask = nil
        log("pop-up answered: \(said.isEmpty ? "no answer" : said)")
        return said
    }

    func showAsk(_ question: String, answer: ((String) -> Void)?) {
        let ask = AppUI.Ask(question: question, answer: answer)
        AppUI.shared.ask = ask
        Pulse.shared.needsYou(question)
        // Like a permission prompt: the Dock icon bounces once if Wingsuit isn't in front.
        if !AppWindow.shared.isKey { NSApp.requestUserAttention(.informationalRequest) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            guard Notify.needsYou, AppUI.shared.ask?.at == ask.at, !AppWindow.shared.isKey else { return }
            Notify.post("Wingsuit needs you", question)
        }
    }

    @objc func toggleCloud(_ item: NSMenuItem) {
        listener.useCloud.toggle()
        UserDefaults.standard.set(listener.useCloud, forKey: "cloudEars")
        item.state = listener.useCloud ? .on : .off
        say(listener.useCloud ? "Using ElevenLabs Scribe for requests (only while you talk to me)." : "On-device recognition only.")
    }

    @objc func toggleVoiceProcessing(_ item: NSMenuItem) {
        listener.voiceProcessing.toggle()
        UserDefaults.standard.set(listener.voiceProcessing, forKey: "voiceProcessing")
        item.state = listener.voiceProcessing ? .on : .off
        listener.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.listener.start() }
        say(listener.voiceProcessing ? "Voice processing on: less noise and echo, may miss distant speech." : "Voice processing off: raw mic with my own gain, better at a distance.")
    }

    // macOS's own Mic Mode picker (Standard / Voice Isolation / Wide Spectrum) for apps using the mic.
    @objc func showMicModes() { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }

    @objc func toggleWakeWord() {
        listener.wakeWordOn.toggle()
        UserDefaults.standard.set(listener.wakeWordOn, forKey: "wakeWordOn")
        wakeItem?.state = listener.wakeWordOn ? .on : .off
        say(listener.wakeWordOn ? "Listening for “Hey Wilco” as well as ⌃⌥Space." : "“Hey Wilco” off. Hold or tap ⌃⌥Space to talk.")
    }

    // ⌃⌥Space: held = talk until released; tapped = hands-free for one request. Pressing it while
    // Wingsuit is talking cuts it off.
    // With the voice engine: a tap opens a hands-free session (it closes itself when you go quiet);
    // a tap while Wingsuit talks or thinks stops it and listens.
    func sidecarHotkey() {
        let s = Sidecar.shared
        log("hotkey (voice engine): connected=\(s.connected) session=\(s.sessionOpen) playing=\(s.player.isPlaying)")
        guard s.connected else { return say(Sidecar.missing ?? "The voice engine is still starting…") }
        if s.sessionOpen, s.player.isPlaying || orb.state == .working || brain.busy {
            s.interrupt()
            brain.cancel()
        }
        s.openSession()
        earcon("Tink")
        orb.state = .awake
        say("Listening…", sticky: true)
    }

    func startSidecar() {
        let s = Sidecar.shared
        s.execute = { [weak self] name, input in
            guard let self else { return ("Wingsuit is shutting down.", true) }
            return await self.brain.execute(name, input)
        }
        s.executeComputer = { [weak self] member, input in
            guard let self else { return ("Wingsuit is shutting down.", nil, true) }
            let r = await self.brain.executeComputer(member, input)
            if member == "screenshot", let image = r.image { AppUI.shared.screen(image) }
            else if member != "zoom", member != "cursor_position" { AppUI.shared.step(member.replacingOccurrences(of: "_", with: " ")) }
            return r
        }
        // No model for the things that don't need one: a learnt shortcut, or a built-in command
        // like "open Safari" or "next tab". The sidecar asks before every request.
        s.instant = { [weak self] text in
            guard let self else { return nil }
            if let sc = Shortcuts.shared.match(text) {
                return { [weak self] in
                    guard let self else { return "" }
                    for step in sc.tools {
                        let (out, failed) = await self.brain.execute(step.name, step.inputDict)
                        if failed {
                            Shortcuts.shared.forget(sc.key)
                            return "That didn't work this time: \(out)"
                        }
                    }
                    Shortcuts.shared.bump(sc.key)
                    return sc.reply
                }
            }
            // "Stop" while the hands are working.
            if self.jobRunning, text.lowercased().range(of: "^\\W*(stop|cancel|wait|never ?mind|no)\\b", options: .regularExpression) != nil {
                return { [weak self] in self?.brain.cancel(); return "Stopped" }
            }
            guard !self.claudeOnly else { return nil }
            if let app = Brain.directJob(text) {
                return { [weak self] in
                    guard let self else { return "" }
                    let (out, _) = await self.runJob(text, app)
                    // "Stop" has already been answered.
                    return out.isEmpty ? "Done" : out == "Stopped." ? "say:" : "say:" + out
                }
            }
            let cmd = parse(text)
            switch cmd {
            case .type: return nil
            case _ where !reflex(cmd): return nil
            default:
                return { await withCheckedContinuation { c in execute(cmd) { c.resume(returning: $0) } } }
            }
        }
        s.job = { [weak self] task, app in await self?.runJob(task, app) ?? ("", true) }
        s.onQuiet = { [weak self] text in
            self?.earcon("Tink")
            self?.orb.celebrate()
            log("quiet: \(text.isEmpty ? "done" : text)")
            if !text.isEmpty { self?.say(text); AppUI.shared.said(text) } else { self?.say("Wilco ✓") }
        }
        s.onTurnDone = { [weak self] text, tools, reply in
            Shortcuts.shared.record(text: text, tools: tools, reply: reply)
            self?.brain.endTurn()
            self?.orb.mode = "none"
            self?.orb.gaze = .zero
            if !tools.isEmpty { self?.orb.celebrate(); self?.markDone() }
            if Notify.done, tools.count >= 2, !AppWindow.shared.isKey { Notify.post("Wingsuit finished", reply) }
        }
        // The old engine's speech path must stay quiet: the sidecar speaks for Wingsuit now.
        brain.onSentence = { _ in }
        brain.onProgress = { [weak self] text in
            self?.say(text, sticky: true)
            AppUI.shared.step(text)
        }
        s.onCancel = { [weak self] in self?.popAnswer?(""); self?.brain.cancel(); Guide.stop() }
        s.context = { snapshot() }
        s.onTranscript = { [weak self] text, final in
            self?.say(text, sticky: true)
            if final {
                Memory.shared.record("heard", text)
                AppUI.shared.heard(text)
            }
        }
        s.onBot = { [weak self] text in
            self?.say(text)
            Memory.shared.record("said", text)
            AppUI.shared.said(text)
            // Wingsuit asking for a go-ahead in its own words counts as a question to answer: the
            // phone's lock screen and the window get Yes and No for it, and a yes comes back as words.
            let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.hasSuffix("?"), AppUI.shared.ask == nil,
               q.range(of: "shall i|can i|should i|want me to|your (ok|yes|go-ahead)|go ahead|ok to|okay to|may i|need your|allow me", options: [.regularExpression, .caseInsensitive]) != nil {
                self?.showAsk(q, answer: nil)
            }
        }
        s.onDetail = { [weak self] text in self?.say(text, sticky: true) }
        s.onState = { [weak self] value in
            guard let self else { return }
            switch value {
            case "thinking":
                self.orb.state = .working
                self.say("On it…", sticky: true)
            case "hearing", "speaking", "listening":
                self.orb.state = .awake
            default:
                break
            }
        }
        s.onIdle = { [weak self] in
            self?.orb.state = .idle
            self?.orb.mode = "none"
            self?.orb.gaze = .zero
            AppUI.shared.ask = nil
            AppUI.shared.note("Session ended")
            self?.earcon("Pop")
            self?.say("Stopped listening (tap ⌃⌥Space to carry on)")
            // Session over: fold anything lasting into what Wingsuit knows about the user.
            Memory.shared.distil(since: s.lastOpenAt)
        }
        Memory.shared.onLearnt = { [weak self] news in
            self?.say(news)
            AppUI.shared.note(news)
        }
        s.onConnected = { [weak self] on in
            self?.say(on ? "Voice engine ready" : "Voice engine disconnected, reconnecting…")
            AppUI.shared.engineConnected = on
        }
        let system = systemPrompt() + """

            - Every word you write is spoken aloud: never write thoughts, plans, notes to yourself or what you're about to do. The app says "On it" by itself when a job takes a while. Use tools without a word, then say the outcome in one or two sentences: no lists, no markdown.
            - Never ask for permission or an OK, and never mention needing one. When a step needs it, the tool shows the user a pop-up and waits for the answer by itself. Call the tool; if the result says they said no, don't do it.
            - Never announce an action or say that one needs an OK: call the tool in the same turn. Words alone do nothing, and the user is left waiting. Only a tool result can say an OK is needed.
            - What's on screen right now is in this prompt under [Context now]. A result that says the user spoke while a step ran means it was done: never tell them it was cancelled.
            - If they speak while you're part-way through a job and it isn't "stop" or a new job, take in what they said and finish the rest.
            - The microphone also picks up other people and the television. Act on the part meant for you and say nothing about the rest: never remark on garbled or unrelated words.
            - When the user asks for something to be done (open, close, play, switch, minimise) and one call finishes it, set last: true on that call: they can see it happen, so nothing is said and your turn ends there. With several steps, set it only on the final one. Never set it when they asked a question, when you still need to read the result, or when they need to know something.
            """
        let voice = ["system", "george"].contains(speaker.voiceId) ? VOICES[4].id : speaker.voiceId
        // No separate confirm tool here: every risky tool asks by itself, and a confirm first would
        // make the user say yes twice. The computer toolset goes across as a provider tool.
        let tools = TOOLS.filter { $0["name"] != nil && $0["name"] as? String != "confirm" }
        let toolsets = TOOLS.filter { $0["name"] == nil }
        let onlyMe = UserDefaults.standard.object(forKey: "onlyMe") as? Bool ?? true
        s.start(config: ["provider": LLM.provider.name, "base_url": LLM.provider.base, "key_name": LLM.provider.keyName, "model": MODEL, "voice_id": voice, "system": system, "tools": Replies.marked(tools), "custom_tools": toolsets, "idle_seconds": 8, "only_me": onlyMe])
    }

    @objc func pickAutonomy(_ item: NSMenuItem) {
        Policy.autonomy = Autonomy.allCases[item.tag]
        for i in item.menu?.items ?? [] { i.state = i.tag == item.tag ? .on : .off }
        say(Policy.autonomy.title)
    }

    @objc func showSecrets() { Vault.showManager() }

    // MARK: Apps Wingsuit may work in

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === appsMenu else { return }
        menu.removeAllItems()
        let modes: [(AppControlMode, String)] = [
            (.background, "Work in the background; ask before taking over the screen"),
            (.full, "Full control: take over the screen when needed, without asking"),
        ]
        for (tag, (mode, title)) in modes.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(pickAppMode(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = AppPolicy.mode == mode ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let allowed = AppPolicy.allowed.sorted { $0.value < $1.value }
        let denied = AppPolicy.denied.sorted { $0.value < $1.value }
        if allowed.isEmpty, denied.isEmpty {
            let none = NSMenuItem(title: "No apps approved yet: Wingsuit asks the first time it works in one", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for (id, name) in allowed {
            let item = NSMenuItem(title: "\(name) (approved; click to ask again)", action: #selector(forgetApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = .on
            menu.addItem(item)
        }
        for (id, name) in denied {
            let item = NSMenuItem(title: "\(name) (blocked; click to unblock)", action: #selector(forgetApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let block = NSMenuItem(title: "Block an app…", action: #selector(blockApp), keyEquivalent: "")
        block.target = self
        menu.addItem(block)
        let forget = NSMenuItem(title: "Forget all app approvals", action: #selector(forgetAllApps), keyEquivalent: "")
        forget.target = self
        menu.addItem(forget)
    }

    @objc func pickAppMode(_ item: NSMenuItem) {
        AppPolicy.mode = item.tag == 0 ? .background : .full
        say(item.tag == 0 ? "I'll work in the background and ask before taking over the screen." : "Full control: I'll take over the screen when needed, without asking.")
    }

    @objc func forgetApp(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        AppPolicy.forget(id)
    }

    @objc func blockApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose an app Wingsuit must never work in"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        AppPolicy.block(id, name: Apps.shared.displayName(url))
        say("I won't work in \(Apps.shared.displayName(url)).")
    }

    @objc func forgetAllApps() {
        AppPolicy.forgetAll()
        say("Forgotten. I'll ask again before working in each app.")
    }

    @objc func toggleOnlyMe(_ item: NSMenuItem) {
        let now = !((UserDefaults.standard.object(forKey: "onlyMe") as? Bool) ?? true)
        UserDefaults.standard.set(now, forKey: "onlyMe")
        item.state = now ? .on : .off
        if Sidecar.enabled { Permissions.shared.restart() }
    }

    @objc func toggleCallNotes(_ item: NSMenuItem) {
        Task { @MainActor in
            let notes = CallNotes.shared
            let reply = notes.active ? await notes.stop() : await notes.start()
            item.title = notes.active ? "Stop the call notes" : "Take notes on this call"
            self.say(reply)
        }
    }

    @objc func toggleSidecar(_ item: NSMenuItem) {
        Sidecar.enabled.toggle()
        Permissions.shared.restart()
    }

    func hotkeyPressed() {
        if !listener.running { return togglePause() }
        if Sidecar.enabled { return sidecarHotkey() }
        if speaker.isSpeaking || brain.busy {
            speaker.stop()
            if confirmWaiter == nil { brain.cancel() }
        }
        listener.beginManual()
        earcon("Tink")
        say("Listening…", sticky: true)
    }

    // Short sounds so you know without looking: it's listening / it has your request.
    func earcon(_ name: String) {
        let sound = NSSound(named: NSSound.Name(name))
        sound?.volume = 0.35
        sound?.play()
    }

    func hotkeyReleased() {
        if Sidecar.enabled { return }
        listener.endManual()
        say("Listening… I'll go when you stop talking", sticky: true)
    }

    @objc func toggleConversation() {
        conversing.toggle()
        say(conversing ? "Follow-ups without “Hey Wilco” for a few seconds after each answer." : "Only “Hey Wilco”, the orb or right ⌥ will get my attention.")
    }

    // Keep listening after a reply only when conversation mode is on and the chain isn't used up.
    func followUpWindow() {
        if conversing, listener.followUps < MAX_FOLLOW_UPS {
            listener.listenFor(CONVERSATION)
        } else {
            listener.endConversation()
        }
    }

    @objc func pickVoice(_ item: NSMenuItem) {
        speaker.voiceId = VOICES[item.tag].id
        for i in item.menu?.items ?? [] { i.state = i.tag == item.tag ? .on : .off }
        let name = VOICES[item.tag].name.components(separatedBy: " ·").first ?? "this"
        answer(VOICES[item.tag].id == "system" ? "This is the Mac's own voice." : "Hi, I'm \(name). This is how I'll sound.")
    }

    @objc func togglePause() {
        if listener.running {
            listener.stop()
            pauseItem.title = "Resume listening"
            say("Paused. Click the orb to resume.")
        } else {
            listener.start()
            pauseItem.title = "Pause listening"
            say("Listening for “Hey Wilco”")
        }
    }

    func run(_ text: String, source: Source = .wake) {
        manualActive = false
        startedAt = Date()
        Memory.shared.record("heard", text)
        AppUI.shared.heard(text)
        if source == .manual { earcon("Pop") }
        // A long monologue in a follow-up window is almost always people talking nearby.
        if source == .followUp, confirmWaiter == nil, text.split(separator: " ").count > 40 {
            log("ignored long follow-up (\(text.split(separator: " ").count) words)")
            listener.endConversation()
            return
        }
        followUpSource = source
        log("command: \(text) → \(parse(text))")
        if source == .followUp, confirmWaiter == nil, !decided {
            Task { @MainActor in
                let verdict = await self.addressedToMe(text)
                if verdict == .someoneElse {
                    self.say("Didn't sound like that was for me. Press ⌃⌥Space if it was.")
                    return self.listener.endConversation()
                }
                if verdict == .acknowledgement {
                    self.say("👍")
                    return self.followUpWindow()
                }
                self.decided = true
                self.run(text, source: source)
                self.decided = false
            }
            return
        }
        let lower = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if let w = confirmWaiter {
            confirmWaiter = nil
            AppUI.shared.ask = nil
            return w(text)
        }
        if lower.range(of: "^(thanks|thank you|cheers)?[, ]*(that'?s all|that is all|goodbye|bye( wilco)?|stop listening|go to sleep|we'?re done)\\b", options: .regularExpression) != nil {
            speaker.say("Okay. Say Hey Wilco when you need me.") { [weak self] in self?.listener.endConversation() }
            return say("Say “Hey Wilco” when you need me.")
        }
        if lower.range(of: "^(stop|cancel|never ?mind|shut up|quiet)\\b", options: .regularExpression) != nil {
            brain.cancel()
            speaker.stop()
            orb.state = .idle
            return say("Stopped.")
        }
        if lower.range(of: "\\b(claude|clawed|cloud|claud|clod|cloth) mode\\b|claude for everything|\\buse claude\\b", options: .regularExpression) != nil {
            claudeOnly = true
            return answer("Claude mode on. Claude will handle everything.")
        }
        if lower.range(of: "\\b(instant|fast|quick) mode\\b", options: .regularExpression) != nil {
            claudeOnly = false
            return answer("Instant mode on. Known commands run straight away.")
        }
        if brain.busy {
            say("Still working… say “stop” to cancel", sticky: true)
            return listener.listenFor(60)
        }
        let cmd = parse(text)
        guard !claudeOnly, reflex(cmd) else { return think(text) }
        orb.state = .working
        execute(cmd) { [weak self] result in
            guard let self else { return }
            log("result: \(result) · front app now: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
            // A reflex that couldn't find its target hands the request to Claude, which has more tools.
            if result.hasPrefix("No Chrome tab") || result.hasPrefix("I can't find") || result.hasPrefix("Chrome isn't open") { return self.think(text) }
            self.orb.state = .idle
            self.lastReply = result
            self.say(DEBUG && !NO_MIC ? "⚡ \(result) · \(self.elapsed())" : result)
            if result.hasPrefix("Allow ") { self.speak("You need to give me permission first.") { self.followUpWindow() } } else { self.followUpWindow() }
        }
    }

    func think(_ text: String) {
        if Voices.engine(speaker.voiceId, key: envValue("ELEVENLABS_API_KEY") != nil, george: George.installed) == .george { George.shared.warm() }
        orb.state = .working
        say(Brain.directJob(text) == nil ? "On it…" : "Wilco", sticky: true)
        // Sentences are spoken as they stream in; the listener stays open for barge-in throughout.
        speaker.begin { [weak self] in
            self?.listener.doneSpeaking()
            self?.followUpWindow()
        }
        if conversing { listener.whileSpeaking("") } else { listener.ignore(true) }
        // 3. Silence feels broken: after a few seconds, say so.
        waitTimers.forEach { $0.cancel() }
        let soon = DispatchWorkItem { [weak self] in
            guard let self, self.brain.busy, !self.speaker.isSpeaking else { return }
            self.speaker.enqueue("One moment.")
        }
        let later = DispatchWorkItem { [weak self] in
            guard let self, self.brain.busy, !self.speaker.isSpeaking else { return }
            self.speaker.enqueue("Still on it, this one's taking a little while.")
        }
        waitTimers = [soon, later]
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: soon)
        DispatchQueue.main.asyncAfter(deadline: .now() + 14, execute: later)
        brain.handle(text) { [weak self] reply in
            guard let self else { return }
            self.waitTimers.forEach { $0.cancel() }
            log("brain: \(reply)")
            Memory.shared.record("said", reply)
            AppUI.shared.said(reply)
            if Notify.done, Date().timeIntervalSince(self.startedAt) > 15, !AppWindow.shared.isKey {
                Notify.post("Wingsuit finished", reply.components(separatedBy: "\n---").first ?? reply)
            }
            self.orb.mode = "none"
            self.orb.gaze = .zero
            if reply != "Stopped.", !reply.hasPrefix("Claude error"), !reply.hasPrefix("That took too many") { self.orb.celebrate(); self.markDone() }
            self.lastReply = reply
            self.orb.state = .idle
            // A long answer keeps its detail for the window; the bubble says the short of it.
            let brief = reply.components(separatedBy: "\n---").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? reply
            let shown = reply.count > 260 ? brief : reply.replacingOccurrences(of: "\n---\n", with: "\n")
            self.say(DEBUG && !NO_MIC ? "✦ \(shown) · \(self.elapsed())" : shown)
            if reply == "Stopped." { return }
            // Errors and other replies that didn't stream still need saying.
            if self.speaker.spoken.isEmpty { self.speaker.enqueue(reply.components(separatedBy: "\n---").first ?? reply) }
            self.speaker.end()
        }
    }

    func elapsed() -> String { String(format: "%.1fs", Date().timeIntervalSince(startedAt)) }

    func answer(_ text: String) {
        lastReply = text
        Memory.shared.record("said", text)
        AppUI.shared.said(text)
        orb.state = .idle
        say(DEBUG && !NO_MIC ? "✦ \(text) · \(elapsed())" : text)
        speak(text) { [weak self] in self?.followUpWindow() }
    }

    func speak(_ text: String, then: @escaping () -> Void) {
        speaker.say(text) { [weak self] in
            self?.listener.doneSpeaking()
            self?.listener.ignore(false)
            then()
        }
        // Interrupting is part of conversation mode; with it off, Wingsuit just finishes speaking.
        if conversing || confirmWaiter != nil { listener.whileSpeaking(text) } else { listener.ignore(true) }
    }

    func say(_ text: String, sticky: Bool = false) {
        label.stringValue = text
        let size = label.sizeThatFits(NSSize(width: 300, height: 200))
        let w = min(340, max(120, size.width + 30))
        let h = max(40, size.height + 20)
        let o = orbPanel.frame
        let screen = orbPanel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let x = o.minX - w - 6 > screen.minX ? o.minX - w - 6 : o.maxX + 6
        let y = min(max(screen.minY + 6, o.midY - h / 2), max(screen.minY + 6, screen.maxY - h - 6))
        bubble.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        bubble.alphaValue = 1
        bubble.orderFrontRegardless()
        hideTimer?.invalidate()
        if !sticky {
            hideTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
                NSAnimationContext.runAnimationGroup { $0.duration = 0.4; self?.bubble.animator().alphaValue = 0 }
            }
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    AppWindow.shared.applyDockPolicy()
    app.run()
}
