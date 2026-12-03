import Foundation

/// A message.json as Nightdrive's Inbox writes it (config/inbox/store.py): a JSON object whose top-level keys keep the
/// file's order, written back as Python's `json.dumps(indent=1, ensure_ascii=False)` does. So a mark made here changes
/// one line of the file the computer wrote, and the merged file reads as the computer's would (hub_merge.py keeps the
/// order for a readable diff). Objects inside (from, attachments, actions) are written with sorted keys: their order
/// means nothing to any reader.
struct InboxJSON {
    private(set) var keys: [String] = []
    private var values: [String: Any] = [:]

    init() {}

    /// nil when the data isn't a JSON object
    init?(_ data: Data) {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        values = dict
        keys = Self.topKeys(data).filter { dict[$0] != nil }
        for k in dict.keys.sorted() where !keys.contains(k) { keys.append(k) }    // a key the scan missed, never lost
    }

    func has(_ key: String) -> Bool { values[key] != nil }

    /// The value, nil for a missing key and for null alike (Python's dict.get)
    subscript(_ key: String) -> Any? {
        get { values[key].flatMap { $0 is NSNull ? nil : $0 } }
    }

    /// Sets it (nil writes null), a new key at the end
    mutating func set(_ key: String, _ value: Any?) {
        if values[key] == nil { keys.append(key) }
        values[key] = value ?? NSNull()
    }

    func string(_ key: String) -> String? { self[key] as? String }

    /// Python's truthiness, for read and archived_at: a time is set when it is a non-empty string (or any other value)
    func isSet(_ key: String) -> Bool {
        guard let v = self[key] else { return false }
        if let s = v as? String { return !s.isEmpty }
        if let n = v as? NSNumber { return n.boolValue }
        return true
    }

    /// Every field as a plain dictionary (null kept as NSNull), for JSONSerialization
    var dictionary: [String: Any] { values }

    // MARK: Writing

    var data: Data {
        var out = "{"
        for (i, k) in keys.enumerated() {
            out += (i == 0 ? "\n" : ",\n") + " " + Self.literal(k) + ": " + Self.write(values[k] ?? NSNull(), depth: 1)
        }
        out += keys.isEmpty ? "}\n" : "\n}\n"
        return Data(out.utf8)
    }

    private static func write(_ value: Any, depth: Int) -> String {
        let pad = String(repeating: " ", count: depth + 1), end = String(repeating: " ", count: depth)
        if let dict = value as? [String: Any] {
            guard !dict.isEmpty else { return "{}" }
            let items = dict.keys.sorted().map { pad + literal($0) + ": " + write(dict[$0]!, depth: depth + 1) }
            return "{\n" + items.joined(separator: ",\n") + "\n" + end + "}"
        }
        if let list = value as? [Any] {
            guard !list.isEmpty else { return "[]" }
            return "[\n" + list.map { pad + write($0, depth: depth + 1) }.joined(separator: ",\n") + "\n" + end + "]"
        }
        return literal(value)
    }

    /// A string, number, bool or null as JSON (non-ASCII as it is, as ensure_ascii=False writes it)
    private static func literal(_ value: Any) -> String {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// Whether two values are the same JSON (Python's ==), nil and null alike
    static func same(_ a: Any?, _ b: Any?) -> Bool {
        canonical(a) == canonical(b)
    }

    private static func canonical(_ v: Any?) -> Data? {
        try? JSONSerialization.data(withJSONObject: [v ?? NSNull()], options: [.sortedKeys])
    }

    // MARK: The file's order

    /// The top-level object's keys in the order the text has them: a scan of its strings at depth 1 that come after
    /// `{` or `,` (a key, not a value)
    static func topKeys(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        var keys: [String] = [], depth = 0, i = 0, expectKey = false
        while i < bytes.count {
            let c = bytes[i]
            switch c {
            case UInt8(ascii: "\""):
                var j = i + 1
                while j < bytes.count, bytes[j] != UInt8(ascii: "\"") { j += bytes[j] == UInt8(ascii: "\\") ? 2 : 1 }
                if depth == 1, expectKey, j < bytes.count,
                   let key = try? JSONSerialization.jsonObject(with: Data(bytes[i...j]), options: .fragmentsAllowed) as? String {
                    keys.append(key)
                }
                expectKey = false
                i = j
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                expectKey = depth == 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
            case UInt8(ascii: ","):
                expectKey = depth == 1
            default:
                break
            }
            i += 1
        }
        return keys
    }
}
