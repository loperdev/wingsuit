import AppKit
import ApplicationServices

// What has keyboard focus in the front app, and whether Enter there would send something.
// Listing and pressing controls lives in AppControl (Background.swift).
@MainActor
final class Screen {
    static let shared = Screen()

    private func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    private func label(_ el: AXUIElement) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute, kAXValueAttribute] {
            if let s = attr(el, key) as? String {
                let t = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { return String(t.prefix(80)) }
            }
        }
        // Electron buttons often carry their text in a child static text.
        for child in (attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(4) {
            if let s = attr(child, kAXValueAttribute) as? String ?? attr(child, kAXTitleAttribute) as? String, !s.isEmpty { return String(s.prefix(80)) }
        }
        return ""
    }

    static let chatApps: Set<String> = ["com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams", "net.whatsapp.WhatsApp",
                                        "com.apple.MobileSMS", "com.hnc.Discord", "ru.keepcoder.Telegram", "com.apple.mail", "com.microsoft.Outlook"]

    // Would pressing Enter send something? Always in a chat or mail app unless a search box has
    // focus (Slack's focus is often a message row, not a text box), or in any message composer.
    func enterSends() -> Bool {
        let f = focused()
        if f.description.hasPrefix("search field") { return false }
        if let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, Screen.chatApps.contains(app) { return true }
        return f.isComposer
    }

    var editing: Bool {
        guard AXIsProcessTrusted(), let el = attr(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return false }
        return ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(attr(el as! AXUIElement, kAXRoleAttribute) as? String ?? "")
    }

    // The field that currently has keyboard focus, e.g. `text area “Message to Sam”`.
    func focused() -> (description: String, isComposer: Bool) {
        guard AXIsProcessTrusted(), let el = attr(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return ("unknown field", false) }
        let e = el as! AXUIElement
        let role = (attr(e, kAXRoleAttribute) as? String ?? "").replacingOccurrences(of: "AX", with: "")
        let sub = attr(e, kAXSubroleAttribute) as? String ?? ""
        let text = label(e)
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let search = sub == "AXSearchField" || text.range(of: "search|find|jump to", options: [.regularExpression, .caseInsensitive]) != nil
        let composer = !search && (text.range(of: "\\b(message|reply|chat|compose|write)\\b", options: [.regularExpression, .caseInsensitive]) != nil
            || (Screen.chatApps.contains(app) && (role == "TextArea" || role == "TextField")))
        let kind = search ? "search field" : role.lowercased().isEmpty ? "field" : role.lowercased()
        return ("\(kind) “\(redactSecrets(String(text.prefix(60))))”", composer)
    }
}
