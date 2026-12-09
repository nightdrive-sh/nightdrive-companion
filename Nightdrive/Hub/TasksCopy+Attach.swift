import Foundation

/// A picture attached to a task from the page's New task sheet (Nightdrive #4416, Companion's protocol.md › The Tasks
/// view, `POST /api/tasks/attach`): written into the task's attachments' folder in the copy, `<list>/<task>.files/`
/// beside its file, which TasksRule carries to the Hub like the task itself, and a computer's Tasks shows as one of
/// its attachments. The same checks and names as the computer's (config/companion/lib/taskview.py's picture(),
/// plugins/tasks/lib/attach.py's clean_name and free_name): a change to one is a change to both.
extension TasksCopy {
    static let pictureMax = 8 * 1024 * 1024
    static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp"]

    /// A file name the Hub takes and Tasks keeps (attach.clean_name): no control characters or slashes, no leading
    /// dot, at most 200 bytes of UTF-8, "file" for none
    static func cleanName(_ raw: String) -> String {
        var name = String(String.UnicodeScalarView(raw.unicodeScalars.filter { $0.value >= 0x20 && $0 != "/" && $0 != "\\" }))
            .trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "file" }
        while name.utf8.count > 200 {
            let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
            name = stem.isEmpty || ext.isEmpty ? String(name.dropLast()) : String(stem.dropLast()) + "." + ext
        }
        return name
    }

    /// name, or "name 2.png", "name 3.png" … when the folder has it: an attachment never replaces another
    static func freeName(_ dir: URL, _ name: String) -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.appendingPathComponent(name).path) else { return name }
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        var n = 2
        while fm.fileExists(atPath: dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)").path) {
            n += 1
        }
        return ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
    }

    /// The page's { name, data } (base64) as a name and its bytes: pictures only, at most pictureMax
    static func picture(_ body: [String: Any]) throws -> (String, Data) {
        let name = cleanName(body["name"] as? String ?? "")
        guard images.contains((name as NSString).pathExtension.lowercased()) else {
            throw Problem(message: "Only a picture can be attached here (.png, .jpg, …)")
        }
        guard let raw = body["data"] as? String, !raw.isEmpty else { throw Problem(message: "No picture") }
        let most = "The picture is over \(pictureMax / 1024 / 1024) MB"
        guard raw.utf8.count <= pictureMax * 4 / 3 + 4 else { throw Problem(message: most) }
        guard let data = Data(base64Encoded: raw) else { throw Problem(message: "The picture isn't base64") }
        guard !data.isEmpty, data.count <= pictureMax else { throw Problem(message: most) }
        return (name, data)
    }

    /// `POST /api/tasks/attach`: { uid, name, data } → { task, name }, the name it was given in the task's folder
    func attach(_ body: [String: Any], write: Write) async throws -> [String: Any] {
        guard let uid = try Self.uid(body) else { throw Problem(message: "No such task") }
        let (wanted, data) = try Self.picture(body)
        let file = try path(of: uid)
        let folder = String(file.dropLast(".ics".count)) + ".files"
        let name = Self.freeName(HubFolder.join(root, folder), wanted)
        try await write("\(folder)/\(name)", data, nil)
        guard let task = one(uid) else { throw Problem(message: "No such task") }
        return ["task": task, "name": name]
    }
}
