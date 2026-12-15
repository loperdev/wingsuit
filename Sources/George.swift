import AppKit
import CryptoKit
import SwiftUI

// George: a natural British voice that runs on this Mac, free and with no key. The user fetches him
// with a button: the Kokoro model and the sherpa-onnx library come from their own project, are
// checked against known fingerprints, and run in a separate helper (voice/george.c).
@MainActor
final class George: ObservableObject {
    static let shared = George()
    static let speaker = "26"
    private struct Part { let url: String; let sha: String; let bytes: Int64 }
    private static let parts = [
        Part(url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.13.8/sherpa-onnx-v1.13.8-osx-arm64-shared-lib.tar.bz2",
             sha: "ae77050cdae565496059d96f5ab33d77b397a0864282a4e4a26e3b3b3effb948", bytes: 8_773_198),
        Part(url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-multi-lang-v1_0.tar.bz2",
             sha: "72c347230107ef8a31098ec4d468a605244beef5f1ed00db97efa13518800653", bytes: 132_353_410),
    ]
    nonisolated static let needed = ["model.int8.onnx", "voices.bin", "tokens.txt", "espeak-ng-data", "libonnxruntime.dylib", "libsherpa-onnx-c-api.dylib"]
    nonisolated static var dir: URL { Memory.url.deletingLastPathComponent().appendingPathComponent("voices/george") }
    nonisolated static var installed: Bool { needed.allSatisfy { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) } }

    @Published var progress: Double?
    @Published var ready = George.installed
    @Published var problem: String?

    // MARK: Getting him

    func install() {
        guard progress == nil, !ready else { return }
        progress = 0; problem = nil
        Task {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("wingsuit-george-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: work); progress = nil }
            do {
                let total = Double(Self.parts.reduce(0) { $0 + $1.bytes })
                var before = 0.0
                for (i, p) in Self.parts.enumerated() {
                    let out = work.appendingPathComponent("\(i)")
                    try fm.createDirectory(at: out, withIntermediateDirectories: true)
                    let base = before
                    let file = try await Fetch.file(p.url, to: work.appendingPathComponent("\(i).tar.bz2")) { [weak self] got in
                        Task { @MainActor in if self?.progress != nil { self?.progress = min(0.97, (base + Double(got)) / total) } }
                    }
                    guard try await Self.sha(file) == p.sha else { throw Trouble("The download didn't match what was expected, so it wasn't used. Please try again.") }
                    try await Self.unpack(file, into: out)
                    before += Double(p.bytes)
                }
                let staged = work.appendingPathComponent("george")
                try Self.gather(from: work, into: staged)
                try fm.createDirectory(at: Self.dir.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: Self.dir.path) { try fm.removeItem(at: Self.dir) }
                try fm.moveItem(at: staged, to: Self.dir)
                ready = Self.installed
                guard ready, await wav("Hi, I'm George.") != nil else {
                    remove()
                    throw Trouble("George downloaded but couldn't speak on this Mac, so he's been removed again.")
                }
                AppUI.shared.onPreviewVoice("george")
            } catch { problem = (error as? Trouble)?.text ?? "Couldn't download George: \(error.localizedDescription)" }
        }
    }

    func remove() {
        stop()
        cache = [:]
        try? FileManager.default.removeItem(at: Self.dir)
        ready = Self.installed
    }

    struct Trouble: Error { let text: String; init(_ t: String) { text = t } }

    nonisolated private static func sha(_ file: URL) async throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var sum = SHA256()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { sum.update(data: d) }
        return sum.finalize().map { String(format: "%02x", $0) }.joined()
    }
    nonisolated private static func unpack(_ file: URL, into dir: URL) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-xjf", file.path, "-C", dir.path]
        p.environment = [:]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Trouble("The download couldn't be unpacked. Please try again.") }
    }
    // Only the files George needs, wherever the archives keep them.
    nonisolated static func gather(from root: URL, into out: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        var left = Set(needed)
        let all = fm.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for u in all where left.contains(u.lastPathComponent) && !u.path.hasPrefix(out.path) {
            try fm.moveItem(at: u, to: out.appendingPathComponent(u.lastPathComponent))
            left.remove(u.lastPathComponent)
        }
        guard left.isEmpty else { throw Trouble("The download was missing something George needs.") }
    }

    // MARK: Speaking

    private let queue = DispatchQueue(label: "george")
    private let pipe = Helper()
    private var cache: [String: Data] = [:]
    private var rest: DispatchWorkItem?
    private static let ready = ["Wilco.", "One moment.", "Done.", "Still on it, this one's taking a little while."]

    // Loads him before he's needed, and has the everyday phrases waiting.
    func warm() {
        guard ready, cache.count < Self.ready.count else { return }
        Task { for s in Self.ready where cache[s] == nil { _ = await wav(s) } }
    }

    func wav(_ text: String) async -> Data? {
        let line = Self.spoken(text)
        guard !line.isEmpty, Self.installed else { return nil }
        if let d = cache[line] { return d }
        let d: Data? = await withCheckedContinuation { c in queue.async { [pipe] in c.resume(returning: pipe.ask(line)) } }
        if let d, line.count < 60, cache.count < 60 { cache[line] = d }
        // He takes about 450 MB while loaded, so he's let go after a quiet spell.
        rest?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.stop() }
        rest = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: w)
        return d
    }
    func stop() { queue.async { [pipe] in pipe.close() } }

    // He makes speech at about twice the speed of talking, so a long sentence goes in parts at its
    // commas: the first is heard sooner and the rest is ready by the time it's needed.
    nonisolated static func pieces(_ text: String) -> [String] {
        guard text.count > 60 else { return [text] }
        var out: [String] = [], now = ""
        let parts = text.replacingOccurrences(of: "(?<=[,;:.!?])\\s+", with: "\u{1}", options: .regularExpression).components(separatedBy: "\u{1}")
        for p in parts {
            now += now.isEmpty ? p : " " + p
            if now.count >= 24 { out.append(now); now = "" }
        }
        if !now.isEmpty { if let last = out.last, now.count < 12 { out[out.count - 1] = last + " " + now } else { out.append(now) } }
        return out
    }

    // One line, with the things he reads badly put into words.
    nonisolated static func spoken(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "[*_`#]+(?=\\w)|(?<=\\w|[.!?])[*`]+", with: "", options: .regularExpression)
        for (sign, one, many) in [("£", "pound", "pounds"), ("\\$", "dollar", "dollars"), ("€", "euro", "euros")] {
            s = s.replacingOccurrences(of: "\(sign)1(?![\\d.,]*\\d)", with: "1 \(one)", options: .regularExpression)
            s = s.replacingOccurrences(of: "\(sign)(\\d[\\d,]*)\\.00\\b", with: "$1 \(many)", options: .regularExpression)
            s = s.replacingOccurrences(of: "\(sign)(\\d[\\d,]*)\\.(\\d\\d)\\b", with: "$1 \(many) $2", options: .regularExpression)
            s = s.replacingOccurrences(of: "\(sign)(\\d[\\d,]*(?:\\.\\d+)?)( (?:thousand|million|billion|trillion))?", with: "$1$2 \(many)", options: .regularExpression)
        }
        return s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    // The process itself; only ever touched from the queue above.
    private final class Helper: @unchecked Sendable {
        private var process: Process?
        private var input: FileHandle?
        private var output: FileHandle?

        func ask(_ line: String) -> Data? {
            if process?.isRunning != true { open() }
            guard let input, let output else { return nil }
            let stuck = DispatchWorkItem { [weak process] in process?.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: stuck)
            defer { stuck.cancel() }
            do {
                try input.write(contentsOf: Data((line + "\n").utf8))
                guard let head = try read(4, output) else { close(); return nil }
                let n = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
                guard n > 0, n < 100_000_000 else { return nil }
                return try read(n, output)
            } catch { close(); return nil }
        }
        private func read(_ n: Int, _ h: FileHandle) throws -> Data? {
            var d = Data()
            while d.count < n { guard let more = try h.read(upToCount: n - d.count), !more.isEmpty else { return nil }; d.append(more) }
            return d
        }
        private func open() {
            close()
            let p = Process(), i = Pipe(), o = Pipe()
            p.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/george")
            p.arguments = [George.dir.path, George.speaker]
            p.environment = [:]   // no keys in there
            p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            // A helper that dies mid-write must not take Wingsuit with it.
            _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try p.run() } catch { log("george: \(error)"); return }
            process = p; input = i.fileHandleForWriting; output = o.fileHandleForReading
        }
        func close() {
            try? input?.close()
            process?.terminate()
            process = nil; input = nil; output = nil
        }
    }
}

// A download that reports how far it's got.
private final class Fetch: NSObject, URLSessionDownloadDelegate {
    private let to: URL, tick: (Int64) -> Void
    private var done: CheckedContinuation<URL, Error>?
    private init(to: URL, tick: @escaping (Int64) -> Void) { self.to = to; self.tick = tick }
    static func file(_ url: String, to: URL, tick: @escaping (Int64) -> Void) async throws -> URL {
        let f = Fetch(to: to, tick: tick)
        let s = URLSession(configuration: .ephemeral, delegate: f, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { c in f.done = c; s.downloadTask(with: URL(string: url)!).resume() }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite: Int64) { tick(n) }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo tmp: URL) {
        let code = (t.response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            guard code == 200 else { throw George.Trouble("The download site answered with an error (\(code)). Please try again later.") }
            try FileManager.default.moveItem(at: tmp, to: to)
            done?.resume(returning: to)
        } catch { done?.resume(throwing: error) }
        done = nil
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { if let e { done?.resume(throwing: e); done = nil } }
}

struct GeorgeRow: View {
    @ObservedObject private var george = George.shared
    @EnvironmentObject var ui: AppUI
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("George, a natural British voice").font(.system(size: 14, weight: .semibold)).foregroundStyle(Look.ink)
                    Text(george.ready ? "On this Mac. Free, and works offline." : "Free, no key, works offline. One 141 MB download from the sherpa-onnx project on GitHub.").font(Look.small).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if george.ready {
                    SmallButton(title: "Hear George") { ui.onPreviewVoice("george") }
                    SmallButton(title: "Remove") { george.remove() }
                } else if let p = george.progress {
                    Text(p >= 0.97 ? "Nearly there…" : "\(Int(p * 100))%").font(Look.small).foregroundStyle(Look.muted).monospacedDigit()
                } else { SmallButton(title: "Get George", prominent: true) { george.install() } }
            }
            if let p = george.progress { ProgressView(value: p).tint(Look.accent) }
            if let t = george.problem { Text(t).font(Look.small).foregroundStyle(Look.bad).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
