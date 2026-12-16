import Foundation

/// The page's Notes view in the app (Nightdrive #4074, Companion's protocol.md › Notes): `GET /api/notes`,
/// `/api/notes/search|note|file` and `POST /api/notes/save|refile|trash` are answered here, from the app's own copy of
/// `~/Notes` (NotesCopy), never by the computer: the data goes through the Hub, with the computer on or off, and with no
/// network a change waits in the copy until the Hub answers. With no Hub set they go on to the computer as before
/// (AppScheme), whose Companion answers them through the `notes` command.
@MainActor
enum NotesAPI {
    static let copy = NotesCopy(root: HubService.shared.engine.folder.files("notes"))

    static func handles(method: String, path: String) -> Bool {
        guard HubService.shared.hubURL != nil else { return false }
        if method == "GET" { return ["/api/notes", "/api/notes/search", "/api/notes/note", "/api/notes/file"].contains(path) }
        return method == "POST" && ["/api/notes/save", "/api/notes/refile", "/api/notes/trash"].contains(path)
    }

    /// (status, body, type) for one of the view's requests
    static func answer(method: String, path: String, query: String?, body: Data?) async -> (Int, Data, String) {
        let items = query.flatMap { URLComponents(string: "?\($0)")?.queryItems } ?? []
        let q = { (name: String) in items.first { $0.name == name }?.value ?? "" }
        let copy = copy
        do {
            if method == "GET" {
                switch path {
                case "/api/notes/file":
                    let (data, type) = try copy.file(q("id"))
                    return (200, data, type)
                case "/api/notes/note":
                    return json(200, ["note": try copy.note(q("id"))])
                case "/api/notes/search":
                    let words = q("q")
                    return json(200, await Task.detached { Box(copy.search(words)) }.value.value)
                default:
                    // Off the main actor: a first read reads every note of the copy
                    let since = q("since")
                    var got = await Task.detached { Box(copy.read(since: since.isEmpty ? nil : since)) }.value.value
                    got["sync"] = TasksAPI.sync("notes")
                    return json(200, got)
                }
            }
            guard let body, let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                return json(400, ["error": "The body isn't JSON"])
            }
            let engine = HubService.shared.engine
            let change = NotesCopy.Change(write: { p, d in try await engine.write("notes", p, d) },
                                          remove: { p in await engine.remove("notes", p) })
            switch path {
            case "/api/notes/save": return json(200, try await copy.save(fields, change: change))
            case "/api/notes/refile": return json(200, try await copy.refile(fields, change: change))
            default: return json(200, try await copy.trash(fields, change: change))
            }
        } catch let c as NotesCopy.Conflict {
            return json(409, ["error": "It was saved elsewhere since you began writing: your text wasn't written over it.",
                              "conflict": true, "note": c.note])
        } catch let p as NotesCopy.Problem {
            return json(p.status, ["error": p.message])
        } catch {
            return json(500, ["error": "It didn't work: \(error.localizedDescription)"])
        }
    }

    private static func json(_ status: Int, _ value: [String: Any]) -> (Int, Data, String) {
        (status, (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8), "application/json")
    }
}

/// A JSON object handed from a read's task to the main actor, which alone uses it from then on
private struct Box: @unchecked Sendable {
    let value: [String: Any]
    init(_ value: [String: Any]) { self.value = value }
}
