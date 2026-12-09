import XCTest
@testable import HubSync

/// A task's note saved from an old copy (Nightdrive #4778): the cases are those of Tasks' note_edit_test.py, Merge
final class NoteMergeTests: XCTestCase {
    private func same(_ base: String, _ mine: String, _ theirs: String, _ want: String, clash: Bool = false,
                      line: UInt = #line) {
        let got = NoteMerge.merge(base: base, mine: mine, theirs: theirs)
        XCTAssertEqual(got.note, want, line: line)
        XCTAssertEqual(got.clash, clash, line: line)
    }

    func testCases() {
        same("a", "b", "a", "b")
        same("a", "a", "b", "b")
        same("a\r\nb", "a\nc", "a\r\nb\r\n", "a\nc")
        same("a\nb", "A\nb", "a\nb\n\nlog", "A\nb\n\nlog")
        same("a\nb", "a\nB", "a\nb\n\nlog", "a\nB\n\nlog")
        same("a", "a\nmine", "a\n\nlog", "a\nmine\n\nlog")
        same("", "mine", "log", "mine\nlog")
        same("a\n\nb", "a", "a\n\nb\n\nlog", "a\n\nlog")
        same("- [ ] a\nx\n- [ ] b", "- [ ] a\nx\n- [ ] bb", "- [x] a\nx\n- [ ] b", "- [x] a\nx\n- [ ] bb")
        same("x\na\ny", "x\nmine\ny", "x\ntheirs\ny", "x\nmine\ntheirs\ny", clash: true)
        same("x\na\ny", "x\ny", "x\ntheirs\ny", "x\ntheirs\ny", clash: true)
    }

    func testAnEditKeepsWhatCameMeanwhile() async throws {
        let folder = tempFolder("iPhone")
        try folder.put("home/displayname", "Home\n")
        try folder.put("home/a.ics", TasksSyncTests.vtodo(["SUMMARY:A", "DESCRIPTION:- [ ] one\\n- [ ] two\\n\\nlog"], uid: "a"))
        let copy = TasksCopy(root: folder.files("tasks"))
        _ = copy.read()
        let write: TasksCopy.Write = { path, data, _ in try HubFolder.write(folder.file("tasks", path), data) }
        let base = "- [ ] one\n- [ ] two"
        let got = try await copy.edit(["uid": "a", "note": "- [ ] one\n- [x] two", "note_base": base], write: write)["task"]
        XCTAssertEqual((got as? [String: Any])?["note"] as? String, "- [ ] one\n- [x] two\n\nlog")
        do {
            _ = try await copy.edit(["uid": "a", "title": "B", "note": "- [ ] one\n- [ ] three", "note_base": base], write: write)
            XCTFail("the same line changed on both sides")
        } catch let c as TasksCopy.Conflict {
            XCTAssertEqual(c.note, "- [ ] one\n- [x] two\n\nlog")
            XCTAssertEqual(c.merged, "- [ ] one\n- [ ] three\n- [x] two\n\nlog")
        }
        XCTAssertEqual(VTodo(folder.text("home/a.ics")!)?.get("SUMMARY"), "A")       // nothing of it was written
    }
}
