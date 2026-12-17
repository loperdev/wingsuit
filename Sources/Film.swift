import AppKit
import AVFoundation
import WebKit

// Short films with moving graphics, made on this Mac. The kit in Resources/studio draws every moment
// from a script; this takes the pictures, has the music made, and joins them into a video.
enum Film {
    struct Problem: Error { let text: String; init(_ t: String) { text = t } }

    static var kit: URL? {
        if let p = ProcessInfo.processInfo.environment["WINGSUIT_STUDIO"] { return URL(fileURLWithPath: p) }
        return Bundle.main.resourceURL?.appendingPathComponent("studio")
    }
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Wingsuit")
    private static let scripts = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/films")

    // Each kind of scene: what it can't do without, and its usual length in bars of two seconds.
    static let kinds: [String: (needs: String, bars: Double)] = [
        "words": ("lines", 1.5), "ask": ("text", 1.5), "pile": ("cards", 3), "list": ("rows", 2), "cards": ("cards", 2.5), "files": ("rows", 2),
        "slides": ("slides", 2), "approve": ("ask", 2), "screen": ("image", 2.5), "number": ("number", 1.5), "quiet": ("lines", 1.5), "logo": ("", 3),
    ]
    static let shapes = ["wide": [1920, 1080], "tall": [1080, 1920], "square": [1080, 1080]]
    static let bar = 240.0 / 118

    // What's wrong with a script, in words its writer can act on; nil when it can be filmed.
    static func problem(_ f: [String: Any]) -> String? {
        guard let brand = f["brand"] as? [String: Any], let name = brand["name"] as? String, !name.isEmpty else { return "brand.name is missing." }
        if name.count > 24 { return "brand.name is too long for the ending: 24 letters at most." }
        for k in ["color", "accent"] { if let c = brand[k] as? String, c.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) == nil { return "brand.\(k) must look like #0e9670." } }
        if let s = f["shape"] as? String, shapes[s] == nil { return "shape is wide, tall or square." }
        guard let scenes = f["scenes"] as? [[String: Any]], !scenes.isEmpty else { return "scenes is missing." }
        var total = 0.0
        for (i, s) in scenes.enumerated() {
            let at = "Scene \(i + 1)"
            guard let type = s["type"] as? String, let kind = kinds[type] else { return "\(at): type must be one of \(kinds.keys.sorted().joined(separator: ", "))." }
            if !kind.needs.isEmpty, s[kind.needs] == nil { return "\(at) (\(type)) needs \(kind.needs)." }
            let bars = (s["bars"] as? NSNumber)?.doubleValue ?? kind.bars
            if bars < 1 || bars > 6 || (bars * 2).rounded() != bars * 2 { return "\(at): bars is 1 to 6, in halves." }
            total += bars
            if let lines = s["lines"] as? [String] {
                if lines.count > 4 { return "\(at): at most four lines." }
                if let l = lines.first(where: { $0.count > 34 }) { return "\(at): “\(l)” is too long to read in time. Keep each line under 34 letters." }
            } else if s["lines"] != nil { return "\(at): lines is a list of short lines." }
            switch type {
            case "list", "files":
                guard let rows = s["rows"] as? [[String]], (4...12).contains(rows.count), rows.allSatisfy({ $0.count >= (type == "list" ? 3 : 2) }) else { return "\(at): \(type) needs 4 to 12 rows of \(type == "list" ? "[who, label, text, more]" : "[old name, new name]")." }
                if let m = s["move"] as? [Int], m.contains(where: { !rows.indices.contains($0) }) { return "\(at): move names a row that isn't there." }
            case "pile":
                guard let c = s["cards"] as? [[String]], (3...10).contains(c.count), c.allSatisfy({ $0.count == 2 }) else { return "\(at): pile needs 3 to 10 cards of [who, what]." }
            case "cards":
                guard let c = s["cards"] as? [[String: Any]], (2...3).contains(c.count), c.allSatisfy({ $0["big"] is String && $0["line"] is String && $0["tag"] is String }) else { return "\(at): cards needs 2 or 3 cards, each with tag, big and line as words." }
                if c.contains(where: { $0["rows"] != nil && ($0["rows"] as? [[String]])?.allSatisfy { $0.count == 3 } != true }) { return "\(at): a card's rows are [who, what, when]." }
            case "slides":
                guard let c = s["slides"] as? [[String: Any]], (3...8).contains(c.count), c.allSatisfy({ $0["title"] is String }) else { return "\(at): slides needs 3 to 8 slides, each with a title." }
            case "screen":
                guard let p = s["image"] as? String, picture(p) != nil else { return "\(at): there's no picture at \(s["image"] as? String ?? "that path")." }
                if s["taps"] != nil, (s["taps"] as? [[NSNumber]])?.allSatisfy({ $0.count >= 2 && (0...1).contains($0[0].doubleValue) && (0...1).contains($0[1].doubleValue) }) != true { return "\(at): taps are [across, down], each from 0 to 1." }
            default: break
            }
        }
        if scenes.contains(where: { $0["time"] != nil && ($0["time"] as? String)?.range(of: "^\\d{1,2}:\\d\\d$", options: .regularExpression) == nil }) { return "time looks like 8:52." }
        if total * bar > 92 { return "That's \(Int(total * bar)) seconds. Keep it under 90." }
        if total * bar < 6 { return "That's under six seconds. Add a scene." }
        if let p = brand["logo"] as? String, !p.isEmpty, picture(p) == nil { return "There's no picture at \(p) for the logo." }
        if let v = f["voice"] as? [[String: Any]], v.contains(where: { !scenes.indices.contains($0["scene"] as? Int ?? -1) || !($0["text"] is String) }) { return "Each voice line needs a scene, counted from 0, and text." }
        return nil
    }

    private static func picture(_ path: String) -> URL? {
        let u = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        return ["png", "jpg", "jpeg", "svg", "webp", "heic"].contains(u.pathExtension.lowercased()) && FileManager.default.isReadableFile(atPath: u.path) ? u : nil
    }
    static func slug(_ s: String) -> String { let x = Skills.slug(s); return x.isEmpty ? "film" : String(x.prefix(60)) }
    static func last(_ name: String) -> String? {
        if !name.isEmpty { return try? String(contentsOf: scripts.appendingPathComponent(slug(name) + ".json"), encoding: .utf8) }
        let all = (try? FileManager.default.contentsOfDirectory(at: scripts, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func when(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return all.max { when($0) < when($1) }.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
    static func seconds(_ f: [String: Any]) -> Double {
        ((f["scenes"] as? [[String: Any]]) ?? []).reduce(0) { $0 + ((($1["bars"] as? NSNumber)?.doubleValue) ?? kinds[$1["type"] as? String ?? ""]?.bars ?? 0) } * bar
    }

    // A script as it arrives from a model: JSON, sometimes inside a code block.
    static func parse(_ raw: String) -> [String: Any]? {
        guard let a = raw.firstIndex(of: "{"), let b = raw.lastIndex(of: "}"), a < b else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(raw[a...b].utf8)) as? [String: Any]
    }

    // MARK: In the background

    @MainActor private static var job: Task<Void, Never>?
    @MainActor private static var done = 0.0, title = "", outcome = "No film has been made since Wingsuit started."
    @MainActor static var status: String { busy ? "Making “\(title)”: \(Int(done * 100))% done." : outcome }
    @MainActor static func stop() -> Bool { guard busy else { return false }; job?.cancel(); return true }

    @MainActor static func start(_ film: [String: Any], name: String) -> (said: String, ok: Bool) {
        if let p = problem(film) { return ("The script needs a change. \(p)", false) }
        if busy { return ("One film is already being made (\(Int(done * 100))%). It can be stopped with action stop.", false) }
        let name = name.isEmpty ? (film["brand"] as? [String: Any])?["name"] as? String ?? "Film" : name, length = seconds(film)
        done = 0; title = name
        job = Task { @MainActor in
            do {
                let (url, notes) = try await make(film, name: name) { done = $0 }
                outcome = "“\(name)” is finished: \(url.path). \(notes.joined(separator: " "))"
                Notify.post("Your film is ready", (["\(name), \(Int(length)) seconds. It's in Movies > Wingsuit."] + notes).joined(separator: " "))
                let c = NSWorkspace.OpenConfiguration(); c.activates = false
                _ = try? await NSWorkspace.shared.open(url, configuration: c)
            } catch is CancellationError { outcome = "“\(name)” was stopped." }
            catch {
                outcome = "“\(name)” didn't work: \((error as? Problem)?.text ?? error.localizedDescription)"
                Notify.post("The film didn't work", outcome)
            }
            commandLog("film: \(outcome)")
        }
        return ("OK: started. \(Int(length)) seconds of film, ready in about \(max(1, Int((length * 4.5 / 60).rounded()))) minutes. Wingsuit opens it and tells the user then, so there's no need to wait or check.", true)
    }

    // MARK: Making it

    @MainActor private(set) static var busy = false

    @MainActor static func make(_ script: [String: Any], name: String, to out: URL? = nil, progress: @escaping (Double) -> Void = { _ in }) async throws -> (url: URL, notes: [String]) {
        if let p = problem(script) { throw Problem(p) }
        guard !busy else { throw Problem("One film is already being made. Wait for it to finish.") }
        guard let kit, FileManager.default.fileExists(atPath: kit.appendingPathComponent("kit.js").path) else { throw Problem("The film kit is missing from this copy of Wingsuit.") }
        busy = true
        defer { busy = false }
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Making a film")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let fm = FileManager.default, work = fm.temporaryDirectory.appendingPathComponent("wingsuit-film-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        for f in ["kit.html", "kit.js", "inter.ttf"] { try fm.copyItem(at: kit.appendingPathComponent(f), to: work.appendingPathComponent(f)) }
        for f in ["pointer.png", "mascot.png"] { for d in [kit, kit.deletingLastPathComponent()] where !fm.fileExists(atPath: work.appendingPathComponent(f).path) { try? fm.copyItem(at: d.appendingPathComponent(f), to: work.appendingPathComponent(f)) } }

        var notes: [String] = []
        var film = try prepared(script, in: work)
        let size = film["size"] as? [Int] ?? [1920, 1080]
        film["voice"] = await voices(film["voice"] as? [[String: Any]] ?? [], in: work, notes: &notes)
        try Data(("window.FILM=" + String(decoding: JSONSerialization.data(withJSONObject: film), as: UTF8.self)).utf8).write(to: work.appendingPathComponent("film.js"))

        // Three pages take turns, each in its own process.
        var pages: [Page] = []
        for _ in 0..<3 { pages.append(try await Page(work, size)) }
        guard let plan = pages[0].plan, let info = try JSONSerialization.jsonObject(with: Data(plan.utf8)) as? [String: Any], let end = info["end"] as? Double else { throw Problem("The film kit couldn't lay the film out.") }
        try plan.write(to: work.appendingPathComponent("plan.json"), atomically: true, encoding: .utf8)
        let wav = work.appendingPathComponent("music.wav")
        let score = Task.detached { music(kit.appendingPathComponent("score.py"), plan: work.appendingPathComponent("plan.json"), wav: wav) }
        let sound = await score.value
        if !sound { notes.append("It has no music: the voice engine isn't installed, and the music maker needs it.") }

        let out = out ?? free(folder, slug(name))
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let draft = work.appendingPathComponent("film.mp4")
        let reel = try Reel(draft, size: size, wav: sound ? wav : nil)
        let fps = 60, count = Int((end * Double(fps)).rounded())
        var n = 0
        while n < count {
            try Task.checkCancellation()
            let group = (0..<min(pages.count, count - n)).map { k in (pages[k], Double(n + k) / Double(fps)) }
            let shots = try await withThrowingTaskGroup(of: (Int, CGImage).self) { g in
                for (k, (page, t)) in group.enumerated() { g.addTask { (k, try await page.shot(t)) } }
                var all = [CGImage?](repeating: nil, count: group.count)
                for try await (k, image) in g { all[k] = image }
                return all.compactMap { $0 }
            }
            for image in shots { try await reel.add(image, at: n, fps: fps); n += 1 }
            if n % 30 < 3 { progress(Double(n) / Double(count)) }
        }
        try await reel.finish()
        if fm.fileExists(atPath: out.path) { _ = try fm.replaceItemAt(out, withItemAt: draft) } else { try fm.moveItem(at: draft, to: out) }
        try? fm.createDirectory(at: scripts, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var kept = script; kept["name"] = name
        try? JSONSerialization.data(withJSONObject: kept, options: [.prettyPrinted, .sortedKeys]).write(to: scripts.appendingPathComponent(slug(name) + ".json"))
        return (out, notes)
    }

    private static func free(_ dir: URL, _ base: String) -> URL {
        var u = dir.appendingPathComponent(base + ".mp4"), n = 2
        while FileManager.default.fileExists(atPath: u.path) { u = dir.appendingPathComponent("\(base)-\(n).mp4"); n += 1 }
        return u
    }

    // The script as the kit reads it: pictures copied in beside it, and nothing else let through by path.
    private static func prepared(_ script: [String: Any], in work: URL) throws -> [String: Any] {
        var f = script, brand = f["brand"] as? [String: Any] ?? [:], scenes = f["scenes"] as? [[String: Any]] ?? []
        f["size"] = shapes[f["shape"] as? String ?? "wide"]
        f["theme"] = f["look"] as? String ?? f["theme"] ?? "light"
        func bring(_ path: String, _ name: String) throws -> (String, Double) {
            guard let u = picture(path), let image = NSImage(contentsOf: u) else { throw Problem("Couldn't open the picture \(path).") }
            var to = "\(name).\(u.pathExtension.lowercased())"
            if u.pathExtension.lowercased() == "heic" {
                guard let d = image.tiffRepresentation, let png = NSBitmapImageRep(data: d)?.representation(using: .png, properties: [:]) else { throw Problem("Couldn't read \(path).") }
                to = name + ".png"; try png.write(to: work.appendingPathComponent(to))
            } else { try FileManager.default.copyItem(at: u, to: work.appendingPathComponent(to)) }
            return (to, image.size.height > 0 ? image.size.width / image.size.height : 1.6)
        }
        let own = (brand["name"] as? String)?.lowercased() == "wingsuit"
        brand["face"] = own ? "mascot.png" : nil
        brand["ending"] = own ? "flyer" : nil
        brand["pointer"] = own || brand["pointer"] as? String == "glider" ? "glider" : "arrow"
        if let p = brand["logo"] as? String, !p.isEmpty { brand["logo"] = try bring(p, "logo").0 } else { brand["logo"] = nil }
        for i in scenes.indices where scenes[i]["type"] as? String == "screen" {
            let (file, ratio) = try bring(scenes[i]["image"] as? String ?? "", "screen\(i)")
            scenes[i]["image"] = file; scenes[i]["ratio"] = ratio
        }
        for i in scenes.indices { scenes[i]["icon"] = nil }
        f["brand"] = brand; f["scenes"] = scenes
        return f
    }

    // Spoken lines, in the user's own ElevenLabs voice. Without a key the film simply has none.
    private static func voices(_ lines: [[String: Any]], in work: URL, notes: inout [String]) async -> [[String: Any]] {
        guard !lines.isEmpty else { return [] }
        guard let key = envValue("ELEVENLABS_API_KEY") else { notes.append("The spoken lines were left out: they need an ElevenLabs key in Settings."); return [] }
        let saved = UserDefaults.standard.string(forKey: "voiceId") ?? "", id = saved.range(of: "^[A-Za-z0-9]{20}$", options: .regularExpression) != nil ? saved : "cgSgspJ2msm6clMCkdW9"
        var done: [[String: Any]] = [], missed = 0
        for (i, line) in lines.enumerated() {
            var line = line
            if let f = line["file"] as? String, let u = URL(string: "file://" + (f as NSString).expandingTildeInPath), f.hasSuffix(".wav"), (try? FileManager.default.copyItem(at: u, to: work.appendingPathComponent("voice\(i).wav"))) != nil { line["file"] = "voice\(i).wav"; done.append(line); continue }
            var req = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\((line["voice"] as? String) ?? id)?output_format=mp3_44100_128")!)
            req.httpMethod = "POST"; req.timeoutInterval = 30
            req.setValue(key, forHTTPHeaderField: "xi-api-key"); req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": String((line["text"] as? String ?? "").prefix(200)), "model_id": "eleven_multilingual_v2"])
            let mp3 = work.appendingPathComponent("voice\(i).mp3")
            guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200, (try? data.write(to: mp3)) != nil,
                  await Task.detached(operation: { run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@48000", "-c", "1", mp3.path, work.appendingPathComponent("voice\(i).wav").path]) }).value else { missed += 1; continue }
            line["file"] = "voice\(i).wav"; done.append(line)
        }
        if missed > 0 { notes.append("\(missed) of the \(lines.count) spoken lines couldn't be recorded, so they were left out.") }
        return done
    }

    @discardableResult private static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(["PYTHONDONTWRITEBYTECODE": "1"]) { $1 }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
    private static func music(_ script: URL, plan: URL, wav: URL) -> Bool {
        let env = Sidecar.configURL.deletingLastPathComponent().appendingPathComponent("voice-env/bin/python").path
        return [Sidecar.bundled?.python, env].compactMap { $0 }.contains { FileManager.default.isExecutableFile(atPath: $0) && run($0, [script.path, plan.path, wav.path]) } && FileManager.default.fileExists(atPath: wav.path)
    }

    // One copy of the film's page, off screen.
    @MainActor private final class Page: NSObject, WKNavigationDelegate {
        let web: WKWebView, size: [Int]
        private(set) var plan: String?
        private var loaded: CheckedContinuation<Void, Error>?

        init(_ work: URL, _ size: [Int]) async throws {
            self.size = size
            let c = WKWebViewConfiguration()
            c.websiteDataStore = .nonPersistent()
            web = WKWebView(frame: NSRect(x: 0, y: 0, width: size[0], height: size[1]), configuration: c)
            super.init()
            web.navigationDelegate = self
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                loaded = k
                web.loadFileURL(work.appendingPathComponent("kit.html"), allowingReadAccessTo: work)
            }
            do { plan = try await web.callAsyncJavaScript("return await window.ready", arguments: [:], in: nil, contentWorld: .page) as? String }
            catch { throw Problem("The film kit stopped: \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)") }
        }
        func shot(_ t: Double) async throws -> CGImage {
            _ = try await web.callAsyncJavaScript("render(t)", arguments: ["t": t], in: nil, contentWorld: .page)
            let c = WKSnapshotConfiguration()
            c.afterScreenUpdates = true
            let image = try await web.takeSnapshot(configuration: c)
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw Problem("A frame came back empty.") }
            return cg
        }
        // Only the film's own files: a script can't send the page anywhere.
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy { a.request.url?.isFileURL == true ? .allow : .cancel }
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded?.resume(); loaded = nil }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { loaded?.resume(throwing: e); loaded = nil }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { loaded?.resume(throwing: e); loaded = nil }
    }

    // The video file: pictures go in one at a time, with the sound kept just ahead of them.
    private final class Reel {
        private let writer: AVAssetWriter, video: AVAssetWriterInput, pixels: AVAssetWriterInputPixelBufferAdaptor, size: [Int]
        private var audio: AVAssetWriterInput?, reader: AVAssetReader?, track: AVAssetReaderTrackOutput?

        init(_ url: URL, size: [Int], wav: URL?) throws {
            self.size = size
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            video = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size[0], AVVideoHeightKey: size[1],
                AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 16_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel, AVVideoExpectedSourceFrameRateKey: 60],
            ])
            pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: size[0], kCVPixelBufferHeightKey as String: size[1]])
            writer.add(video)
            if let wav {
                let asset = AVURLAsset(url: wav), r = try AVAssetReader(asset: asset)
                if let t = asset.tracks(withMediaType: .audio).first {
                    let o = AVAssetReaderTrackOutput(track: t, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
                    let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000])
                    r.add(o); writer.add(a); r.startReading()
                    audio = a; reader = r; track = o
                }
            }
            guard writer.startWriting() else { throw writer.error ?? Problem("Couldn't start the video file.") }
            writer.startSession(atSourceTime: .zero)
        }
        // Each track may hold the other back, so sound goes in whenever there's space for it.
        private func feed() {
            guard let audio, let track else { return }
            while audio.isReadyForMoreMediaData {
                guard let s = track.copyNextSampleBuffer() else { audio.markAsFinished(); self.audio = nil; return }
                audio.append(s)
            }
        }
        private func wait(until ready: () -> Bool) async throws {
            var waited = 0
            while !ready() {
                feed()
                if writer.status == .failed { throw writer.error ?? Problem("The video file failed.") }
                waited += 1
                if waited > 5000 { throw Problem("The video file stopped taking pictures.") }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        func add(_ image: CGImage, at n: Int, fps: Int) async throws {
            feed()
            try await wait { video.isReadyForMoreMediaData }
            var made: CVPixelBuffer?
            guard let pool = pixels.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let b = made else { throw Problem("Out of memory for the video.") }
            CVPixelBufferLockBaseAddress(b, [])
            defer { CVPixelBufferUnlockBaseAddress(b, []) }
            guard let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: size[0], height: size[1], bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { throw Problem("Couldn't draw a frame.") }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: size[0], height: size[1]))
            if !pixels.append(b, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: CMTimeScale(fps))) { throw writer.error ?? Problem("The video file refused a frame.") }
        }
        func finish() async throws {
            video.markAsFinished()
            try await wait { audio == nil }
            await writer.finishWriting()
            if writer.status != .completed { throw writer.error ?? Problem("The video file didn't finish.") }
        }
    }
}
