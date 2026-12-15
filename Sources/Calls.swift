import AppKit
import AVFoundation
import ScreenCaptureKit
import Speech

// Call notes: while on, the other side of a call (system audio) and the user's own mic are each
// transcribed on-device, kept as a transcript in memory and in a file, and when the call ends
// Claude pulls out the summary, decisions and commitments and files them as a note.

// One on-device transcriber per audio source (a SpeechTranscriber serves one analyzer).
final class Transcriber {
    private var analyzer: SpeechAnalyzer?
    private var module: SpeechTranscriber?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var target: AVAudioFormat?
    private let lock = NSLock()
    private var results: Task<Void, Never>?
    var onFinal: (String) -> Void = { _ in }

    func start(input: AVAudioFormat) async throws {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-GB")) else {
            throw NSError(domain: "Wingsuit", code: 1, userInfo: [NSLocalizedDescriptionKey: "On-device transcription isn't available."])
        }
        let tr = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [tr]) { try await install.downloadAndInstall() }
        let an = SpeechAnalyzer(modules: [tr])
        let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [tr], considering: input) ?? input
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        lock.withLock {
            target = best
            converter = AVAudioConverter(from: input, to: best)
            feed = cont
        }
        module = tr
        analyzer = an
        try await an.start(inputSequence: stream)
        results = Task { [weak self] in
            do {
                for try await r in tr.results where r.isFinal {
                    let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { self?.onFinal(text) }
                }
            } catch {
                log("call transcriber ended: \(error.localizedDescription)")
            }
        }
    }

    // Any thread.
    func feed(_ buffer: AVAudioPCMBuffer) {
        guard let (conv, fmt, cont) = lock.withLock({ () -> (AVAudioConverter, AVAudioFormat, AsyncStream<AnalyzerInput>.Continuation)? in
            guard let c = converter, let t = target, let f = feed else { return nil }
            return (c, t, f)
        }) else { return }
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
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return }
        cont.yield(AnalyzerInput(buffer: out))
    }

    func stop() async {
        lock.withLock {
            feed?.finish()
            feed = nil
            converter = nil
        }
        if let an = analyzer { try? await an.finalizeAndFinishThroughEndOfInput() }
        results?.cancel()
        analyzer = nil
        module = nil
    }
}

// The other side of the call: everything the Mac plays, except Wingsuit's own voice.
final class SystemAudio: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "wingsuit.systemaudio")
    var onBuffer: (AVAudioPCMBuffer) -> Void = { _ in }
    private(set) var format: AVAudioFormat?

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw NSError(domain: "Wingsuit", code: 2, userInfo: [NSLocalizedDescriptionKey: "No display to capture audio from."])
        }
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48000
        cfg.channelCount = 1
        cfg.width = 2
        cfg.height = 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, var asbd = sampleBuffer.formatDescription?.audioStreamBasicDescription else { return }
        guard let fmt = AVAudioFormat(streamDescription: &asbd) else { return }
        let n = CMSampleBufferGetNumSamples(sampleBuffer)
        guard n > 0, let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return }
        pcm.frameLength = AVAudioFrameCount(n)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(n), into: pcm.mutableAudioBufferList) == noErr else { return }
        format = fmt
        onBuffer(pcm)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("system audio stopped: \(error.localizedDescription)")
    }
}

@MainActor
final class CallNotes {
    static let shared = CallNotes()
    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/calls")

    private(set) var active = false
    private let them = Transcriber()
    private let me = Transcriber()
    private let system = SystemAudio()
    private var lines: [(at: Date, who: String, text: String)] = []
    private var startedAt = Date()
    private var lastSpeechAt = Date()
    private var fileURL: URL?
    private var quiet: Timer?
    // Set by the app: files the finished notes somewhere (Apple Notes).
    var addNote: (String, String) async -> Void = { _, _ in }
    var onStatus: (String) -> Void = { _ in }
    // Mic audio arrives from Listener's tap on the audio thread, already 16 kHz mono.
    nonisolated(unsafe) private var micOn = false

    func start() async -> String {
        guard !active else { return "Call notes are already running." }
        guard CGPreflightScreenCaptureAccess() else { return "Screen Recording permission is needed to hear the other side of the call. It's in Wingsuit's Permissions window." }
        lines = []
        startedAt = Date()
        lastSpeechAt = Date()
        them.onFinal = { [weak self] t in Task { @MainActor in self?.heard("Them", t) } }
        me.onFinal = { [weak self] t in Task { @MainActor in self?.heard("Me", t) } }
        do {
            try await system.start()
            // The capture format is only known once audio flows; start the transcriber on the first buffer.
            var started = false
            system.onBuffer = { [weak self] buf in
                guard let self else { return }
                if !started {
                    started = true
                    Task { try? await self.them.start(input: buf.format) }
                }
                self.them.feed(buf)
            }
            try await me.start(input: AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!)
        } catch {
            await system.stop()
            return "Couldn't start call notes: \(error.localizedDescription)"
        }
        try? FileManager.default.createDirectory(at: CallNotes.dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        fileURL = CallNotes.dir.appendingPathComponent("Call \(f.string(from: startedAt)).md")
        try? "# Call \(f.string(from: startedAt))\n\n".write(to: fileURL!, atomically: true, encoding: .utf8)
        // Debug: `defaults write ai.fyltre.wingsuit callNotesMic -bool false` keeps the user's own mic out.
        micOn = UserDefaults.standard.object(forKey: "callNotesMic") as? Bool ?? true
        active = true
        Memory.shared.record("note", "Call notes started")
        quiet = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                // Twenty quiet minutes: the call ended without anyone saying so.
                if Date().timeIntervalSince(self.lastSpeechAt) > 20 * 60 { Task { _ = await self.stop() } }
            }
        }
        onStatus("Taking notes on this call")
        log("call notes: started")
        return "Call notes are on. Say “stop the call notes” when it's over."
    }

    nonisolated func micBuffer(_ buffer: AVAudioPCMBuffer) {
        guard micOn else { return }
        me.feed(buffer)
    }

    private func heard(_ who: String, _ text: String) {
        lastSpeechAt = Date()
        lines.append((Date(), who, text))
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let line = "[\(f.string(from: Date()))] \(who): \(text)\n"
        if let url = fileURL, let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        }
        Memory.shared.record("call", "\(who): \(text)")
    }

    func stop() async -> String {
        guard active else { return "Call notes weren't running." }
        micOn = false
        active = false
        quiet?.invalidate()
        await system.stop()
        await them.stop()
        await me.stop()
        onStatus("Writing up the call…")
        let transcript = lines.map { "\($0.who): \($0.text)" }.joined(separator: "\n")
        let minutes = Int(Date().timeIntervalSince(startedAt) / 60)
        log("call notes: stopped after \(minutes) min, \(lines.count) lines")
        guard lines.count >= 2 else {
            onStatus("")
            return "Call notes stopped; there wasn't enough said to write up."
        }
        let summary = await summarise(transcript, minutes: minutes)
        if let url = fileURL { try? "\n\n## Notes\n\n\(summary)\n".appendToFile(url) }
        Memory.shared.record("note", "Call notes (\(minutes) min):\n\(summary)")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE d MMM HH:mm"
        await addNote("Call notes — \(f.string(from: startedAt))", summary + "\n\n---\n\n" + transcript)
        onStatus("")
        return summary
    }

    // A single Claude call, no tools: the write-up.
    private func summarise(_ transcript: String, minutes: Int) async -> String {
        let system = """
        You write up calls for the user ("Me" in the transcript; the other side is "Them"). Plain text, UK English, no markdown headings. Sections, each on its own line followed by short lines:
        Summary: two or three sentences.
        Decisions: what was agreed, one per line (or "none").
        Commitments: who promised what, with any date, one per line, mine first (or "none").
        Follow-ups: questions left open (or "none").
        Transcripts are automatic and imperfect; don't invent names or numbers that aren't there.
        """
        let out = await askClaude(system: system, user: "Call of about \(minutes) minutes.\n\n\(transcript)")
        return out ?? "The write-up failed, but the transcript is saved."
    }
}

private extension String {
    func appendToFile(_ url: URL) throws {
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(utf8))
            try h.close()
        } else {
            try write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
