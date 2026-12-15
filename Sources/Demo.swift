import AppKit

// The demo needs no key, no permission and no network: Wilco makes a practice folder, asks, and
// really sorts it. The plan is scripted, so no model is involved and nothing leaves the Mac.
enum Demo {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Wingsuit demo/Messy folder")
    static let names = ["Beach.jpg", "Invoice March.pdf", "Holiday song.mp3", "Budget.csv", "Cat asleep.png", "Lease.pdf",
                        "Voice memo.m4a", "Guest list.csv", "Sunset.jpg", "Recipe.pdf", "Rain sounds.mp3", "Garden.png"]
    private static let kinds = ["jpg": "Pictures", "png": "Pictures", "pdf": "Documents", "csv": "Spreadsheets", "mp3": "Sound", "m4a": "Sound"]

    static func reset(_ dir: URL = folder) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.path) { try fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in names { try Data("A practice file from the Wingsuit demo.\n".utf8).write(to: dir.appendingPathComponent(n)) }
    }

    static func plan(_ files: [String]) -> [(file: String, to: String)] {
        files.sorted().compactMap { f in kinds[(f as NSString).pathExtension.lowercased()].map { (f, $0) } }
    }

    static func move(_ file: String, to sub: String, in dir: URL = folder) throws {
        let target = dir.appendingPathComponent(sub)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: dir.appendingPathComponent(file), to: target.appendingPathComponent(file))
    }
}

extension App {
    // Words on screen only: a cloud voice would break the promise that nothing is sent.
    func runDemo(after: @escaping () -> Void = {}) {
        guard !demoing, !brain.busy else { after(); return say("I'm in the middle of something. Try the demo in a moment.") }
        demoing = true
        Task { @MainActor in
            defer { demoing = false; orb.state = .idle; after() }
            func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
            do {
                try Demo.reset()
                NSWorkspace.shared.open(Demo.folder)
                say("Here's a messy practice folder. You'd say: “Tidy this up.”", sticky: true)
                await wait(3.5)
                orb.state = .working
                say("Wilco", sticky: true)
                await wait(1.2)
                let plan = Demo.plan(Demo.names), folders = Set(plan.map(\.to)).count
                guard isYes(await demoAsk("Sort these \(plan.count) practice files into \(folders) folders?")) else {
                    return say("Nothing moved. I only go ahead when you say yes.")
                }
                for (file, to) in plan { try Demo.move(file, to: to); await wait(0.12) }
                orb.state = .idle
                orb.celebrate()
                say("Sorted: \(plan.count) files, \(folders) folders. This demo was scripted and nothing left your Mac. Pick a model in Settings and I'll do it with your own files.", sticky: true)
                await wait(9)
                say("Try “Put this window on the left”. That needs no model either.")
            } catch { say("The demo couldn't run: \(error.localizedDescription)") }
        }
    }

    private func demoAsk(_ question: String) async -> String {
        await withCheckedContinuation { c in
            var card: NSPanel?, done = false
            let finish: (String) -> Void = { a in
                guard !done else { return }
                done = true
                card?.orderOut(nil)
                c.resume(returning: a)
            }
            card = showCard(question, answer: finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { finish("") }
        }
    }
}
