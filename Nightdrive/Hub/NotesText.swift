import Foundation

/// Notes' own idea of a note, as Nightdrive's plugins/notes/lib has it (store.py, rename.py, tags.py), for the app's
/// copy of `~/Notes` (Nightdrive #4074): what its title is, how its file is named after it, its heading line, its
/// excerpt and #tags. Keep these the same as the Python's: change both together.
enum NotesText {
    static let suffix = ".md"
    /// Notes' pictures (pictures.py EXTS): the other files the collection carries
    static let pictures = [".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".tif", ".tiff", ".avif", ".heic", ".svg"]
    static let nameMax = 80             // characters of a new note's file name, from its title (store.NAME_MAX)
    static let excerptMax = 120         // store.EXCERPT_MAX

    // MARK: Paths

    /// Nothing hidden: no part of the path starts with a dot (store.visible), and no empty part or `..`
    static func visible(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    static func isNote(_ path: String) -> Bool { path.hasSuffix(suffix) }

    static func isPicture(_ path: String) -> Bool {
        let lower = path.lowercased()
        return pictures.contains { lower.hasSuffix($0) }
    }

    /// The file's name without its suffix ("Work/Plan.md" → "Plan"), as Path.stem
    static func stem(_ path: String) -> String {
        let name = String(path.split(separator: "/").last ?? "")
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        return String(name[..<dot])
    }

    static func folder(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    // MARK: The title

    /// The note's first heading (`# …`) when it starts with one, else its file name (store.title_of)
    static func title(_ text: String, path: String) -> String {
        for line in lines(text) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if let m = firstMatch(#"^#{1,6}\s+(.+?)\s*#*\s*$"#, line) { return m[1] }
            return stem(path)
        }
        return stem(path)
    }

    /// A title as a file name, without .md (store.file_name): no slashes or control characters, spaces squeezed, no
    /// leading dot, at most nameMax characters; "Note" for nothing
    static func fileName(_ title: String) -> String {
        var name = String(title.unicodeScalars.map { s -> Character in
            s == "/" || s == "\\" || s.value < 0x20 ? " " : Character(s)
        })
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: #"^[\s.]+"#, with: "", options: .regularExpression)
        name = String(name.prefix(nameMax)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Note" : name
    }

    /// Whether a file's name is the one a note titled so gets: "Plan" or a numbered "Plan 2" (store.named_after)
    static func namedAfter(_ path: String, _ title: String) -> Bool {
        let pattern = "^" + NSRegularExpression.escapedPattern(for: fileName(title)) + #"( \d+)?$"#
        return stem(path).range(of: pattern, options: .regularExpression) != nil
    }

    /// Where a note titled so goes in `folder` (a path in the collection, "" the top), inside `root`: "Title.md", with
    /// a number when that is taken ("Title 2.md"). A name that differs only by case is taken too: two such are one file
    /// on iOS (the Hub's protocol.md › Path). `keep` is a renamed note's own path, which doesn't count as taken.
    static func newPath(_ title: String, folder: String, root: URL, keep: String? = nil) -> String {
        let name = fileName(title)
        let dir = HubFolder.join(root, folder)
        let keepName = keep.map { String($0.split(separator: "/").last ?? "") }
        let taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0 != keepName }.map { HubNames.normalized($0).lowercased() })
        let at = { (n: String) in folder.isEmpty ? n : "\(folder)/\(n)" }
        var file = name + suffix, n = 2
        // On a disk that ignores case (iOS) the note's own file answers for its other spellings: free for it too
        let own = { (p: String) in keep.map { p.lowercased() == $0.lowercased() } ?? false }
        while (taken.contains(file.lowercased()) || (exists(root, at(file)) && !own(at(file)))) && at(file) != keep {
            file = "\(name) \(n)\(suffix)"
            n += 1
        }
        return at(file)
    }

    private static func exists(_ root: URL, _ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: HubFolder.join(root, path).path)) != nil
    }

    // MARK: The heading line (rename.py)

    struct Head {
        var lead: String        // what is before the heading (blank lines)
        var line: String        // the heading line without its \r, "" when there is none
        var cr: Bool            // it ended in \r\n
        var rest: String        // the text after its line
    }

    static let heading = #"^(#{1,6})[ \t]+.*$"#

    /// The heading is the first line that isn't blank, if it is one; else there is none and the rest is the whole text
    static func splitHead(_ text: String) -> Head {
        let ls = text.components(separatedBy: "\n")
        for (i, line) in ls.enumerated() where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let bare = line.hasSuffix("\r") ? String(line.dropLast()) : line
            if bare.range(of: heading, options: .regularExpression) != nil {
                return Head(lead: ls[..<i].joined(separator: "\n") + (i > 0 ? "\n" : ""), line: bare, cr: bare != line,
                            rest: ls[(i + 1)...].joined(separator: "\n"))
            }
            break
        }
        return Head(lead: "", line: "", cr: false, rest: text)
    }

    /// The text with `head` as its heading line ("" takes it off, with the blank line under it)
    static func withHead(_ text: String, _ head: String) -> String {
        let h = splitHead(text)
        if h.line.isEmpty {
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(head)\n" : "\(head)\n\n\(text)"
        }
        if head.isEmpty { return h.rest.hasPrefix("\n") ? String(h.rest.dropFirst()) : h.rest }
        return "\(h.lead)\(head)\(h.cr ? "\r" : "")\n\(h.rest)"
    }

    /// The text with `title` as its heading, its level kept
    static func titled(_ text: String, _ title: String) -> String {
        let old = splitHead(text).line
        let level = old.isEmpty ? "#" : String(old.prefix { $0 == "#" })
        return withHead(text, "\(level) \(title)")
    }

    // MARK: What a listing shows

    /// A line of Markdown as it reads: a link's text, without the marks for bold, code, a list or a quote (store.plain)
    static func plain(_ line: String) -> String {
        var s = line.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^(?:[-*+>]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(\*\*|__|`|~~|(?<!\w)[*_](?=\S)|(?<=\S)[*_](?!\w))"#, with: "",
                                   options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first line that isn't a heading, as it reads
    static func excerpt(_ text: String) -> String {
        for line in lines(text) {
            let p = plain(line)
            if !p.isEmpty && !p.hasPrefix("#") { return p.count <= excerptMax ? p : String(p.prefix(excerptMax - 1)) + "…" }
        }
        return ""
    }

    private static let letter = "A-Za-z\\u00C0-\\u00D6\\u00D8-\\u00F6\\u00F8-\\u024F\\u0370-\\u03FF\\u0400-\\u04FF"
    private static let tagPattern = try! NSRegularExpression(
        pattern: "(?:^|(?<=[\\s(\\[]))#([\(letter)][\(letter)0-9_/-]*[\(letter)0-9_]|[\(letter)])")

    /// The note's #tags in the order they first come, each once (case aside): not in code or a link's address (tags.py)
    static func tags(_ text: String) -> [String] {
        var seen = Set<String>(), out: [String] = [], fenced = false
        for raw in lines(text) {
            if raw.range(of: #"^\s*(```|~~~)"#, options: .regularExpression) != nil { fenced.toggle(); continue }
            if fenced { continue }
            var line = raw.replacingOccurrences(of: "`[^`]*`", with: " ", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\]\([^)]*\)"#, with: "]", options: .regularExpression)
            let ns = line as NSString
            for m in tagPattern.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                var tag = ns.substring(with: m.range(at: 1))
                while tag.hasSuffix("/") { tag.removeLast() }
                if seen.insert(tag.lowercased()).inserted { out.append(tag) }
            }
        }
        return out
    }

    // MARK: Helpers

    /// The text's lines as Python's splitlines: \r\n, \n and \r end one
    static func lines(_ text: String) -> [String] {
        var out: [String] = []
        text.enumerateLines { line, _ in out.append(line) }
        return out
    }

    /// The groups of the pattern's first match in s ([0] the whole), or nil
    static func firstMatch(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }
}
