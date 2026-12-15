import AppKit
import Network

// The Wingsuit for Chrome extension connects here over a WebSocket on the loopback interface. Only
// that extension (checked by its Origin, which Chrome sets and pages can't forge) is accepted.
// Each call is a JSON request with an id; the extension answers with the same id.
//
// Chrome loads the extension once per profile, and each copy only sees its own profile's windows.
// So every connected copy is kept, and page operations go to the copy that owns the Chrome window
// in front (found by matching the front tab's URL, which AppleScript reports across profiles).
@MainActor
final class Browser {
    static let shared = Browser()
    static let port: UInt16 = 47841
    // The ID follows from the key in extension/manifest.json, so it's the same on every Mac.
    static let extensionID = "pamgkdikfgeljgpebhgdilpcohbppbgk"

    struct NotConnected: LocalizedError {
        var errorDescription: String? { "The Wingsuit Chrome helper isn't connected. The user can turn it on from Wingsuit's Permissions window (◉ › Permissions…)." }
    }
    struct Failed: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private var listener: NWListener?
    private var conns: [NWConnection] = []
    private let queue = DispatchQueue(label: "wingsuit.browser")
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private(set) var connected = false { didSet { if connected != oldValue { onStatus(connected) } } }
    var onStatus: (Bool) -> Void = { _ in }
    var profiles: Int { conns.count }

    func start() {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setClientRequestHandler(queue) { _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value ?? ""
            let ok = origin == "chrome-extension://\(Browser.extensionID)"
            if !ok { log("browser: rejected connection from \(origin.isEmpty ? "(no origin)" : origin)") }
            return NWProtocolWebSocket.Response(status: ok ? .accept : .reject, subprotocol: nil)
        }
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Browser.port)!)
        params.allowLocalEndpointReuse = true
        do { listener = try NWListener(using: params) } catch {
            log("browser: listener failed: \(error)")
            return
        }
        listener?.stateUpdateHandler = { state in
            if case .failed(let e) = state { log("browser: listener \(e)") }
        }
        listener?.newConnectionHandler = { [weak self] c in
            Task { @MainActor in self?.accept(c) }
        }
        listener?.start(queue: queue)
    }

    private func accept(_ c: NWConnection) {
        conns.append(c)
        c.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.conns.contains(where: { $0 === c }) else { return }
                switch state {
                case .ready:
                    self.connected = true
                    log("browser: extension connected (\(self.conns.count) profile\(self.conns.count == 1 ? "" : "s"))")
                case .failed, .cancelled:
                    self.dropConnection(c)
                default: break
                }
            }
        }
        c.start(queue: queue)
        receive(c)
    }

    private func dropConnection(_ c: NWConnection) {
        guard conns.contains(where: { $0 === c }) else { return }
        conns.removeAll { $0 === c }
        connected = !conns.isEmpty
        log("browser: extension disconnected (\(conns.count) left)")
        if conns.isEmpty {
            for (_, w) in waiting { w.resume(throwing: NotConnected()) }
            waiting = [:]
        }
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self, self.conns.contains(where: { $0 === c }) else { return }
                if let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { self.handle(obj) }
                if error == nil { self.receive(c) } else { self.dropConnection(c) }
            }
        }
    }

    private func handle(_ msg: [String: Any]) {
        if let id = msg["id"] as? Int, let w = waiting.removeValue(forKey: id) {
            if let err = msg["error"] as? String { w.resume(throwing: Failed(message: err)) }
            else { w.resume(returning: msg["result"] as? [String: Any] ?? [:]) }
        }
        // "hello" and "ping" need no reply beyond the WebSocket's own.
    }

    // One request to one extension copy (the most recent one unless told otherwise).
    func call(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval = 25, on: NWConnection? = nil) async throws -> [String: Any] {
        guard connected, let c = on ?? conns.last else { throw NotConnected() }
        let id = nextID
        nextID += 1
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        let ctx = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        return try await withCheckedThrowingContinuation { cont in
            waiting[id] = cont
            c.send(content: body, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self] err in
                guard let err else { return }
                Task { @MainActor in self?.waiting.removeValue(forKey: id)?.resume(throwing: Failed(message: "Couldn't reach the Chrome helper: \(err)")) }
            })
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.waiting.removeValue(forKey: id)?.resume(throwing: Failed(message: "The page didn't respond in time."))
            }
        }
    }

    // The tab in Chrome's front window, whichever profile it belongs to.
    static func frontTab() -> (title: String, url: String)? {
        guard Chrome.running else { return nil }
        let (out, _) = Chrome.run("tell application \"Google Chrome\" to if (count windows) > 0 then return (URL of active tab of front window) & linefeed & (title of active tab of front window)")
        guard let out, let nl = out.firstIndex(of: "\n") else { return nil }
        return (String(out[out.index(after: nl)...]), String(out[..<nl]))
    }

    // Finds the extension copy and tab id for the Chrome window in front.
    private func frontTarget() async -> (NWConnection, Int)? {
        guard let front = Browser.frontTab() else { return nil }
        for c in conns {
            guard let r = try? await call("tabs", timeout: 1.5, on: c), let tabs = r["tabs"] as? [[String: Any]] else { continue }
            let active = tabs.filter { $0["active"] as? Bool == true }
            let hit = active.first { $0["url"] as? String == front.url }
                ?? active.first { ($0["url"] as? String)?.prefix(80) == front.url.prefix(80) }
                ?? active.first { $0["title"] as? String == front.title && !front.title.isEmpty }
            if let hit, let id = hit["id"] as? Int { return (c, id) }
        }
        return nil
    }

    // A page operation on the tab in front. With the helper in several profiles, the right copy is
    // picked; with it missing from the front window's profile, the error says so.
    func page(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval = 25) async throws -> [String: Any] {
        guard connected else { throw NotConnected() }
        if let (c, id) = await frontTarget() {
            var p = params
            p["tabId"] = id
            return try await call(method, p, timeout: timeout, on: c)
        }
        if let front = Browser.frontTab() {
            throw Failed(message: "The Chrome window in front (“\(front.title.prefix(60))”) belongs to a Chrome profile where the Wingsuit helper isn't connected. Tell the user: either add the helper to that profile from Wingsuit's Permissions window, or use the Chrome window where it already works.")
        }
        return try await call(method, params, timeout: timeout)
    }

    // Opening and switching tabs through the helper, with no AppleScript involved.
    func open(_ url: String, newTab: Bool) async throws { _ = try await call("navigate", ["url": url, "newTab": newTab]) }
    func show(_ query: String) async -> String {
        let tabs = ((try? await call("tabs"))?["tabs"] as? [[String: Any]]) ?? []
        let words = [query.lowercased()] + query.lowercased().split(separator: " ").map(String.init).filter { $0.count > 2 }
        for w in words {
            if let t = tabs.first(where: { (($0["title"] as? String ?? "") + " " + ($0["url"] as? String ?? "")).lowercased().contains(w) }), let id = t["id"] as? Int {
                _ = try? await call("activate", ["tabId": id])
                return "Tab: \(t["title"] as? String ?? "")"
            }
        }
        return "No tab matches “\(query)”."
    }

    // Every tab across every connected profile, the one in front marked.
    func allTabs() async -> [[String: Any]] {
        var out: [[String: Any]] = []
        let front = Browser.frontTab()
        for c in conns {
            guard let r = try? await call("tabs", timeout: 1.5, on: c), let tabs = r["tabs"] as? [[String: Any]] else { continue }
            for var t in tabs {
                t["front"] = t["active"] as? Bool == true && front != nil && (t["url"] as? String == front!.url || t["title"] as? String == front!.title)
                out.append(t)
            }
        }
        return out
    }

    // Where the unpacked extension lives for "Load unpacked": copied out of the app bundle so it
    // survives rebuilds, in Documents because Finder and file pickers hide ~/Library.
    static var installDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Wingsuit/Wingsuit for Chrome")
    }

    @discardableResult
    static func installExtensionFiles() -> Bool {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("chrome-extension"), FileManager.default.fileExists(atPath: src.path) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: installDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: installDir)
        do { try fm.copyItem(at: src, to: installDir) } catch {
            log("browser: couldn't copy extension: \(error)")
            return false
        }
        return true
    }
}
