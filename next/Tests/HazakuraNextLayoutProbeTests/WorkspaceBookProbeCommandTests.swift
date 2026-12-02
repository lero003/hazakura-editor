import Foundation
import Testing
@testable import HazakuraNextLayoutProbe

struct WorkspaceBookProbeCommandTests {
    @Test(arguments: [[], ["--measure-workspace-book"], ["--measure-workspace-book", "8"],
                      ["--measure-workspace-book", "09"], ["--measure-workspace-book", "101"],
                      ["--measure-workspace-book", "/not/an/input"], ["--measure-workspace-book", "9", "extra"],
                      ["--measure-reader", "100"]])
    func rejectsNonFixedInputs(_ arguments: [String]) {
        #expect(WorkspaceBookProbeCommand.profile(for: arguments) == nil)
    }

    @Test(arguments: ["9", "100"])
    func projectsTheFirstAndLastOfTheFixedSelection(_ requestedCount: String) async throws {
        let profile = try #require(WorkspaceBookProbeCommand.profile(for: ["--measure-workspace-book", requestedCount]))
        let report = try await WorkspaceBookProbeCommand.measure(profile)
        let line = try report.jsonLine()
        #expect(line.contains("\n") == false)
        let json = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(Set(json.keys) == ["chapterCount", "chapterSourceUTF8Bytes", "catalogAndSelectionMilliseconds",
                                   "firstChapter", "lastChapter", "peakResidentBytes"])
        #expect(json["chapterCount"] as? Int == Int(requestedCount))
        #expect(json["chapterSourceUTF8Bytes"] as? Int == 16_374)
        let selectionTime = try #require(json["catalogAndSelectionMilliseconds"] as? Double)
        #expect(selectionTime.isFinite && selectionTime >= 0)
        let peak = try #require(json["peakResidentBytes"] as? Int)
        #expect(peak > 0)
        let lastID = requestedCount == "9" ? "chapter-009.md" : "chapter-100.md"
        for (sampleKey, entryID) in [("firstChapter", "chapter-001.md"), ("lastChapter", lastID)] {
            let sample = try #require(json[sampleKey] as? [String: Any])
            #expect(Set(sample.keys) == ["entryID", "blockCount", "renderMilliseconds"])
            #expect(sample["entryID"] as? String == entryID)
            #expect(sample["blockCount"] as? Int == 73)
            let renderTime = try #require(sample["renderMilliseconds"] as? Double)
            #expect(renderTime.isFinite && renderTime >= 0)
        }
    }
}
