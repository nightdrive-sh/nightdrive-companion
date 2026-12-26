import CryptoKit
import Foundation

/// The page's Tasks view from the app's own copy of Tasks (Nightdrive #3401): what Companion's protocol.md › The Tasks
/// view says `GET /api/tasks` and `POST /api/tasks/add|edit|undo` answer, the same JSON as the computer's
/// config/companion/lib/taskview.py, read from and written to the copy (HubFolder's files/tasks), which the sync takes
/// to the Hub. So the view works with the computer off and with no network: a change waits in the copy until the Hub
/// answers.
///
/// A task is changed in its file line by line (VTodo), so what the app doesn't know stays as it came. A task added
/// here gets no number: the first computer that syncs it gives it one (#4072), and the page reads it "new" until then.
/// Each file's parse is kept until its size or time changes, so the page's look every few seconds costs a stat each.
final class TasksCopy: @unchecked Sendable {
    static let number = "X-NIGHTDRIVE-NUMBER"
    static let kinds = ["bug", "feature", "idea"]
    static let doneDays = 2.0           // a task done within this many days is still sent (taskview.DONE_DAYS)
    static let titleMax = 500
    static let noteMax = 100_000
    /// The file that makes a folder Tasks' quick tasks' (Nightdrive #4488, Tasks' store.QUICK_MARK): a vdir like a
    /// list's, so the Hub carries it, but no list (#4506): not a project here, its tasks in no list
    static let quickMark = "quick"
    /// Fields that say a task waits for the user, is ready or has a plan ready: a done task has none (Tasks' close)
    static let cleared = ["X-NIGHTDRIVE-WAITING", "X-NIGHTDRIVE-WAITING-AT", "X-NIGHTDRIVE-WAITING-BY",
                          "X-NIGHTDRIVE-READY", "X-NIGHTDRIVE-PLAN"]

    struct Problem: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The note's lines the page changed were changed elsewhere too since it read them (409): nothing was written.
    /// note: it as it is now; merged: both versions in it
    struct Conflict: Error {
        let note: String
        let merged: String
    }

    let root: URL
    let undos = TasksUndo()          // the edits that can be taken back (TasksCopy+Undo)
    private let lock = NSLock()
    private var parsed: [String: (stamp: [Double], json: [String: Any]?)] = [:]
    private var paths: [String: String] = [:]       // uid: list/file.ics, from the last read

    init(root: URL) {
        self.root = root
    }

    static func fileName(_ uid: String) -> String {
        let safe = uid.unicodeScalars.map { c -> String in
            c.isASCII && (CharacterSet.alphanumerics.contains(c) || "@._-".unicodeScalars.contains(c)) ? String(c) : "_"
        }.joined()
        return (safe.isEmpty ? "task" : safe) + ".ics"
    }

    // MARK: Reading

    static func kind(_ task: VTodo) -> String {
        for i in task.own() where task.lines[i].name == "CATEGORIES" {
            for v in categories(task.lines[i].value) {
                let k = v.trimmingCharacters(in: .whitespaces).lowercased()
                if kinds.contains(k) { return k }
            }
        }
        return ""
    }

    /// A CATEGORIES value as its texts, split at the commas that aren't escaped, each still escaped (kind.py)
    static func categories(_ value: String) -> [String] {
        var out: [String] = [], cur = "", esc = false
        for ch in value {
            if esc { cur.append(ch); esc = false } else if ch == "\\" { cur.append(ch); esc = true } else if ch == "," {
                out.append(cur); cur = ""
            } else { cur.append(ch) }
        }
        out.append(cur)
        return out.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func parent(_ task: VTodo) -> String? {
        guard let l = task.line("RELATED-TO"), (l.param("RELTYPE") ?? "PARENT").uppercased() == "PARENT" else { return nil }
        let v = l.value.trimmingCharacters(in: .whitespaces)
        return v.isEmpty ? nil : v
    }

    static func isDone(_ task: VTodo) -> Bool {
        ["COMPLETED", "CANCELLED"].contains(task.get("STATUS").uppercased()) || task.line("COMPLETED") != nil
    }

    /// Its place in the list (order.py): its own value, else the seconds from 2001 to its creation, in UTC
    static func order(_ task: VTodo) -> Int {
        let v = task.get("X-APPLE-SORT-ORDER").trimmingCharacters(in: .whitespaces)
        if ICS.isDigits(v.hasPrefix("-") ? String(v.dropFirst()) : v), let n = Int(v) { return n }
        guard let made = task.time("CREATED")?.date else { return 0 }
        return Int(made.timeIntervalSince(Date(timeIntervalSinceReferenceDate: 0)))
    }

    /// 0 high, 1 normal, 2 low: the tier it sorts in before its order among those due together (Tasks' order.rank,
    /// Nightdrive #4871): X-NIGHTDRIVE-PLACED, where a move on the desktop put it, else its priority's
    static func rank(_ task: VTodo) -> Int {
        let tiers = ["high", "normal", "low"]
        if let i = tiers.firstIndex(of: task.get("X-NIGHTDRIVE-PLACED").trimmingCharacters(in: .whitespaces).lowercased()) {
            return i
        }
        let p = task.get("PRIORITY", "0").trimmingCharacters(in: .whitespaces)
        let n = ICS.isDigits(p) ? Int(p) ?? 0 : 0
        return (1...4).contains(n) ? 0 : n >= 6 ? 2 : 1
    }

    /// JSON's null for nil: JSONSerialization takes NSNull, not an Optional
    static func orNull(_ v: Any?) -> Any { v ?? NSNull() }

    static func json(list: String, _ task: VTodo) -> [String: Any] {
        let p = task.get("PRIORITY", "0")
        let n = ICS.isDigits(p) ? Int(p) ?? 0 : 0
        let num = task.get(number)
        return ["uid": task.get("UID"), "list": list, "title": task.get("SUMMARY"), "note": task.get("DESCRIPTION"),
                "due": orNull(task.time("DUE")?.text), "done": isDone(task),
                "completed": orNull(task.time("COMPLETED")?.text), "kind": kind(task),
                "number": orNull(ICS.isDigits(num) ? Int(num) : nil), "parent": orNull(parent(task)),
                "priority": (1...4).contains(n) ? "high" : n >= 6 ? "low" : "", "order": order(task),
                "rank": rank(task), "created": orNull(task.time("CREATED")?.text)].merging(needs(task)) { a, _ in a }
    }

    /// What Needs you reads in the task's own file (Nightdrive #4198, taskview.needs): its session's id, why it waits
    /// and since when (the last change for one set before that was kept, as track.waiting_at), which task's session
    /// asks it, when Claude said it is ready or its plan is, the plan accepted, its steps (#4199). A done task waits for
    /// nothing
    static func needs(_ task: VTodo) -> [String: Any] {
        let done = isDone(task)
        let field = { (name: String) in task.get(name).trimmingCharacters(in: .whitespaces) }
        let waiting = done ? "" : field("X-NIGHTDRIVE-WAITING")
        let since = waiting.isEmpty ? "" : [field("X-NIGHTDRIVE-WAITING-AT"), field("LAST-MODIFIED"), field("DTSTAMP")]
            .first { !$0.isEmpty } ?? ""
        let by = field("X-NIGHTDRIVE-WAITING-BY")
        return ["session": field("X-NIGHTDRIVE-SESSION"), "waiting": waiting, "waiting_at": since,
                "waiting_by": ICS.isDigits(by) ? Int(by) ?? 0 : 0,
                "ready_at": done ? "" : field("X-NIGHTDRIVE-READY"), "plan_at": done ? "" : field("X-NIGHTDRIVE-PLAN"),
                "accepted": !field("X-NIGHTDRIVE-PLAN-ACCEPTED").isEmpty, "steps": steps(task)]
    }

    /// The steps of the user's own its Done asks about (Nightdrive #4205, Tasks' steps.of): X-NIGHTDRIVE-STEPS, a JSON
    /// list of {text, cmd, done}; [] when it has none or the field isn't readable
    static func steps(_ task: VTodo) -> [[String: String]] {
        guard let data = task.get("X-NIGHTDRIVE-STEPS").data(using: .utf8),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return list.compactMap { item in
            guard let s = item as? [String: Any], let text = s["text"] as? String, !text.isEmpty else { return nil }
            return ["text": text, "cmd": s["cmd"] as? String ?? "", "done": s["done"] as? String ?? ""]
        }
    }

    /// A list's icon, colour, place among the pinned or the rest and whether it is archived (taskview.look): files in
    /// its folder beside displayname, which the Hub syncs with it
    static func look(_ dir: URL) -> [String: Any] {
        let read = { (name: String) in
            String(((try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        }
        let icon = read("icon"), color = String(read("color").prefix(7)), pinned = read("pinned")
        let place = read("place")
        let iconOK = !icon.isEmpty && icon.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        let colorOK = color.count == 7 && color.hasPrefix("#") && color.dropFirst().allSatisfy(\.isHexDigit)
        return ["icon": iconOK ? icon : "", "color": colorOK ? color.lowercased() : "",
                "pinned": ICS.isDigits(pinned) ? Int(pinned) ?? 0 : 0,
                "place": ICS.isDigits(place) ? Int(place) ?? 0 : 0,
                "archived": FileManager.default.fileExists(atPath: dir.appendingPathComponent("archived").path)]
    }

    /// Whether a folder of the copy is the quick tasks' (store.is_quick): its marker is a file
    static func isQuick(_ dir: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(quickMark).path, isDirectory: &isDir)
            && !isDir.boolValue
    }

    /// `GET /api/tasks`: { version, today, lists, tasks, source }, or { version, same } while `since` is the version
    func read(since: String? = nil, now: Date = Date()) -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        var lists: [[String: Any]] = [], files: [(list: String, path: String, url: URL, stamp: [Double])] = []
        let dirs = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        for d in dirs {
            let dir = root.appendingPathComponent(d)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue, !Self.isQuick(dir) else { continue }
            let named = (try? String(contentsOf: dir.appendingPathComponent("displayname"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            lists.append(["id": d, "name": named.isEmpty ? d : named].merging(Self.look(dir)) { a, _ in a })
            for f in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
            where f.hasSuffix(".ics") && !f.hasPrefix(".") {
                let url = dir.appendingPathComponent(f)
                guard let a = try? fm.attributesOfItem(atPath: url.path) else { continue }
                let stamp = [(a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, Double((a[.size] as? Int) ?? 0)]
                files.append((d, "\(d)/\(f)", url, stamp))
            }
        }
        let name = { (l: [String: Any]) in (l["name"] as? String ?? "").lowercased() }
        lists.sort { name($0) < name($1) }
        // A list's look is part of the version: a new icon, colour or place is a change to read
        let sig = files.map { "\($0.path)\t\($0.stamp[0])\t\($0.stamp[1])" }.joined(separator: "\n") + "\n" +
            lists.map { l in ["id", "name", "icon", "color", "pinned", "place", "archived"].map { "\(l[$0] ?? "")" }.joined(separator: "\t") }
                .joined(separator: "\n")
        let version = String(SHA256.hash(data: Data(sig.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
        if let since, since == version { return ["version": version, "same": true] }

        var tasks: [[String: Any]] = [], seen = Set<String>()
        paths = [:]
        for f in files {
            seen.insert(f.path)
            var entry = parsed[f.path]
            if entry == nil || entry!.stamp != f.stamp {
                let task = (try? Data(contentsOf: f.url)).flatMap { VTodo(data: $0) }
                entry = (f.stamp, task.map { Self.json(list: f.list, $0) })
                parsed[f.path] = entry
            }
            if let j = entry?.json {
                tasks.append(j)
                paths[j["uid"] as! String] = f.path
            }
        }
        for gone in Set(parsed.keys).subtracting(seen) { parsed[gone] = nil }
        return ["version": version, "today": ICSTime.local(now).text.prefix(10).description, "lists": lists,
                "tasks": Self.shown(tasks, now: now), "source": "app"]
    }

    /// The open tasks and those done in the last days, each with its inner tasks' count (of all of them)
    static func shown(_ tasks: [[String: Any]], now: Date) -> [[String: Any]] {
        let since = ICSTime.local(now.addingTimeInterval(-doneDays * 86400)).text
        var inner: [String: [String: Int]] = [:]
        for t in tasks {
            guard let p = t["parent"] as? String else { continue }
            inner[p, default: ["open": 0, "done": 0]][(t["done"] as? Bool) == true ? "done" : "open"]! += 1
        }
        return tasks.compactMap { t in
            if (t["done"] as? Bool) == true {
                guard let c = t["completed"] as? String, c >= since else { return nil }
            }
            var t = t
            t["inner"] = inner[t["uid"] as! String] ?? ["open": 0, "done": 0]
            return t
        }
    }

    func one(_ uid: String) -> [String: Any]? {
        (read()["tasks"] as? [[String: Any]])?.first { $0["uid"] as? String == uid }
    }

    // MARK: Changes

    /// Writes a file of the copy: the app passes its engine's write, which sends it to the Hub as soon as it answers.
    /// `base`: the file as it was read for this change (nil for a new file), so the engine merges the change into a
    /// version the sync brought between the read and the write rather than write over it (HubEngine.write, #4780)
    typealias Write = @Sendable (_ path: String, _ data: Data, _ base: Data?) async throws -> Void

    /// list/file.ics of a task, from the last read (or a new one); TasksCopy+Attach uses it too
    func path(of uid: String) throws -> String {
        lock.lock()
        let known = paths[uid]
        lock.unlock()
        if let known { return known }
        _ = read()
        lock.lock()
        defer { lock.unlock() }
        guard let p = paths[uid] else { throw Problem(message: "No such task") }
        return p
    }

    /// A task's file, parsed, and as it was read (the write's base); TasksCopy+Undo uses it too
    func load(_ path: String) throws -> (task: VTodo, read: Data) {
        guard let data = HubFolder.read(HubFolder.join(root, path)), let t = VTodo(data: data) else {
            throw Problem(message: "No such task")
        }
        return (t, data)
    }

    static func text(_ body: [String: Any], _ name: String, most: Int, need: Bool = false) throws -> String? {
        guard let raw = body[name], !(raw is NSNull) else {
            if need { throw Problem(message: "No \(name)") }
            return nil
        }
        guard let v = raw as? String else { throw Problem(message: "No \(name)") }
        let t = name == "title" ? v.trimmingCharacters(in: .whitespacesAndNewlines) : v
        if need && t.isEmpty { throw Problem(message: "No \(name)") }
        if v.count > most { throw Problem(message: "The \(name) is too long") }
        return t
    }

    /// The page's due: "YYYY-MM-DD", "YYYY-MM-DDTHH:MM", or "" / null for none
    static func due(_ raw: Any?) throws -> ICSTime? {
        guard let s = raw as? String, !s.isEmpty else { return nil }
        let p = s.split(whereSeparator: { $0 == "-" || $0 == "T" || $0 == ":" }).map { Int($0) }
        let shape = s.count == 10 ? 3 : s.count == 16 ? 5 : 0
        guard shape > 0, p.count == shape, p.allSatisfy({ $0 != nil }) else {
            throw Problem(message: "A due is YYYY-MM-DD or YYYY-MM-DDTHH:MM")
        }
        let n = p.map { $0! }
        return shape == 3 ? .date(year: n[0], month: n[1], day: n[2])
            : .local(year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4], second: 0)
    }

    static func setKind(_ task: inout VTodo, _ kind: String) throws {
        let k = kind.trimmingCharacters(in: .whitespaces).lowercased()
        let want = k == "none" ? "" : k
        guard want.isEmpty || kinds.contains(want) else { throw Problem(message: "No type \(kind): bug, feature or idea") }
        var others: [String] = []
        for i in task.own() where task.lines[i].name == "CATEGORIES" {
            others += categories(task.lines[i].value).filter { !kinds.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }
        }
        task.remove("CATEGORIES")
        let values = others + (want.isEmpty ? [] : [want])
        if !values.isEmpty { task.put(ICSLine("CATEGORIES", [], values.joined(separator: ","))) }
    }

    static func close(_ task: inout VTodo) {
        task.set("STATUS", "COMPLETED")
        task.put(ICSLine("COMPLETED", [], ICS.stamp()))
        task.put(ICSLine("PERCENT-COMPLETE", [], "100"))
        for f in cleared { task.remove(f) }
    }

    static func reopen(_ task: inout VTodo) {
        task.set("STATUS", "NEEDS-ACTION")
        task.remove("COMPLETED")
        task.remove("PERCENT-COMPLETE")
    }

    static func uid(_ body: [String: Any], _ name: String = "uid") throws -> String? {
        guard let raw = body[name], !(raw is NSNull) else { return nil }
        guard let v = raw as? String, !v.isEmpty, v.count <= 200,
              v.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "@._:-".unicodeScalars.contains($0)) })
        else { throw Problem(message: "No such task") }
        return v
    }

    /// `POST /api/tasks/add`: { title, list, due?, kind?, parent? } → { task }
    func add(_ body: [String: Any], write: Write) async throws -> [String: Any] {
        let title = try Self.text(body, "title", most: Self.titleMax, need: true)!
        let up = try Self.uid(body, "parent")
        let list: String
        if let up { list = String(try path(of: up).split(separator: "/")[0]) } else {
            list = body["list"] as? String ?? ""
            var isDir: ObjCBool = false
            guard !list.isEmpty, !list.hasPrefix("."), !list.contains("/"),
                  FileManager.default.fileExists(atPath: root.appendingPathComponent(list).path, isDirectory: &isDir),
                  isDir.boolValue, !Self.isQuick(root.appendingPathComponent(list)) else {
                throw Problem(message: "No such list")
            }
        }
        var task = VTodo.new(title)
        try Self.setKind(&task, body["kind"] as? String ?? "")
        if let d = try Self.due(body["due"]) { task.setTime("DUE", d) }
        if let up { task.put(ICSLine("RELATED-TO", [ICSParam(key: "RELTYPE", value: "PARENT")], up)) }
        let uid = task.get("UID")
        try await write("\(list)/\(Self.fileName(uid))", task.data, nil)
        guard let made = one(uid) else { throw Problem(message: "The task wasn't written") }
        return ["task": made]
    }

    /// `POST /api/tasks/edit`: { uid, title?, due?, note?, note_base?, done? } → { task, undo }; done closes the tasks
    /// inside it too. undo: the ids `undo` takes back (TasksCopy+Undo). note_base: the note it was written from, so that what the sync brought meanwhile stays (NoteMerge)
    func edit(_ body: [String: Any], write: Write) async throws -> [String: Any] {
        guard let uid = try Self.uid(body) else { throw Problem(message: "No such task") }
        let path = try path(of: uid)
        let loaded = try load(path)
        var task = loaded.task
        if body["title"] != nil { task.set("SUMMARY", try Self.text(body, "title", most: Self.titleMax, need: true)!) }
        if body["note"] != nil {
            var note = try Self.text(body, "note", most: Self.noteMax) ?? ""
            if let base = try Self.text(body, "note_base", most: Self.noteMax) {
                let now = task.get("DESCRIPTION")
                let merged = NoteMerge.merge(base: base, mine: note, theirs: now)
                if merged.clash { throw Conflict(note: NoteMerge.plain(now), merged: merged.note) }
                note = merged.note
            }
            task.set("DESCRIPTION", note)
        }
        if body.keys.contains("due") { task.setTime("DUE", try Self.due(body["due"])) }
        var inside: [String] = []
        if let done = body["done"] as? Bool, done != Self.isDone(task) {
            if done { Self.close(&task); inside = openInside(uid) } else { Self.reopen(&task) }
        }
        task.touch()
        try await write(path, task.data, loaded.read)
        var changed = [TasksUndo.File(path: path, before: loaded.read, after: task.data)]
        for p in inside {
            guard let inner = try? load(p), !Self.isDone(inner.task) else { continue }
            var t = inner.task
            Self.close(&t)
            t.touch()
            try await write(p, t.data, inner.read)
            changed.append(TasksUndo.File(path: p, before: inner.read, after: t.data))
        }
        guard let now = one(uid) else { throw Problem(message: "No such task") }
        return ["task": now, "undo": [undos.add(changed)]]
    }

    /// The paths of the open tasks inside a task, and inside those, from the last read
    private func openInside(_ uid: String) -> [String] {
        let tasks = (read()["tasks"] as? [[String: Any]]) ?? []
        lock.lock()
        defer { lock.unlock() }
        var out: [String] = [], queue = [uid], seen = Set<String>()
        while let u = queue.popLast(), out.count < 500 {
            for t in tasks where t["parent"] as? String == u && (t["done"] as? Bool) != true {
                let id = t["uid"] as! String
                guard seen.insert(id).inserted, let p = paths[id] else { continue }
                out.append(p)
                queue.append(id)
            }
        }
        return out
    }
}
