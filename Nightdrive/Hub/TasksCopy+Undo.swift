import Foundation

/// An edit taken back (Nightdrive #6034, Companion's protocol.md › The Tasks view, `POST /api/tasks/undo`): the edit
/// answers `undo`, ids of what it changed, and undoing one puts each file back as it was before it: a task done by
/// mistake is open and in Needs you again (what it waited for, its Ready, its plan), the tasks done inside it too.
///
/// As the computer's `tasks restore`, an undo never writes over what was changed since: a file the sync brought another
/// change into gets only this edit taken back (TaskMerge, with the file as the edit left it as the base), and where both
/// changed the same field nothing is written. The files are kept in memory only: the page offers an undo for a few
/// seconds, and a page or an app started again has forgotten it.
final class TasksUndo: @unchecked Sendable {
    struct File: Sendable {
        let path: String
        let before: Data
        let after: Data      // as the edit wrote it, before any merge by the write: the base for taking only it back
    }

    /// The app's own ids: the computer's are hex digits, so the two are never mixed up
    static let prefix = "app-"
    static let keep = 30

    private let lock = NSLock()
    private var kept: [(id: String, files: [File])] = []

    func add(_ files: [File]) -> String {
        let id = Self.prefix + UUID().uuidString.lowercased()
        lock.lock()
        defer { lock.unlock() }
        kept.append((id, files))
        if kept.count > Self.keep { kept.removeFirst(kept.count - Self.keep) }
        return id
    }

    func files(_ id: String) -> [File]? {
        lock.lock()
        defer { lock.unlock() }
        return kept.first { $0.id == id }?.files
    }

    func remove(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        kept.removeAll { $0.id == id }
    }
}

extension TasksCopy {
    /// Whether an undo's body names the app's own ids, which it answers itself; the computer's go on to it
    static func ownUndo(_ body: Data?) -> Bool {
        guard let body, let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let sids = fields["sids"] as? [String], !sids.isEmpty else { return false }
        return sids.allSatisfy { $0.hasPrefix(TasksUndo.prefix) }
    }

    /// `POST /api/tasks/undo`: { sids } → { undone }, each in turn, stopping at the first refused
    func undo(_ body: [String: Any], write: Write) async throws -> [String: Any] {
        guard let sids = body["sids"] as? [String], !sids.isEmpty else { throw Problem(message: "Nothing to undo") }
        for sid in sids {
            guard let files = undos.files(sid) else {
                throw Problem(message: "Nothing to undo: it is done already, or too old.")
            }
            // Every file looked at before any is written: one that can't go back leaves them all as they are
            let back = try files.map { file in
                let now = try load(file.path).read
                return (path: file.path, data: try Self.takenBack(file, now: now), now: now)
            }
            for b in back { try await write(b.path, b.data, b.now) }
            undos.remove(sid)
        }
        return ["undone": sids.count]
    }

    /// The file without the edit: as it was before it, or, changed since, as it is now with only the edit's own fields back
    static func takenBack(_ file: TasksUndo.File, now: Data) throws -> Data {
        let changed = Problem(message: "The task has changed since, so the undo would lose that: nothing was changed.")
        guard var task = VTodo(data: file.before), let after = VTodo(data: file.after) else { throw changed }
        // Newer than the edit, for the sync's newer-wins: the undo is the last change, not a return to an old one
        let seq = after.get("SEQUENCE")
        if !seq.isEmpty { task.put(ICSLine("SEQUENCE", [], seq)) }
        task.touch()
        if now == file.after { return task.data }
        guard let merged = TaskMerge.merge(base: file.after, mine: task.data, theirs: now), merged.lost.isEmpty else {
            throw changed
        }
        return Data(merged.text.utf8)
    }
}
