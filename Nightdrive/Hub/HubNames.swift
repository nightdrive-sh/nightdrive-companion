import Foundation

/// The names the Hub takes (its docs/protocol.md › Terms, cases in its tests/cases/names.json). The app checks a path
/// before it writes one into its copy, so a name the Hub would refuse never waits in the queue.
enum HubNames {
    static let maxSegment = 255     // bytes of UTF-8
    static let maxPath = 1024

    /// 1–32 of a-z, 0-9 and -, starting with a letter or digit
    static func isCollection(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard (1...32).contains(bytes.count) else { return false }
        func ok(_ b: UInt8) -> Bool { (0x61...0x7a).contains(b) || (0x30...0x39).contains(b) }
        return ok(bytes[0]) && bytes.dropFirst().allSatisfy { ok($0) || $0 == 0x2d }
    }

    static func isPath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= maxPath else { return false }
        // NFC, compared scalar by scalar: Swift's == on String treats the two forms as equal
        guard path.unicodeScalars.elementsEqual(path.precomposedStringWithCanonicalMapping.unicodeScalars) else {
            return false
        }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f || $0 == "\\" }) { return false }
        for segment in path.split(separator: "/", omittingEmptySubsequences: false) {
            if segment.isEmpty || segment.hasPrefix(".") || segment.utf8.count > maxSegment { return false }
        }
        return true
    }

    /// A name as it is on this device's disk, in the form the Hub takes: APFS keeps a name's form as it was written,
    /// and a name from elsewhere (a file's own) may be decomposed
    static func normalized(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
    }
}
