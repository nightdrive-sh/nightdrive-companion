import Foundation
import XCTest

@testable import HubSync

/// TaskMerge against the Hub's shared cases (its tests/cases/tasks_merge.json, Nightdrive #3401): Nightdrive's merge.py
/// runs the same file (plugins/tasks/lib/merge_cases_test.py), so the phone and the computers merge a task alike.
final class TasksMergeCasesTests: XCTestCase {
    override func setUp() {
        // The cases' times in a note are local: read in UTC, as the Python runner does
        ICS.zone = TimeZone(identifier: "UTC")!
    }

    override func tearDown() {
        ICS.zone = TimeZone.current
    }

    func testCases() throws {
        let doc = try JSONSerialization.jsonObject(with: TestHub.cases("tasks_merge.json")) as! [String: Any]
        let cases = doc["cases"] as! [[String: Any]]
        XCTAssertGreaterThan(cases.count, 10)
        for c in cases {
            let name = c["name"] as! String
            let base = (c["base"] as? String).map { Data($0.utf8) }
            let theirs = c["theirs"] as! String
            let result = TaskMerge.merge(base: base, mine: Data((c["mine"] as! String).utf8), theirs: Data(theirs.utf8),
                                         here: c["here"] as! String)
            for p in Self.problems(c["expect"], theirs: theirs, result) { XCTFail("\(name): \(p)") }
        }
    }

    static func problems(_ expect: Any?, theirs: String, _ result: TaskMerge.Merged?) -> [String] {
        guard let want = expect as? [String: Any] else {
            return result == nil ? [] : ["merged, but the case says it can't be"]
        }
        guard let result else { return ["couldn't merge"] }
        if want["theirs"] as? Bool == true {
            return result.text == theirs ? [] : ["not the Hub's file as it is"]
        }
        var out: [String] = []
        guard let task = VTodo(result.text) else { return ["the result isn't a task"] }
        for (name, value) in want["fields"] as? [String: Any] ?? [:] {
            let got = task.line(name) == nil ? nil : task.get(name)
            let w = value as? String
            if got != w { out.append("\(name): want \(w.debugDescription), got \(got.debugDescription)") }
        }
        let lost = (want["lost"] as? [[String: String]] ?? []).map { TaskMerge.Lost(field: $0["field"]!, value: $0["value"]!, from: $0["from"]!) }
        if lost != result.lost { out.append("lost: want \(lost), got \(result.lost)") }
        let lines = ICS.unfold(result.text)
        for l in want["contains"] as? [String] ?? [] where !lines.contains(l) { out.append("missing line \(l)") }
        for l in want["lacks"] as? [String] ?? [] where lines.contains(l) { out.append("unwanted line \(l)") }
        return out
    }
}
