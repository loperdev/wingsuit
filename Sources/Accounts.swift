import Foundation

// Several Google accounts signed in at once: /u/0/, /u/1/… in the address says which. Opening /u/0/
// from a page on /u/1/ quietly changes whose mail it is, so the account in use is kept.
enum GoogleAccount {
    // The address the user last asked for by name, and when.
    @MainActor static var wanted: (email: String, at: Date)?

    static func email(in s: String) -> String? {
        s.range(of: "[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+", options: .regularExpression).map { s[$0].lowercased() }
    }
    private static let hosts = ["mail.google.com", "calendar.google.com", "docs.google.com", "drive.google.com", "contacts.google.com", "meet.google.com", "keep.google.com"]

    // The same address in the account of the page in front, unless one was named.
    static func keep(_ url: String, front: String, wanted: String?) -> String {
        guard let u = URLComponents(string: url), let host = u.host, hosts.contains(host), !url.contains("authuser=") else { return url }
        if let wanted { return add(wanted, to: url) }
        guard let f = URLComponents(string: front), let fh = f.host, hosts.contains(fh),
              let r = front.range(of: "/u/[0-9]+", options: .regularExpression) else { return url }
        let mine = String(front[r])
        if let n = url.range(of: "/u/[0-9]+", options: .regularExpression) { return url.replacingCharacters(in: n, with: mine) }
        return url
    }
    private static func add(_ email: String, to url: String) -> String {
        let parts = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return parts[0] + (parts[0].contains("?") ? "&" : "?") + "authuser=" + email + (parts.count > 1 ? "#" + parts[1] : "")
    }
    // A word of warning when the tab in front belongs to someone else's inbox.
    static func note(title: String, wanted: String?) -> String {
        guard let wanted, let here = email(in: title), here != wanted else { return "" }
        return "\n\nCareful: this tab is \(here), and the user last asked for \(wanted). Unless they have since asked for this one, switch to \(wanted) before reading or doing anything."
    }
}
