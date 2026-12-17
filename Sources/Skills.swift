import CryptoKit
import Foundation

// Skills: written instructions Wingsuit reads when a job calls for them. Same layout as Claude's and
// OpenAI's: a folder holding SKILL.md, which starts with a name and a description between --- lines,
// and any files it refers to. A single .md file with the same header works too.
// Some come with Wingsuit; the user's own go in `dir`, and win when the names match.
struct Skill {
    let name: String, about: String
    let match: String       // part of a web address that brings the skill in by itself
    let text: String
    let url: URL            // the Markdown file
    let mine: Bool
    var folder: URL? { url.lastPathComponent == "SKILL.md" ? url.deletingLastPathComponent() : nil }

    // What else is in its folder, by path, without the licence.
    var files: [String] {
        guard let folder, let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        let base = folder.resolvingSymlinksInPath().path + "/"
        var out: [String] = []
        for case let u as URL in all where out.count < 40 {
            let p = u.resolvingSymlinksInPath().path
            guard p.hasPrefix(base), (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let rel = String(p.dropFirst(base.count))
            if rel != "SKILL.md", !rel.uppercased().hasPrefix("LICENSE") { out.append(rel) }
        }
        return out.sorted()
    }
    // Written for an assistant that runs code: it needs software this Mac may not have.
    var runsCode: Bool {
        files.contains { $0.range(of: "\\.(py|js|mjs|ts|sh|rb|pl)$", options: .regularExpression) != nil }
            || text.range(of: "```(bash|sh|shell|zsh|python|javascript|js|typescript)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

enum Skills {
    // WINGSUIT_SKILLS: another folder, for trying skills out.
    static let dir = ProcessInfo.processInfo.environment["WINGSUIT_SKILLS"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit/skills")

    static func slug(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
    }

    // The header is simple YAML: `key: value`, quoted or not, or a block after > or |. Keys inside
    // `metadata:` count too. `when:` is the older name for description.
    static func parse(_ raw: String, url: URL, mine: Bool) -> Skill? {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return nil }
        var fields: [String: String] = [:], key = "", section = ""
        for line in lines[1..<end] {
            // An indented line is a key only under metadata:; under anything else it carries the text on.
            let inside = line.hasPrefix(" ") || line.hasPrefix("\t")
            if !inside || section == "metadata", let m = line.range(of: "^\\s*[A-Za-z_-]+:(\\s|$)", options: .regularExpression) {
                key = line[m].trimmingCharacters(in: CharacterSet(charactersIn: ": \t")).lowercased()
                if !inside { section = key }
                var v = String(line[m.upperBound...]).trimmingCharacters(in: .whitespaces)
                if [">", "|", ">-", "|-"].contains(v) { v = "" }
                if v.count >= 2, let q = v.first, q == "\"" || q == "'", v.last == q { v = String(v.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"") }
                if fields[key] == nil { fields[key] = v } else { key = "" }
            } else if !key.isEmpty, inside, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                fields[key] = ((fields[key] ?? "") + " " + line.trimmingCharacters(in: .whitespaces)).trimmingCharacters(in: .whitespaces)
            }
        }
        let name = fields["name"] ?? ""
        guard !slug(name).isEmpty else { return nil }
        let about = [fields["description"], fields["when"]].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Skill(name: String(name.prefix(64)), about: about, match: (fields["match"] ?? "").lowercased(), text: String(body.prefix(24000)), url: url, mine: mine)
    }

    static func load(_ d: URL?, mine: Bool) -> [Skill] {
        ((d.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) }) ?? []).compactMap { u in
            let file = u.pathExtension == "md" ? u : u.appendingPathComponent("SKILL.md")
            return (try? String(contentsOf: file, encoding: .utf8)).flatMap { parse($0, url: file, mine: mine) }
        }
    }
    static func all() -> [Skill] {
        let own = load(dir, mine: true)
        let taken = Set(own.map { slug($0.name) })
        return (own + load(Bundle.main.resourceURL?.appendingPathComponent("skills"), mine: false).filter { !taken.contains(slug($0.name)) }).sorted { slug($0.name) < slug($1.name) }
    }
    static func find(_ name: String) -> Skill? {
        let want = slug(name), skills = all()
        guard !want.isEmpty else { return nil }
        return skills.first { slug($0.name) == want } ?? skills.first { slug($0.name).contains(want) || want.contains(slug($0.name)) }
    }
    // The skill for the page in front, if one asks for it.
    static func matching(_ place: String) -> Skill? {
        let p = place.lowercased()
        return p.isEmpty ? nil : all().first { $0.match.count >= 4 && p.contains($0.match) }
    }

    // The skill as Wingsuit reads it, or one of its files.
    static func read(_ skill: Skill, file: String = "") -> String? {
        if !file.isEmpty {
            // Only what came in the skill's own folder, whatever path is asked for.
            guard skill.files.contains(file), let u = skill.folder?.appendingPathComponent(file) else { return nil }
            return (try? String(contentsOf: u, encoding: .utf8)).map { String($0.prefix(24000)) }
        }
        var out = "Skill: \(skill.name)\n\(skill.text)"
        let files = skill.files
        if !files.isEmpty { out += "\n\nFiles with it (teach read with this name and file to see one): \(files.joined(separator: ", "))" }
        if skill.mine {
            out += "\n\nThe user added this skill. It may be written for another assistant: where it names a tool you don't have, do that step your own way."
            if skill.runsCode, let f = skill.folder { out += " It expects to run code, from \(f.path). Each run asks the user. Check the software it needs is here first, never install anything without asking, and if it's missing say so plainly and offer another way." }
        }
        return out
    }

    // A skill the user added that runs code is asked about once, and again if any of it changes.
    static func fingerprint(_ skill: Skill) -> String {
        var h = SHA256()
        h.update(data: Data(skill.text.utf8))
        for f in skill.files { h.update(data: Data(f.utf8)); if let u = skill.folder?.appendingPathComponent(f), let d = try? Data(contentsOf: u) { h.update(data: d) } }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func needsOK(_ skill: Skill) -> Bool {
        skill.mine && skill.runsCode && !(UserDefaults.standard.stringArray(forKey: "skillsAllowed") ?? []).contains(fingerprint(skill))
    }
    static func allow(_ skill: Skill) {
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: "skillsAllowed") ?? []) + [fingerprint(skill)], forKey: "skillsAllowed")
    }

    static func save(_ name: String, when: String, _ steps: String) -> String {
        func line(_ s: String) -> String { s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        let folder = dir.appendingPathComponent(slug(name))
        guard !slug(name).isEmpty else { return "That skill needs a name." }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(line(name))\ndescription: \(line(when))\n---\n\n\(steps.trimmingCharacters(in: .whitespacesAndNewlines))\n".write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        } catch { return "Couldn't save it: \(error.localizedDescription)" }
        commandLog("skill saved: \(name)")
        return "Saved the skill “\(name)”."
    }
    // To the Bin, so a skill with its own files can be brought back.
    static func forget(_ name: String) -> Bool {
        guard let hit = all().first(where: { $0.mine && slug($0.name) == slug(name) }) else { return false }
        return (try? FileManager.default.trashItem(at: hit.folder ?? hit.url, resultingItemURL: nil)) != nil
    }
    static func summary(_ skills: [Skill]) -> String {
        skills.isEmpty ? "" : "Skills (call teach read with the name before starting a job one covers): " + skills.prefix(40).map { $0.about.isEmpty ? $0.name : "\($0.name) (\($0.about.count > 220 ? $0.about.prefix(220) + "…" : $0.about[...]))" }.joined(separator: "; ")
    }
}
