import AppKit
import PDFKit
import Vision

// Reading documents, and renaming or sorting a folder in one go. Everything here happens on this
// Mac (scans are read with Apple's own text recognition); only the words found go to the model.
enum Files {
    struct Change: Equatable { let from: String; let to: String }
    struct Trouble: Error { let text: String; init(_ t: String) { text = t } }

    private static let secret = "(^|/)\\.(ssh|aws|gnupg|env|netrc)|\\.env$|\\.(pem|p8|p12|key|keychain-db)$|/Library/Keychains"
    static func offLimits(_ path: String) -> Bool { path.range(of: secret, options: [.regularExpression, .caseInsensitive]) != nil }

    // The documents in a folder, or one document, each cut to a readable length.
    static func read(_ path: String) async -> (String, Bool) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard !offLimits(path) else { return ("That holds keys or passwords, so it isn't read.", true) }
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return ("Nothing at \(path).", true) }
        let names = isDir.boolValue ? ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") && !offLimits($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending } : [""]
        let some = names.prefix(40)
        let each = some.count == 1 ? 12_000 : some.count < 8 ? 3_000 : 900
        // Its own threads: text recognition waits on others, and would jam Swift's shared ones.
        let paths = some.map { $0.isEmpty ? path : path + "/" + $0 }
        let texts: [String] = await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let lock = NSLock(), q = OperationQueue()
                var all = [String](repeating: "(not a document that can be read)", count: paths.count)
                q.maxConcurrentOperationCount = 4
                for (i, p) in paths.enumerated() { q.addOperation { if let t = text(of: p) { lock.withLock { all[i] = t } } } }
                q.waitUntilAllOperationsAreFinished()
                c.resume(returning: all)
            }
        }
        let out = some.enumerated().map { i, n in "=== \(n.isEmpty ? (path as NSString).lastPathComponent : n)\n\(squeeze(texts[i]).prefix(each))" }.joined(separator: "\n")
        return (out + (names.count > 40 ? "\n(\(names.count - 40) more not read)" : ""), false)
    }

    private static func squeeze(_ s: String) -> String {
        s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression).replacingOccurrences(of: "\\s*\\n\\s*", with: "\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func text(of path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        switch url.pathExtension.lowercased() {
        case "pdf":
            guard let d = PDFDocument(url: url) else { return nil }
            if let t = d.string, t.trimmingCharacters(in: .whitespacesAndNewlines).count > 20 { return t }
            // A scan: no words in it, only a picture of them.
            return (0..<min(3, d.pageCount)).compactMap { d.page(at: $0)?.thumbnail(of: CGSize(width: 1600, height: 2200), for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil) }.compactMap(recognise).joined(separator: "\n")
        case "png", "jpg", "jpeg", "heic", "tiff", "gif", "webp":
            return NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(recognise)
        case "txt", "md", "markdown", "csv", "log", "json", "tsv", "text":
            return (try? FileHandle(forReadingFrom: url)).map { String(decoding: $0.readData(ofLength: 60_000), as: UTF8.self) }
        case "rtf", "doc", "docx", "odt":
            return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        default: return nil
        }
    }
    private static func recognise(_ image: CGImage) -> String? {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        try? VNImageRequestHandler(cgImage: image).perform([r])
        return r.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    // Checks a whole set of renames before any of them happens: inside the folder, nothing
    // overwritten, no file type changed.
    static func check(_ folder: String, _ moves: [[String: Any]]) throws -> [Change] {
        let fm = FileManager.default
        guard !offLimits(folder) else { throw Trouble("That folder holds keys or passwords.") }
        var taken = Set<String>(), out: [Change] = []
        for m in moves {
            guard let from = m["file"] as? String, var to = m["to"] as? String, !from.isEmpty, !to.isEmpty else { throw Trouble("Each move needs file and to.") }
            for p in [from, to] where p.hasPrefix("/") || p.hasPrefix("~") || p.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { throw Trouble("“\(p)” isn't a plain path inside the folder.") }
            guard fm.fileExists(atPath: folder + "/" + from) else { throw Trouble("There's no “\(from)” in that folder.") }
            if to.hasSuffix("/") { to += (from as NSString).lastPathComponent }
            let ext = (from as NSString).pathExtension
            if !ext.isEmpty, (to as NSString).pathExtension.lowercased() != ext.lowercased() { to += "." + ext }
            if from == to { continue }
            let sameFile = from.lowercased() == to.lowercased()
            guard sameFile || !fm.fileExists(atPath: folder + "/" + to), taken.insert(to.lowercased()).inserted else { throw Trouble("Two files would end up called “\(to)”. Give them different names.") }
            out.append(Change(from: from, to: to))
        }
        return out
    }

    static func apply(_ c: Change, in folder: String) throws {
        let to = URL(fileURLWithPath: folder).appendingPathComponent(c.to)
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: URL(fileURLWithPath: folder).appendingPathComponent(c.from), to: to)
    }

    // Puts everything back, then removes the folders that were made for it if they're empty.
    static func revert(_ done: [Change], in folder: String, made: [String]) {
        for c in done.reversed() { try? apply(Change(from: c.to, to: c.from), in: folder) }
        for d in made.sorted(by: { $0.count > $1.count }) { rmdir(folder + "/" + d) }
    }
    static func newFolders(_ changes: [Change], in folder: String) -> [String] {
        Array(Set(changes.flatMap { c -> [String] in
            var parts = c.to.split(separator: "/").dropLast().map(String.init), all: [String] = []
            while !parts.isEmpty { all.append(parts.joined(separator: "/")); parts.removeLast() }
            return all
        }).filter { !FileManager.default.fileExists(atPath: folder + "/" + $0) })
    }
}
