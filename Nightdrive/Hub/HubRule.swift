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
///   returns the paths it changed.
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
}

extension HubRule {
    func accept(_ path: String) -> Bool { true }
    func keepsBase(_ path: String) -> Bool { false }
    func merge(_ path: String, base: Data, mine: Data, theirs: Data) -> Data? { nil }
    func afterPull(_ paths: [String], in folder: HubFolder) -> [String] { [] }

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
/// in its `.files` folder beside it). Its field-by-field merge, its numbers and its own way of keeping both sides come
/// with the Tasks view in the app (#3401); until then the kept folder holds a lost side. The agreed versions of tasks
/// are kept already, so that merge has its base from the first sync.
struct TasksRule: HubRule {
    let name = "tasks"

    func accept(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 || (parts.count == 3 && parts[1].hasSuffix(".files"))
    }

    func keepsBase(_ path: String) -> Bool {
        path.hasSuffix(".ics")
    }
}
