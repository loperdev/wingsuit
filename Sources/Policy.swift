import Foundation

// What an action does, and whether the user is asked first. Classes only ever go up: a rule can
// turn a click into something consequential, nothing can turn a payment into a plain click.
enum Effect: Int, Comparable {
    case read, navigate, edit, consequential
    static func < (a: Effect, b: Effect) -> Bool { a.rawValue < b.rawValue }
}

// Why something is consequential; paying, deleting and filling a secret are always asked.
enum Reason { case none, pay, delete, send, secret, other }

enum Autonomy: String, CaseIterable {
    case cautious, balanced, trusting
    var title: String {
        switch self {
        case .cautious: "Cautious: ask before any change"
        case .balanced: "Balanced: ask before sending, paying, deleting"
        case .trusting: "Trusting: ask only before paying or deleting"
        }
    }
}

enum Policy {
    static var autonomy: Autonomy {
        get { Autonomy(rawValue: UserDefaults.standard.string(forKey: "autonomy") ?? "") ?? .balanced }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "autonomy") }
    }

    // The hard floor: money, data loss and secrets are confirmed whatever the setting.
    static func needsOK(_ effect: Effect, _ reason: Reason = .none) -> Bool {
        if reason == .pay || reason == .delete || reason == .secret { return true }
        switch autonomy {
        case .cautious: return effect >= .edit
        case .balanced: return effect == .consequential
        case .trusting: return false  // pay/delete/secret already caught above
        }
    }

    private static func has(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static let payWords = "\\b(pay|buy|purchase|place order|book now|complete booking|confirm and pay|checkout|check out|subscribe|order now|reserve|make payment|pay now)\\b"
    static let deleteWords = "\\b(delete|remove|discard|empty (the )?(trash|bin)|move to (the )?(trash|bin)|erase|uninstall|cancel (booking|order|subscription)|unsubscribe)\\b"
    static let sendWords = "\\b(send|post|submit|reply|publish|share|transfer|tweet|comment|apply|sign out|log out)\\b"

    // A button or link about to be pressed, by its label and the page it's on.
    static func classify(label: String, url: String = "") -> (Effect, Reason) {
        let onPaymentPage = has(url, "checkout|payment|/pay\\b|purchase|booking|confirm|order|basket|cart")
        if has(label, payWords) || (onPaymentPage && has(label, "^(confirm|complete|continue|place|submit|finish|agree|next|book)\\b")) { return (.consequential, .pay) }
        if has(label, deleteWords) { return (.consequential, .delete) }
        if has(label, sendWords) || has(label, "\\bbook\\b") { return (.consequential, .send) }
        if label.trimmingCharacters(in: .whitespaces).isEmpty, onPaymentPage { return (.consequential, .other) }
        return (.navigate, .none)
    }

    // Enter on a web page: harmless in a search box, but anywhere else it may send or post.
    static func enterOnPage(hint: String, url: String) -> Reason {
        if has(url, "checkout|payment|/pay\\b|purchase") { return .pay }
        return has(hint, "\\b(search|find|filter|look ?up|jump to|go to|query|where|destination|postcode|location|address bar)|(^|\\s)q(\\s|$)") && !has(hint, "\\b(message|reply|comment|chat|compose|write|post|tweet|email|subject)\\b") ? .none : .send
    }

    // Shortcuts that delete or send by themselves. editing: the cursor is in text, where Delete only removes words.
    static func shortcut(_ keys: String, app: String, editing: Bool) -> Reason {
        let k = Set(keys.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init))
        let erase = !k.isDisjoint(with: ["delete", "backspace", "forwarddelete", "del"])
        if erase, !editing { return .delete }
        if erase, k.contains("shift"), !k.isDisjoint(with: ["cmd", "command", "super", "meta"]) { return .delete }
        if ["com.apple.mail", "com.microsoft.Outlook"].contains(app), !k.isDisjoint(with: ["cmd", "command", "super", "meta"]), k.contains("d") && k.contains("shift") || k.contains("return") || k.contains("enter") { return .send }
        return .none
    }

    // A shell command or AppleScript already judged risky by its own pattern list.
    static func classifyCommand(_ text: String) -> (Effect, Reason) {
        if has(text, "\\b(rm|rmdir|trash|delete|unlink|srm|shred|diskutil erase|format)\\b|key code (51|117)\\b") { return (.consequential, .delete) }
        if has(text, "\\b(mail|sendmail|curl -X POST|curl --data|send|post)\\b") { return (.consequential, .send) }
        return (.consequential, .other)
    }
}

// Which Mac apps Wingsuit may work in. Each app is approved once by voice and remembered; blocked
// apps are refused without a question. In background mode Wingsuit drives apps through Accessibility
// and asks before taking over the mouse and keyboard; full control skips that question.
enum AppControlMode: String { case background, full }

enum AppPolicy {
    // Never driven, whatever the user says: the lock screen, the password prompts, the screen saver.
    static let systemOnly: Set<String> = ["com.apple.loginwindow", "com.apple.SecurityAgent", "com.apple.ScreenSaver.Engine", "com.apple.UserNotificationCenter", "com.apple.systemuiserver", "com.apple.controlcenter"]

    static var mode: AppControlMode {
        get { AppControlMode(rawValue: UserDefaults.standard.string(forKey: "appControl") ?? "") ?? .background }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "appControl") }
    }

    // Bundle id → display name.
    static var allowed: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "appsAllowed") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "appsAllowed") }
    }
    static var denied: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "appsDenied") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "appsDenied") }
    }

    static func allow(_ id: String, name: String) {
        var d = denied; d[id] = nil; denied = d
        var a = allowed; a[id] = name; allowed = a
    }
    static func block(_ id: String, name: String) {
        var a = allowed; a[id] = nil; allowed = a
        var d = denied; d[id] = name; denied = d
    }
    static func forget(_ id: String) {
        var a = allowed; a[id] = nil; allowed = a
        var d = denied; d[id] = nil; denied = d
    }
    static func forgetAll() { allowed = [:]; denied = [:] }
}

// MARK: - Standing rules

// Answers the user wants remembered, in their own words. An allow rule skips the question for
// matching actions, an ask rule forces it, a never rule refuses outright. Ask beats allow, never
// beats both, and the floor (paying, deleting, secrets) is asked whatever the rules say.
struct Rule: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case allow, ask, deny
        var title: String {
            switch self {
            case .allow: "Allow without asking"
            case .ask: "Always ask"
            case .deny: "Never"
            }
        }
    }
    var id = UUID()
    var kind: Kind
    var text: String
    var created = Date()
}

enum Rules {
    private static let key = "rules"
    static var all: [Rule] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Rule].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key); judgements = [:] }
    }

    @discardableResult
    static func add(_ kind: Rule.Kind, _ text: String) -> Rule {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "?.!"))
        var list = all.filter { $0.text.caseInsensitiveCompare(t) != .orderedSame }
        let r = Rule(kind: kind, text: t)
        list.append(r)
        all = list
        return r
    }
    static func remove(_ id: UUID) { all = all.filter { $0.id != id } }
    // Removes the rules a few words identify; returns their texts.
    static func remove(matching words: String) -> [String] {
        let w = Self.words(words)
        guard !w.isEmpty else { return [] }
        let gone = all.filter { r in let rw = Set(Self.words(r.text)); return w.allSatisfy { x in rw.contains { stem($0, x) } } }
        all = all.filter { r in !gone.contains(r) }
        return gone.map(\.text)
    }

    // "Send “running late, start without me” in Slack?" → "Send a message in Slack": the standing
    // form of a one-off question, used as the rule text and as the key for a turn-long yes.
    static func generalise(_ question: String) -> String {
        var s = question
        s = s.replacingOccurrences(of: "[“\"‘']([^”\"’']{0,200})[”\"’']", with: "⟨$1⟩", options: .regularExpression)
        // Short quotes are labels ("Save"); long ones are message text.
        let sends = s.range(of: "^(send|post|reply|message|text|email|tweet)\\b", options: [.regularExpression, .caseInsensitive]) != nil
        while let r = s.range(of: "⟨[^⟩]*⟩", options: .regularExpression) {
            let inner = String(s[r].dropFirst().dropLast())
            s.replaceSubrange(r, with: inner.split(separator: " ").count > 3 ? (sends ? "a message" : "that") : inner)
        }
        s = s.replacingOccurrences(of: "\\b\\d[\\d,.:]*\\b", with: "some", options: .regularExpression)
        s = s.replacingOccurrences(of: "[?.!]+$", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    enum Verdict { case none, allow(Rule), ask(Rule), deny(Rule) }

    // Which rule, if any, covers this action. Word overlap first; when the rules are worded
    // differently from the question, a small model judges, once per wording.
    static func verdict(for action: String) async -> Verdict {
        let rules = all
        guard !rules.isEmpty else { return .none }
        var hits = rules.filter { matches($0, action) }
        if hits.isEmpty, let r = await judge(rules, action) { hits = [r] }
        if let d = hits.first(where: { $0.kind == .deny }) { return .deny(d) }
        if let a = hits.first(where: { $0.kind == .ask }) { return .ask(a) }
        if let a = hits.first(where: { $0.kind == .allow }) { return .allow(a) }
        return .none
    }

    private static let stop: Set<String> = ["a", "an", "the", "in", "on", "to", "of", "for", "and", "or", "with", "any", "all", "every", "from", "now", "my", "me", "wilco", "some", "that", "this", "it", "do", "about", "before"]
    static func words(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 }
    }
    // "sending" ~ "send", "emails" ~ "email": a shared stem of four letters or more.
    private static func stem(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let n = min(a.count, b.count)
        guard n >= 4 else { return false }
        return a.prefix(n) == b.prefix(n) && abs(a.count - b.count) <= 3
    }
    static func matches(_ rule: Rule, _ action: String) -> Bool {
        let rw = words(rule.text).filter { !stop.contains($0) }
        guard !rw.isEmpty else { return false }
        let aw = words(action)
        return rw.allSatisfy { r in aw.contains { stem(r, $0) } }
    }

    private static var judgements: [String: UUID?] = [:]
    private static func judge(_ rules: [Rule], _ action: String) async -> Rule? {
        let k = action.lowercased()
        if let cached = judgements[k] { return cached.flatMap { id in rules.first { $0.id == id } } }
        let list = rules.enumerated().map { "\($0.offset + 1). [\($0.element.kind.rawValue)] \($0.element.text)" }.joined(separator: "\n")
        let reply = await askClaude(system: "You match a proposed action against a user's standing rules. Reply with the number of the one rule the action is clearly an instance of, or 0 if none applies. A rule about one app, person or kind of thing does not cover others. Reply with the number only.",
                                    user: "Rules:\n\(list)\n\nAction: \(action)", maxTokens: 5)
        let n = Int(reply?.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) ?? "") ?? 0
        let hit = (1...max(1, rules.count)).contains(n) ? rules[n - 1] : nil
        judgements[k] = hit?.id
        return hit
    }
}

// What the user meant by their answer, beyond yes or no.
enum AnswerScope { case once, turn, always, never, alwaysAsk }
func answerScope(_ said: String) -> AnswerScope {
    let s = said.lowercased()
    func has(_ p: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }
    if has("always ask|ask (me )?(every|each) time|keep asking|check with me (every|each) time") { return .alwaysAsk }
    if has("\\balways\\b|don'?t ask (me )?again|no need to ask|from now on|stop asking|never ask|without asking") { return .always }
    if has("\\bnever\\b|don'?t ever|not ever|block (that|this|it)") { return .never }
    if has("for now|this task|this time|rest of (this|the)|until (i'?m|i am|we'?re) done|while (i'?m|i am) (doing|on) this|for the moment") { return .turn }
    return .once
}
func isNo(_ said: String) -> Bool {
    said.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        .range(of: "^(no|nope|nah|don'?t|do not|stop|cancel|negative|never|not now|leave it)\\b", options: .regularExpression) != nil
}

// MARK: - App tiers

// What Wingsuit may do in an app before asking: read its windows, press things, or type and run
// menu commands. Browsers and finance apps start read-only (web pages have their own tools;
// money moves by hand), terminals, editors and automation tools click-only, everything else full.
// The user raises a tier once by voice or in the window, and it's remembered.
enum AppTier: Int, Comparable, CaseIterable {
    case read, click, full
    static func < (a: AppTier, b: AppTier) -> Bool { a.rawValue < b.rawValue }
    var title: String { switch self { case .read: "Read"; case .click: "Click"; case .full: "Full" } }
    var detail: String {
        switch self {
        case .read: "look only"
        case .click: "look and press buttons, no typing"
        case .full: "look, press, type and run menu commands"
        }
    }
}

enum AppTiers {
    static let browsers: Set<String> = ["com.google.Chrome", "com.google.Chrome.canary", "com.apple.Safari", "com.microsoft.edgemac", "company.thebrowser.Browser", "company.thebrowser.dia", "com.brave.Browser", "org.mozilla.firefox", "com.openai.atlas", "ai.perplexity.comet", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]
    static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.github.wez.wezterm", "org.alacritty", "net.kovidgoyal.kitty", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.apple.dt.Xcode", "com.jetbrains.intellij", "com.sublimetext.4", "com.stairways.keyboardmaestro.editor", "org.hammerspoon.Hammerspoon", "com.hegenberg.BetterTouchTool", "com.apple.shortcuts", "com.apple.Automator", "com.apple.ScriptEditor2", "com.anthropic.claudefordesktop", "com.anysphere.sand", "com.openai.chat"]
    static let finance: Set<String> = ["com.webull.desktop", "com.tastytrade.desktop", "com.tradingview.tradingviewapp.desktop", "com.binance.desktop", "com.coinbase.desktop", "io.exodus.Exodus", "org.electrum.electrum", "com.ledger.live", "io.trezor.suite", "com.revolut.desktop", "com.apple.Passbook", "com.apple.Passwords", "com.agilebits.onepassword7", "com.1password.1password", "com.bitwarden.desktop"]

    static func defaultTier(_ id: String, name: String) -> AppTier {
        if browsers.contains(id) || finance.contains(id) { return .read }
        if terminals.contains(id) { return .click }
        let n = name.lowercased()
        if n.contains("trading") || n.contains("wallet") || n.contains("bank") || n.contains("password") { return .read }
        if n.contains("terminal") || n.contains("console") { return .click }
        return .full
    }
    static var overrides: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "appTiers") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "appTiers") }
    }
    static func tier(id: String, name: String) -> AppTier {
        overrides[id].flatMap(AppTier.init(rawValue:)) ?? defaultTier(id, name: name)
    }
    static func set(_ id: String, _ tier: AppTier) { var o = overrides; o[id] = tier.rawValue; overrides = o }
    static func reset(_ id: String) { var o = overrides; o[id] = nil; overrides = o }
}
