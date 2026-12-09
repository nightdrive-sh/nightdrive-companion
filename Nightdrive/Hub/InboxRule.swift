import Foundation

/// Inbox's collection (Nightdrive's config/inbox: a folder per message, `<id>/message.json` and its files beside it),
/// as Nightdrive's config/hub/lib/inbox_rule.py has it (Nightdrive #3513, #4075; the Hub's protocol.md › Apps' rules ›
/// inbox):
///
/// - message.json edited here and elsewhere is merged field by field (InboxMerge): read anywhere is read, archived
///   anywhere is archived, the newer update wins whole.
/// - A message's files never change once it is left (an update adds new names), so they need no rule of their own.
/// - `history/` (a computer's undo of an update) stays on that computer: it isn't the collection's.
/// - A message deleted elsewhere (its sender's undo, a message just left) just goes, with its folder: it never was the
///   user's to keep, so nothing goes to the kept folder's trash. So its deletion wins over an edit made meanwhile
///   elsewhere (#4914, Nightdrive #4680): a mark (read, archived, a task made) and its sender's update too, as the
///   deletion took the message's files, and the message.json the edit would bring back names them. A file an update
///   added elsewhere goes with its message taken back here (goesWith).
struct InboxRule: HubRule {
    static let collection = "inbox"
    static let message = "message.json"
    static let history = "history"

    let name = InboxRule.collection

    /// store.py's ID: 20261119-095210-a3f1, which sorts by time
    static func isID(_ s: some StringProtocol) -> Bool {
        let u = Array(s.utf8)
        guard u.count == 20, u[8] == UInt8(ascii: "-"), u[15] == UInt8(ascii: "-") else { return false }
        let digit = { (c: UInt8) in c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") }
        let hex = { (c: UInt8) in digit(c) || (c >= UInt8(ascii: "a") && c <= UInt8(ascii: "f")) }
        return u[0..<8].allSatisfy(digit) && u[9..<15].allSatisfy(digit) && u[16..<20].allSatisfy(hex)
    }

    func accept(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && Self.isID(parts[0]) && parts[1] != Self.history && !parts[1].hasPrefix(".") &&
            !parts[1].isEmpty
    }

    func keepsBase(_ path: String) -> Bool {
        path.hasSuffix("/" + Self.message)
    }

    func merge(_ path: String, base: Data, mine: Data, theirs: Data) -> Data? {
        guard keepsBase(path) else { return nil }
        return InboxMerge.merge(base: base, mine: mine, theirs: theirs)
    }

    func deletionWins(_ path: String) -> Bool {
        // Any file of a message: the edit that would win is message.json's (its files never change), and bringing it
        // back alone left a message without its pictures on every device (Nightdrive #4680)
        true
    }

    func goesWith(_ path: String) -> String? {
        // A file an update made elsewhere added, its message taken back here: deleted, not fetched into an empty folder
        let parts = path.split(separator: "/")
        guard parts.count == 2, parts[1] != Self.message else { return nil }
        return "\(parts[0])/\(Self.message)"
    }

    func putAway(_ path: String, in folder: HubFolder) throws {
        if keepsBase(path) {
            // The message is gone: its files with it (their deletions, coming after, find nothing left to do)
            HubFolder.remove(folder.file(name, path).deletingLastPathComponent())
            return
        }
        HubFolder.remove(folder.file(name, path))
        HubFolder.tidy(folder.files(name), path)
    }
}
