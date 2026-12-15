import AppKit
import Security

// Secrets the model never sees: passwords and card numbers live in the login keychain under
// Wingsuit's own service name. Claude can list their names and ask for one to be filled into a
// field; the value goes straight from the keychain to the keyboard or the page.
@MainActor
enum Vault {
    static let service = "Wingsuit Vault"

    static func names() -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    static func get(_ name: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: name, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func set(_ name: String, _ value: String) -> Bool {
        delete(name)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: name, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func delete(_ name: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
        return SecItemDelete(q as CFDictionary) == errSecSuccess
    }

    // Finds a saved secret by a loose name ("github password" matches "GitHub password").
    static func find(_ query: String) -> String? {
        let q = query.lowercased().replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
        let words = Set(q.split(separator: " ").map(String.init))
        let scored = names().map { name -> (String, Int) in
            let n = name.lowercased()
            return (name, n == q ? 100 : words.filter { n.contains($0) }.count)
        }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        return scored.first?.0
    }

    // MARK: UI

    static func showManager() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Secrets Wingsuit can fill for you"
        let list = names()
        a.informativeText = (list.isEmpty ? "None saved yet." : list.joined(separator: "\n")) + "\n\nWingsuit never sees or speaks these; it only fills them into a field when you say so."
        a.addButton(withTitle: "Add…")
        a.addButton(withTitle: list.isEmpty ? "Close" : "Remove…")
        if !list.isEmpty { a.addButton(withTitle: "Close") }
        let r = a.runModal()
        if r == .alertFirstButtonReturn { add() } else if r == .alertSecondButtonReturn, !list.isEmpty { remove(list) }
    }

    private static func add() {
        let a = NSAlert()
        a.messageText = "Add a secret"
        a.informativeText = "A name you'd say out loud (“GitHub password”, “Amex card number”) and the value."
        let box = NSStackView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
        box.orientation = .vertical
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        name.placeholderString = "Name"
        let value = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        value.placeholderString = "Value"
        box.addArrangedSubview(name)
        box.addArrangedSubview(value)
        a.accessoryView = box
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = name
        guard a.runModal() == .alertFirstButtonReturn, !name.stringValue.isEmpty, !value.stringValue.isEmpty else { return }
        if !set(name.stringValue.trimmingCharacters(in: .whitespaces), value.stringValue) {
            let e = NSAlert()
            e.messageText = "Couldn't save to the keychain."
            e.runModal()
        }
    }

    private static func remove(_ list: [String]) {
        let a = NSAlert()
        a.messageText = "Remove which secret?"
        let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        pop.addItems(withTitles: list)
        a.accessoryView = pop
        a.addButton(withTitle: "Remove")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, let n = pop.titleOfSelectedItem else { return }
        delete(n)
    }
}
