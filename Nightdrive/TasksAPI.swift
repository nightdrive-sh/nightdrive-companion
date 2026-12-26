import Foundation

/// The page's Tasks view in the app (Nightdrive #3401, Companion's protocol.md › The Tasks view): `GET /api/tasks`
/// and `POST /api/tasks/add|edit|attach` (a new task's pictures, Nightdrive #4416) are answered here, and so is
/// `POST /api/tasks/undo` of an edit made here (#6034; the computer's own undos go on to it), from the app's own copy of Tasks (TasksCopy), never by the
/// computer: the data goes through the Hub, with the computer on or off, and with no network a change waits in the
/// copy until the Hub answers. With no Hub set they go on to the computer as before (AppScheme), whose Companion
/// answers them from its own files.
@MainActor
enum TasksAPI {
    static let copy = TasksCopy(root: HubService.shared.engine.folder.files("tasks"))

    static let undo = "/api/tasks/undo"

    /// body: an undo's, whose ids say whose it is
    static func handles(method: String, path: String, body: Data?) -> Bool {
        guard HubService.shared.hubURL != nil else { return false }
        return (method == "GET" && path == "/api/tasks") ||
            (method == "POST" && ["/api/tasks/add", "/api/tasks/edit", "/api/tasks/attach"].contains(path)) ||
            (method == "POST" && path == undo && TasksCopy.ownUndo(body))
    }

    /// (status, JSON) for one of the view's requests
    static func answer(method: String, path: String, query: String?, body: Data?) async -> (Int, [String: Any]) {
        if method == "GET" {
            let since = query.flatMap { URLComponents(string: "?\($0)")?.queryItems?.first { $0.name == "since" }?.value }
            let copy = copy
            // Off the main actor: a first read parses every file of the copy
            var got = await Task.detached { JSONBox(value: copy.read(since: since)) }.value.value
            got["sync"] = sync()
            return (200, got)
        }
        guard let body, let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return (400, ["error": "The body isn't JSON"])
        }
        let engine = HubService.shared.engine
        let write: TasksCopy.Write = { path, data, base in try await engine.write("tasks", path, data, base: base) }
        do {
            return (200, path.hasSuffix("/add") ? try await copy.add(fields, write: write)
                       : path.hasSuffix("/attach") ? try await copy.attach(fields, write: write)
                       : path == undo ? try await copy.undo(fields, write: write)
                       : try await copy.edit(fields, write: write))
        } catch let c as TasksCopy.Conflict {
            return (409, ["error": "The note changed meanwhile, in the same lines: it wasn't written over.",
                          "conflict": true, "note": c.note, "merged": c.merged])
        } catch let p as TasksCopy.Problem {
            return (400, ["error": p.message])
        } catch HubProblem.hub(let status, _, let message) {
            return (status, ["error": message])
        } catch {
            return (500, ["error": "It didn't work: \(error.localizedDescription)"])
        }
    }

    /// How the sync stands, for the view's line: reachable, offline, noHub or unknown; the changes waiting; the last;
    /// syncing while a sync is at `collection`, whose files then come one by one: the page keeps what it shows of
    /// them until it is through, so a look meanwhile doesn't draw each step (Nightdrive #5239)
    static func sync(_ collection: String = "tasks") -> [String: Any] {
        let s = HubService.shared.status
        let reach = switch s.reach {
        case .reachable: "reachable"
        case .unreachable: "offline"
        case .noHub: "noHub"
        case .unknown: "unknown"
        }
        return ["reach": reach, "pending": s.pending, "syncing": s.syncing && s.collection == collection,
                "last": TasksCopy.orNull(s.lastSync.map { Int($0.timeIntervalSince1970 * 1000) }),
                "problem": TasksCopy.orNull(s.problem)]
    }
}

/// A JSON object handed from the read's task to the main actor, which alone uses it from then on
private struct JSONBox: @unchecked Sendable {
    let value: [String: Any]
}
