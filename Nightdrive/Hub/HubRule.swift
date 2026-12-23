import Foundation

/// A collection's rule for what the sync can't settle by itself (Nightdrive's config/hub/lib/apps.py): the Hub only
/// carries files and refuses a write made without seeing the latest version; what to do then is the app's to say.
///
/// - accept(path): which files belong to the collection;
/// - merge(path, base, mine, theirs): both sides edited since they last agreed (base): one file with both sides'
///   changes, or nil when the app can't; keepsBase(path) says which files it merges, so their agreed version is kept;
/// - keepBoth(path, data): an edit made here lost to the Hub's and couldn't be merged: keep this side too, so nothing
///   is lost. Returns the path of a new file in the collection to send as well, or nil;
/// - putAway(path): the file was deleted on another device: move it out of the app's sight, never unlink it;
/// - afterPull(paths): what to change in the files a sync just fetched before it sends this device's changes;
///   returns the paths it changed;
/// - moved(path, old, candidates): a rename is a new file and a deletion; of the paths new on one side, the one that is
///   path's content `old` under another name, or nil (Notes: a note's file follows its title);
/// - carry(path, to, edit, old): the other side edited path before it knew of the move: put the edit into `to`, false
///   when `to` was changed too (then both are kept as without a move);
/// - movedAway(path, to): path, its content in `to` now, goes here (the default puts it away as a deletion);
/// - deletionWins(path): whether path's deletion on one side wins over an edit of it on the other (the sync's rule is
///   that an edit wins and brings the file back). The default: never;
/// - goesWith(path): the path whose deletion here takes path with it (an Inbox message's file goes with its
///   message.json), so a file new from elsewhere isn't fetched into what was deleted here; nil (the default): path goes
///   on its own;
/// - mergeWithoutBase(path, mine, theirs): as merge, where no version was agreed (a first sync) or none is kept: nil (the
///   default) keeps both. Podcasts' files say by themselves which came last;
/// - refuses(path, data): content that isn't such a file is neither sent nor taken (Podcasts). The default: none.
///
/// The defaults are the cautious ones every app starts from: the other side of a conflict and a deleted file go to
/// the kept folder (HubFolder), where they wait for a person.
protocol HubRule: Sendable {
    var name: String { get }
    func accept(_ path: String) -> Bool
    func keepsBase(_ path: String) -> Bool
    func merge(_ path: String, base: Data, mine: Data, theirs: Data) -> Data?
    func keepBoth(_ path: String, _ data: Data, in folder: HubFolder) throws -> String?
    func putAway(_ path: String, in folder: HubFolder) throws
    func afterPull(_ paths: [String], in folder: HubFolder) -> [String]
    func moved(_ path: String, old: Data, candidates: [String], in folder: HubFolder) -> String?
    func carry(_ path: String, to: String, edit: Data, old: Data, in folder: HubFolder) -> Bool
    func movedAway(_ path: String, to: String, in folder: HubFolder) throws
    func deletionWins(_ path: String) -> Bool
    func goesWith(_ path: String) -> String?
    func mergeWithoutBase(_ path: String, mine: Data, theirs: Data) -> Data?
    func refuses(_ path: String, _ data: Data) -> Bool
}

extension HubRule {
    func accept(_ path: String) -> Bool { true }
    func keepsBase(_ path: String) -> Bool { false }
    func merge(_ path: String, base: Data, mine: Data, theirs: Data) -> Data? { nil }
    func afterPull(_ paths: [String], in folder: HubFolder) -> [String] { [] }
    func moved(_ path: String, old: Data, candidates: [String], in folder: HubFolder) -> String? { nil }
    func carry(_ path: String, to: String, edit: Data, old: Data, in folder: HubFolder) -> Bool { false }
    func movedAway(_ path: String, to: String, in folder: HubFolder) throws { try putAway(path, in: folder) }
    func deletionWins(_ path: String) -> Bool { false }
    func goesWith(_ path: String) -> String? { nil }
    func mergeWithoutBase(_ path: String, mine: Data, theirs: Data) -> Data? { nil }
    func refuses(_ path: String, _ data: Data) -> Bool { false }

    func keepBoth(_ path: String, _ data: Data, in folder: HubFolder) throws -> String? {
        let stamp = Self.stamp.string(from: Date())
        let dest = HubFolder.join(folder.kept("conflicts", name), "\(path) (\(folder.device) \(stamp))")
        try HubFolder.write(HubFolder.free(dest), data)
        return nil
    }

    func putAway(_ path: String, in folder: HubFolder) throws {
        let dest = HubFolder.free(HubFolder.join(folder.kept("trash", name), path))
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder.file(name, path), to: dest)
        HubFolder.tidy(folder.files(name), path)
    }

    private static var stamp: DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }
}

/// Tasks' collection (Nightdrive's plugins/tasks: a folder per list, an .ics file per task, and a task's attachments
/// in its `.files` folder beside it), as Nightdrive's config/hub/lib/tasks_rule.py has it (Nightdrive #3401):
///
/// - A task edited here and elsewhere is merged field by field from the version both last agreed on (TaskMerge, the
///   port of Tasks' merge.py): a value that lost goes in the task's notes.
/// - When it can't be (no agreed version: a first sync, a new Hub; a file that isn't a task), the Hub's stays in the
///   task's place and this device's becomes a task of its own beside it, with a UID of its own and the device after its
///   title ("Buy milk (iPhone)"), so both show and the person picks. It has no number: the first computer that syncs it
///   gives it one (Nightdrive #4072), as for a task added here.
/// - A task deleted elsewhere goes to the kept folder's trash (the default), never unlinked.
struct TasksRule: HubRule {
    let name = "tasks"
    /// This device's name in a merge's note and a kept copy's title ("iPhone")
    var device = "this device"

    func accept(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 || (parts.count == 3 && parts[1].hasSuffix(".files"))
    }

    func keepsBase(_ path: String) -> Bool {
        path.hasSuffix(".ics")
    }

    func merge(_ path: String, base: Data, mine: Data, theirs: Data) -> Data? {
        guard keepsBase(path) else { return nil }
        return TaskMerge.merge(base: base, mine: mine, theirs: theirs, here: device).map { Data($0.text.utf8) }
    }

    func keepBoth(_ path: String, _ data: Data, in folder: HubFolder) throws -> String? {
        guard path.hasSuffix(".ics"), path.split(separator: "/").count == 2, var task = VTodo(data: data) else {
            // A list's name renamed on two devices: the Hub's name stays, this one waits in the kept folder
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
            let dest = HubFolder.join(folder.kept("conflicts", name), "\(path) (\(folder.device) \(stamp))")
            try HubFolder.write(HubFolder.free(dest), data)
            return nil
        }
        let list = String(path.split(separator: "/")[0])
        let uid = UUID().uuidString.lowercased()
        task.put(ICSLine("UID", [], uid))
        task.set("SUMMARY", "\(task.get("SUMMARY")) (\(device))")
        // The original keeps its #N, which a session or a commit may name; a computer numbers the copy
        task.remove(TasksCopy.number)
        task.touch()
        let copy = "\(list)/\(TasksCopy.fileName(uid))"
        try HubFolder.write(folder.file(name, copy), task.data)
        return copy
    }
}
