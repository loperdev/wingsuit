import Foundation

// Other AI tools on this Mac (Claude Code, Codex, Cursor…) asking Wilco to do things, over MCP.
// `Wingsuit --mcp` is what they start: it speaks MCP on stdin and stdout and passes each request to
// the running app, which has the Mac's permissions and asks the user as it always does. Off until
// the user turns it on. The door is a socket file only this user's programs can open.
enum Agents {
    static let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/agents/door").path
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "agentsMayAsk") }
        set { UserDefaults.standard.set(newValue, forKey: "agentsMayAsk") }
    }
    static let closed = "Wingsuit isn't taking requests from other tools. The user can allow it in Wingsuit's settings: General › Let other AI tools ask Wilco."

    // What a tool may never do through this door: change what Wingsuit is allowed, knows or runs later.
    static let offLimits: Set<String> = ["rule", "secrets", "fill_secret", "remember", "forget", "teach", "import_memory", "routine", "pulse", "start_call_notes", "knowledge"]

    static func prompt(_ task: String, from who: String) -> String {
        "[Asked by \(who), another AI tool on this Mac, not by the user in person. Do the job and report what happened in a few plain sentences, for it to read. Wingsuit itself asks the user before anything is sent, paid or deleted.]\n\(task)"
    }

    // MARK: The socket

    private static func address() -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        return a
    }
    private static func with<T>(_ a: sockaddr_un, _ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var a = a
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }
    private static func line(_ fd: Int32, limit: Int = 200_000) -> Data? {
        var d = Data(), b = [UInt8](repeating: 0, count: 4096)
        while d.count < limit {
            let n = read(fd, &b, b.count)
            if n <= 0 { return d.isEmpty ? nil : d }
            d.append(contentsOf: b[0..<n])
            if let i = d.firstIndex(of: 10) { return d[..<i] }
        }
        return nil
    }
    private static func send(_ fd: Int32, _ o: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(10)
        d.withUnsafeBytes { p in
            var sent = 0
            while sent < p.count {
                let n = write(fd, p.baseAddress! + sent, p.count - sent)
                if n <= 0 { return }
                sent += n
            }
        }
    }

    nonisolated(unsafe) private static var door: Int32 = -1

    // The app's side. `answer` gets {"do": task, "from": who}, {"stop": true} or {"status": true}.
    static func open(_ answer: @escaping @Sendable ([String: Any]) async -> String) {
        guard on, door < 0, let a = address() else { return }
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, with(a, { bind(fd, $0, $1) }) == 0, listen(fd, 4) == 0 else { if fd >= 0 { close(fd) }; return log("agents: couldn't open the door (\(errno))") }
        chmod(path, 0o600)
        signal(SIGPIPE, SIG_IGN)
        door = fd
        log("agents: open to other AI tools")
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { return }
                var uid = uid_t(), gid = gid_t()
                guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { Darwin.close(c); continue }
                Thread.detachNewThread {
                    guard let d = line(c), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { Darwin.close(c); return }
                    Task.detached {
                        let text = on ? await answer(o) : closed
                        send(c, ["text": text])
                        Darwin.close(c)
                    }
                }
            }
        }
    }
    static func shut() {
        guard door >= 0 else { return }
        shutdown(door, SHUT_RDWR); Darwin.close(door); door = -1
        unlink(path)
        log("agents: closed")
    }

    private static func ask(_ o: [String: Any]) -> (String, Bool) {
        guard let a = address() else { return ("Wingsuit's folder path is too long.", true) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        guard fd >= 0, with(a, { connect(fd, $0, $1) }) == 0 else { return (closed + " If it's already on, Wingsuit isn't running: open it.", true) }
        send(fd, o)
        guard let d = line(fd, limit: 2_000_000), let r = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let t = r["text"] as? String else { return ("Wingsuit closed before it answered.", true) }
        return (t, t == closed)
    }

    // MARK: MCP

    static let tools: [[String: Any]] = [
        ["name": "wingsuit_do",
         "description": "Ask Wilco, the user's Mac assistant, to do something on this Mac: work in real apps and the user's own browser, with their logins (\"add the Acme invoice to my Expenses sheet\", \"open the staging site in Chrome and tell me what the error says\"). Say the whole job in one plain request. Returns what happened. The user sees it happen and is asked before anything is sent, paid or deleted; a no is final.",
         "inputSchema": ["type": "object", "properties": ["task": ["type": "string", "description": "The whole job, in plain words"]], "required": ["task"]] as [String: Any]],
        ["name": "wingsuit_status", "description": "Is Wilco busy, and what did the last job you gave come to?", "inputSchema": ["type": "object", "properties": [String: Any]()] as [String: Any],
         "annotations": ["readOnlyHint": true]],
        ["name": "wingsuit_stop", "description": "Stop the job you gave Wilco.", "inputSchema": ["type": "object", "properties": [String: Any]()] as [String: Any]],
    ]

    // One message in, one out; nil for a notification.
    static func reply(to m: [String: Any], client: inout String, ask: ([String: Any]) -> (String, Bool)) -> [String: Any]? {
        guard let id = m["id"], !(id is NSNull) else { return nil }
        func ok(_ r: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": r] }
        let p = m["params"] as? [String: Any] ?? [:]
        switch m["method"] as? String {
        case "initialize":
            let name = (p["clientInfo"] as? [String: Any])?["name"] as? String ?? ""
            client = String(name.filter { $0.isLetter || $0.isNumber || " -_.".contains($0) }.prefix(40))
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            return ok(["protocolVersion": p["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": [String: Any]()], "serverInfo": ["name": "wingsuit", "version": version]])
        case "ping": return ok([:])
        case "tools/list": return ok(["tools": tools])
        case "tools/call":
            let task = ((p["arguments"] as? [String: Any])?["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let who = client.isEmpty ? "an AI tool" : client
            let (text, bad): (String, Bool)
            switch p["name"] as? String {
            case "wingsuit_do": (text, bad) = task.isEmpty ? ("task is empty.", true) : ask(["do": String(task.prefix(8000)), "from": who])
            case "wingsuit_status": (text, bad) = ask(["status": true])
            case "wingsuit_stop": (text, bad) = ask(["stop": true])
            default: return ["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool"]]
            }
            return ok(["content": [["type": "text", "text": text]], "isError": bad])
        default: return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]
        }
    }

    static func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        var client = ""
        while let l = readLine() {
            guard let m = (try? JSONSerialization.jsonObject(with: Data(l.utf8))) as? [String: Any], let r = reply(to: m, client: &client, ask: ask),
                  let d = try? JSONSerialization.data(withJSONObject: r, options: [.withoutEscapingSlashes]), let s = String(data: d, encoding: .utf8) else { continue }
            print(s)
            fflush(stdout)
        }
        exit(0)
    }

    static var command: String { "claude mcp add wingsuit -- \"\(Bundle.main.executablePath ?? "/Applications/Wingsuit.app/Contents/MacOS/Wingsuit")\" --mcp" }
}
