import Foundation
import XCTest
@testable import HubSync

/// A scan's memory (#6043): the copy on a phone is gigabytes of pictures, and iOS ends an app past its limit. Each file's
/// content must be let go before the next is read, though the scan is one run with no pause between them.
final class ScanMemoryTests: XCTestCase {
    static let files = 256, size = 1 << 20

    /// The process's memory as iOS counts it against the app's limit, in bytes
    static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let got = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return got == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    func pictures() throws -> HubFolder {
        let folder = tempFolder("iPhone")
        var data = Data(count: Self.size)
        for i in 0..<Self.files {
            withUnsafeBytes(of: i) { data.replaceSubrange(0..<8, with: $0) }
            try HubFolder.write(folder.file("inbox", "m\(i)/a.png"), data)
        }
        return folder
    }

    func testAScanOfManyPicturesHoldsNoneOfThem() throws {
        let folder = try autoreleasepool { try pictures() }
        let before = Self.footprint()
        let found = HubFolder.scan(folder.files("inbox"), accept: { _ in true }, hashes: HubHashes(folder, "inbox"))
        let grown = (Self.footprint() - before) >> 20
        XCTAssertEqual(found.count, Self.files)
        XCTAssertEqual(Set(found.values).count, Self.files)
        XCTAssertLessThan(grown, 64, "a scan of \(Self.files) MB left \(grown) MB in memory")
    }

    /// Files read whole one after another (the bases' filling, the Tasks view's first read) are let go too
    func testFilesReadInARowAreLetGo() throws {
        let folder = try autoreleasepool { try pictures() }
        let before = Self.footprint()
        var bytes = 0
        for i in 0..<Self.files { bytes += HubFolder.read(folder.file("inbox", "m\(i)/a.png"))?.count ?? 0 }
        let grown = (Self.footprint() - before) >> 20
        XCTAssertEqual(bytes, Self.files * Self.size)
        XCTAssertLessThan(grown, 64, "reading \(Self.files) MB left \(grown) MB in memory")
    }
}
