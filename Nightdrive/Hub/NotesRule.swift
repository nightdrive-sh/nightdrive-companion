import Foundation

/// Notes' collection (Nightdrive's plugins/notes: `~/Notes`, its notes and the pictures in them, in folders of any
/// depth), as Nightdrive's config/hub/lib/notes_rule.py and plugins/notes/lib/hub_rules.py have it (Nightdrive #3399,
/// #4074; the Hub's protocol.md › Apps' rules):
///
/// - A note edited here and elsewhere can't be merged line by line safely, so both are kept: the Hub's in its place,
///   this device's beside it as "Title (iPhone).md", its heading saying the same.
/// - A rename (the file follows the title) is a new file and a deletion on the Hub. Known again by its content (the same
///   bytes, or the same text after the heading), it doesn't bring the old name back when this side edited the note
///   meanwhile: the edit goes into the new name. An unchanged note renamed elsewhere just goes.
/// - A note deleted elsewhere goes to the kept folder's trash (the default), never unlinked.
struct NotesRule: HubRule {
    let name = "notes"
    /// This device's name in a kept copy's title ("iPhone")
    var device = "this device"

    func accept(_ path: String) -> Bool {
        NotesText.visible(path) && (NotesText.isNote(path) || NotesText.isPicture(path))
    }

    // A note's agreed text, for knowing it again after a rename (moved, carry); notes are small. A picture is known by
    // its own bytes
    func keepsBase(_ path: String) -> Bool {
        NotesText.isNote(path)
    }

    func keepBoth(_ path: String, _ data: Data, in folder: HubFolder) throws -> String? {
        try Self.copy(root: folder.files(name), path, data, device: device)
    }

    func moved(_ path: String, old: Data, candidates: [String], in folder: HubFolder) -> String? {
        Self.moved(path, old: old, candidates: candidates.filter(accept)) { HubFolder.read(folder.file(name, $0)) }
    }

    func carry(_ path: String, to: String, edit: Data, old: Data, in folder: HubFolder) -> Bool {
        guard let now = HubFolder.read(folder.file(name, to)),
              let out = Self.carried(path, old: old, movedNow: now, edit: edit) else { return false }
        if out != now { try? HubFolder.write(folder.file(name, to), out) }
        return true
    }

    // Its content is in `to`: nothing to keep in the trash
    func movedAway(_ path: String, to: String, in folder: HubFolder) throws {
        HubFolder.remove(folder.file(name, path))
        HubFolder.tidy(folder.files(name), path)
    }

    // MARK: hub_rules.py

    static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
    static func isText(_ data: Data) -> Bool { String(data: data, encoding: .utf8) != nil }

    /// The note without its heading line: what stays the same when only the title changes
    static func body(_ data: Data) -> String { NotesText.splitHead(text(data)).rest }
    static func head(_ data: Data) -> String { NotesText.splitHead(text(data)).line }

    /// Whether `other` (at otherPath) is `old` (path's content) under another name: the same bytes, or for a note the
    /// same text under another heading. A note with nothing but a heading isn't known by its text
    static func same(_ path: String, old: Data, other: Data, otherPath: String) -> Bool {
        guard ext(path) == ext(otherPath) else { return false }
        if old == other { return true }
        return NotesText.isNote(path) && !body(old).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            body(old) == body(other)
    }

    private static func ext(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[dot...].lowercased()
    }

    /// Of candidates (paths new on one side), the one that is `old` moved there, or nil. The same folder first, then
    /// the same bytes before the same text: a note moved to another folder keeps its name and its bytes
    static func moved(_ path: String, old: Data, candidates: [String], read: (String) -> Data?) -> String? {
        let folder = NotesText.folder(of: path)
        var found: [(Bool, Bool, String)] = []
        for c in candidates where c != path {
            guard let data = read(c), same(path, old: old, other: data, otherPath: c) else { continue }
            found.append((NotesText.folder(of: c) != folder, data != old, c))
        }
        return found.min { a, b in
            a.0 != b.0 ? !a.0 : a.1 != b.1 ? !a.1 : a.2 < b.2
        }?.2
    }

    /// The text to put in the note's new name: `edit` when the note there is still `old` as it moved, under its new
    /// heading when only the heading changed with the move and the edit kept the old one. nil when the moved note was
    /// edited too: then both are kept as without a move
    static func carried(_ path: String, old: Data, movedNow: Data, edit: Data) -> Data? {
        if movedNow == old { return edit }
        guard NotesText.isNote(path), isText(old), isText(edit), body(movedNow) == body(old) else { return nil }
        if head(edit) != head(old) { return edit }      // retitled on both sides: the edit's title wins
        return Data(NotesText.withHead(text(edit), head(movedNow)).utf8)
    }

    /// Writes this device's side of a conflict as a file of its own beside path; returns its path in the collection.
    /// A note gets "(device)" after its title, in its heading too when it has one, named as a new note is ("Plan
    /// (iPhone) 2.md" when that is taken); a picture after its name
    static func copy(root: URL, _ path: String, _ data: Data, device: String) throws -> String {
        let folder = NotesText.folder(of: path)
        let at = { (n: String) in folder.isEmpty ? n : "\(folder)/\(n)" }
        var out = data
        let next: (Int) -> String
        if NotesText.isNote(path) && isText(data) {
            var t = text(data)
            let title = "\(NotesText.title(t, path: path)) (\(device))"
            if !head(data).isEmpty { t = NotesText.titled(t, title) }
            out = Data(t.utf8)
            next = { _ in NotesText.newPath(title, folder: folder, root: root) }    // the next free name each time
        } else {
            let name = path.split(separator: "/").last.map(String.init) ?? path
            let stem = NotesText.stem(name), suffix = String(name.dropFirst(stem.count))
            next = { n in at("\(stem) (\(device))\(n > 1 ? " \(n)" : "")\(suffix)") }
        }
        for n in 1..<1000 {
            let target = next(n)
            let url = HubFolder.join(root, target)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                // Never over a file made meanwhile (the person saving a note of that name): the next name instead
                try out.write(to: url, options: [.withoutOverwriting])
                return target
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
