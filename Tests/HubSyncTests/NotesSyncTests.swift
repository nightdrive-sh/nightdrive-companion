import Foundation
import XCTest

@testable import HubSync

/// Notes in the app (Nightdrive #4074): Notes' text rules as the Python has them, the page's JSON from the copy
/// (NotesCopy), a save only over the text it began from, a new note named after its heading, refile; and through a
/// real Hub between two devices the scenarios of Nightdrive's config/hub/lib/notes_sync_test.py: what travels, a note
/// edited on both kept twice as "Title (iPhone)", a rename on one side and an edit on the other following the name.
final class NotesSyncTests: XCTestCase {
    static let plan = "# Plan\n\nBuy milk\n"

    // MARK: Notes' text

    func testTitlesNamesAndHeadings() {
        XCTAssertEqual(NotesText.title("\n## Trip ##\n\nBags", path: "x/Other.md"), "Trip")
        XCTAssertEqual(NotesText.title("No heading", path: "x/Other.md"), "Other")
        XCTAssertEqual(NotesText.fileName("  ../.bashrc / now "), "bashrc now")
        XCTAssertEqual(NotesText.fileName(""), "Note")
        XCTAssertTrue(NotesText.namedAfter("Work/Plan 2.md", "Plan"))
        XCTAssertFalse(NotesText.namedAfter("Work/My plan.md", "Plan"))
        XCTAssertEqual(NotesText.titled("# Plan\r\nBuy\r\n", "Plan (iPhone)"), "# Plan (iPhone)\r\nBuy\r\n")
        XCTAssertEqual(NotesText.titled("## Plan\n\nBuy\n", "Shop"), "## Shop\n\nBuy\n")
        XCTAssertEqual(NotesText.titled("Just text\n", "Shop"), "# Shop\n\nJust text\n")
        XCTAssertEqual(NotesText.splitHead("\n# Plan\nBuy").rest, "Buy")
        XCTAssertEqual(NotesText.excerpt("# Plan\n\n- [ ] **Buy** [milk](https://x)\n"), "Buy milk")
        XCTAssertEqual(NotesText.tags("#idea and #Work/plans/ `#code` [a](#anchor) #2016\n```\n#fenced\n```\n# Heading #idea"),
                       ["idea", "Work/plans"])
    }

    func testANewNamesCaseIsTaken() throws {
        let folder = tempFolder("iPhone")
        let root = folder.files("notes")
        try folder.put("Work/plan.md", "x", "notes")
        XCTAssertEqual(NotesText.newPath("Plan", folder: "Work", root: root), "Work/Plan 2.md")
        XCTAssertEqual(NotesText.newPath("Plan", folder: "Work", root: root, keep: "Work/plan.md"), "Work/Plan.md")
        XCTAssertEqual(NotesText.newPath("Trip", folder: "", root: root), "Trip.md")
    }

    // MARK: The page's JSON

    func testTheViewsJSON() throws {
        let folder = tempFolder("iPhone")
        try folder.put("Plan.md", Self.plan + "#idea\n", "notes")
        try folder.put("Work/Q3.md", "# Q3\r\n\r\nNumbers #Idea\r\n", "notes")
        try folder.put("Work/pic.png", "PNG", "notes")
        try folder.put(".hidden.md", "# Hidden", "notes")
        let copy = NotesCopy(root: folder.files("notes"))
        let got = copy.read()
        let notes = got["notes"] as! [[String: Any]]
        XCTAssertEqual(Set(notes.map { $0["id"] as! String }), ["Plan.md", "Work/Q3.md"])
        let q3 = try XCTUnwrap(notes.first { $0["id"] as? String == "Work/Q3.md" })
        XCTAssertEqual(q3["title"] as? String, "Q3")
        XCTAssertEqual(q3["folder"] as? String, "Work")
        XCTAssertEqual(q3["excerpt"] as? String, "Numbers #Idea")
        XCTAssertEqual(Set(q3.keys), ["id", "title", "folder", "modified", "excerpt", "tags"])
        let folders = got["folders"] as! [[String: Any]]
        XCTAssertEqual(folders.map { $0["path"] as! String }, ["Work"])
        XCTAssertEqual(folders.first?["count"] as? Int, 1)
        let tags = got["tags"] as! [[String: Any]]
        XCTAssertEqual(tags.count, 1)
        XCTAssertEqual(tags.first?["count"] as? Int, 2)
        XCTAssertEqual(copy.read(since: got["version"] as? String)["same"] as? Bool, true)
        let found = copy.search("numbers")["notes"] as! [[String: Any]]
        XCTAssertEqual(found.map { $0["id"] as! String }, ["Work/Q3.md"])
        XCTAssertEqual(found.first?["lines"] as? [String], ["Numbers #Idea"])
        let note = try copy.note("Work/Q3.md")
        XCTAssertEqual(note["text"] as? String, "# Q3\r\n\r\nNumbers #Idea\r\n")
        XCTAssertEqual(note["md5"] as? String, NotesCopy.md5("# Q3\r\n\r\nNumbers #Idea\r\n"))
        XCTAssertEqual(try copy.file("Work/pic.png").1, "image/png")
        for bad in ["../x.md", ".hidden.md", "Work/pic.png", "nope.md"] {
            XCTAssertThrowsError(try copy.note(bad), bad)
        }
    }

    func testSavesNewNotesAndRefile() async throws {
        let folder = tempFolder("iPhone")
        try folder.put("Plan.md", Self.plan, "notes")
        let copy = NotesCopy(root: folder.files("notes"))
        let root = folder.files("notes")
        let change = NotesCopy.Change(write: { p, d in try HubFolder.write(HubFolder.join(root, p), d) },
                                      remove: { p in HubFolder.remove(HubFolder.join(root, p)) })
        let md5 = try copy.note("Plan.md")["md5"] as! String
        _ = try await copy.save(["id": "Plan.md", "text": "# Shopping\n\nBuy milk\n", "expect": md5], change: change)
        do {
            _ = try await copy.save(["id": "Plan.md", "text": "lost", "expect": md5], change: change)
            XCTFail("a save over another's")
        } catch let c as NotesCopy.Conflict {
            XCTAssertEqual(c.note["text"] as? String, "# Shopping\n\nBuy milk\n")
        }
        do {
            _ = try await copy.save(["id": "Plan.md", "text": "blind"], change: change)
            XCTFail("a save that doesn't say what it began from")
        } catch is NotesCopy.Problem {}
        let moved = try await copy.refile(["id": "Plan.md", "was": "Plan"], change: change)
        XCTAssertEqual(moved["renamed"] as? Bool, true)
        XCTAssertEqual((moved["note"] as? [String: Any])?["id"] as? String, "Shopping.md")
        XCTAssertNil(folder.text("Plan.md", "notes"))
        let made = try await copy.save(["folder": "Work", "text": "# Trip\n\nBags\n"], change: change)
        XCTAssertEqual((made["note"] as? [String: Any])?["id"] as? String, "Work/Trip.md")
        do {
            _ = try await copy.save(["folder": "", "text": "#  \n"], change: change)
            XCTFail("an empty new note")
        } catch is NotesCopy.Problem {}
    }

    // MARK: Through the Hub

    func sync(_ folder: HubFolder, _ hub: TestHub) async throws -> HubReport {
        var client = hub.client
        let info = try await client.info()
        client.server = info.server
        let newest = try await client.collections()
        return try await HubSync(hub: client, rule: NotesRule(device: folder.device), folder: folder)
            .run(server: info.server!, newest: newest["notes"])
    }

    func files(_ folder: HubFolder) -> [String: String] {
        HubFolder.scan(folder.files("notes"), accept: { _ in true }).keys.reduce(into: [:]) { out, p in
            out[p] = folder.text(p, "notes")
        }
    }

    func rename(_ folder: HubFolder, _ old: String, _ new: String, _ text: String? = nil) throws {
        try folder.put(new, text ?? folder.text(old, "notes")!, "notes")
        HubFolder.remove(folder.file("notes", old))
        HubFolder.tidy(folder.files("notes"), old)
    }

    /// Two devices with the note synced: (a, b, hub)
    func twoWith(_ path: String, _ text: String) async throws -> (HubFolder, HubFolder, TestHub) {
        let hub = try TestHub()
        let a = tempFolder("laptop"), b = tempFolder("iPhone")
        try a.put(path, text, "notes")
        _ = try await sync(a, hub)
        _ = try await sync(b, hub)
        XCTAssertEqual(b.text(path, "notes"), text)
        return (a, b, hub)
    }

    func testWhatTravels() async throws {
        let hub = try TestHub()
        let a = tempFolder("laptop"), b = tempFolder("iPhone")
        try a.put("Plan.md", Self.plan, "notes")
        try a.put("Work/Deep/Report.md", "# Report\n", "notes")
        try a.put("Work/cat.png", "PNG", "notes")
        try a.put("Work/manual.pdf", "PDF", "notes")
        _ = try await sync(a, hub)
        _ = try await sync(b, hub)
        XCTAssertEqual(Set(files(b).keys), ["Plan.md", "Work/Deep/Report.md", "Work/cat.png"])
    }

    func testEditedOnBothKeepsBoth() async throws {
        let (a, b, hub) = try await twoWith("Plan.md", Self.plan)
        try a.put("Plan.md", Self.plan + "and bread\n", "notes")
        try b.put("Plan.md", Self.plan + "and eggs\n", "notes")
        _ = try await sync(a, hub)
        let rep = try await sync(b, hub)
        XCTAssertEqual(rep.keptBoth, ["Plan.md"])
        XCTAssertEqual(b.text("Plan.md", "notes"), Self.plan + "and bread\n")
        XCTAssertEqual(b.text("Plan (iPhone).md", "notes"), "# Plan (iPhone)\n\nBuy milk\nand eggs\n")
        _ = try await sync(a, hub)
        XCTAssertEqual(files(a), files(b))
    }

    func testRenamedElsewhereGoesWithoutAKeptCopy() async throws {
        let (a, b, hub) = try await twoWith("Plan.md", Self.plan)
        try rename(a, "Plan.md", "Shopping.md", "# Shopping\n\nBuy milk\n")
        _ = try await sync(a, hub)
        let rep = try await sync(b, hub)
        XCTAssertEqual(rep.renamed, [["Plan.md", "Shopping.md"]])
        XCTAssertEqual(Set(files(b).keys), ["Shopping.md"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.kept("trash", "notes").path))
    }

    func testRenamedThereEditedHereFollowsTheName() async throws {
        let (a, b, hub) = try await twoWith("Plan.md", Self.plan)
        try rename(a, "Plan.md", "Shopping.md", "# Shopping\n\nBuy milk\n")
        try b.put("Plan.md", Self.plan + "and bread\n", "notes")         // meanwhile, offline
        _ = try await sync(a, hub)
        let rep = try await sync(b, hub)
        XCTAssertEqual(rep.renamed, [["Plan.md", "Shopping.md"]])
        XCTAssertEqual(files(b), ["Shopping.md": "# Shopping\n\nBuy milk\nand bread\n"])
        _ = try await sync(a, hub)
        XCTAssertEqual(files(a), files(b))
    }

    func testRenamedHereEditedThereFollowsTheName() async throws {
        let (a, b, hub) = try await twoWith("Work/Plan.md", Self.plan)
        try a.put("Work/Plan.md", Self.plan + "and bread\n", "notes")
        _ = try await sync(a, hub)
        try rename(b, "Work/Plan.md", "Home/Plan.md")                  // moved before it heard of the edit
        let rep = try await sync(b, hub)
        XCTAssertEqual(rep.renamed, [["Work/Plan.md", "Home/Plan.md"]])
        XCTAssertEqual(files(b), ["Home/Plan.md": Self.plan + "and bread\n"])
        _ = try await sync(a, hub)
        XCTAssertEqual(files(a), files(b))
    }

    func testRenamedAndEditedThereEditedHereKeepsBoth() async throws {
        let (a, b, hub) = try await twoWith("Plan.md", Self.plan)
        try rename(a, "Plan.md", "Shopping.md", "# Shopping\n\nBuy oat milk\n")
        try b.put("Plan.md", Self.plan + "and bread\n", "notes")
        _ = try await sync(a, hub)
        let rep = try await sync(b, hub)
        XCTAssertEqual(rep.renamed, [])
        XCTAssertEqual(rep.revived, ["Plan.md"])
        XCTAssertEqual(Set(files(b).keys), ["Plan.md", "Shopping.md"])
        _ = try await sync(a, hub)
        XCTAssertEqual(files(a), files(b))
    }

    func testDeletedElsewhereIsKept() async throws {
        let (a, b, hub) = try await twoWith("Plan.md", Self.plan)
        HubFolder.remove(a.file("notes", "Plan.md"))
        _ = try await sync(a, hub)
        let rep = try await sync(b, hub)
        XCTAssertEqual(rep.deletedHere, 1)
        XCTAssertEqual(files(b), [:])
        XCTAssertNotNil(HubFolder.read(HubFolder.join(b.kept("trash", "notes"), "Plan.md")))
    }
}
