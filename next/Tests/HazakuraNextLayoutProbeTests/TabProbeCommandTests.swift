import Foundation
import Testing
@testable import HazakuraNextLayoutProbe

struct TabProbeCommandTests {
    @Test(arguments: TabProbeCommand.Profile.allCases, [1, 4, 8])
    func acceptsOnlyExplicitBoundedMeasurements(_ profile: TabProbeCommand.Profile, _ count: Int) {
        let request = TabProbeCommand.request(for: ["--measure-tabs", profile.rawValue, String(count)])
        #expect(request?.profile == profile)
        #expect(request?.tabCount == count)
    }

    @Test(arguments: [[], ["--measure"], ["--measure-tabs"], ["--measure-tabs", "128k-japanese"],
                      ["--measure-tabs", "128k-japanese", "0"], ["--measure-tabs", "128k-japanese", "9"],
                      ["--measure-tabs", "128k-japanese", "+1"], ["--measure-tabs", "128k-japanese", "1.0"],
                      ["--measure-tabs", "128k-japanese", "01"], ["--measure-tabs", "128k-japanese", "1", "extra"],
                      ["--measure-tabs", "/not/an/input", "1"], ["--measure-tabs", "2m-single-line", "8"]])
    func rejectsNonFixedInputs(_ arguments: [String]) {
        #expect(TabProbeCommand.request(for: arguments) == nil)
    }

    @Test(arguments: TabProbeCommand.Profile.allCases, TabProbeCommand.ResumeStrategy.allCases)
    func acceptsOnlyNamedResumeStrategies(_ profile: TabProbeCommand.Profile, _ strategy: TabProbeCommand.ResumeStrategy) {
        let request = TabProbeCommand.resumeRequest(for: ["--measure-tab-resume", profile.rawValue, strategy.rawValue])
        #expect(request?.profile == profile)
        #expect(request?.strategy == strategy)
    }

    @Test(arguments: [["--measure-tab-resume", "128k-japanese"],
                      ["--measure-tab-resume", "128k-japanese", "8"],
                      ["--measure-tab-resume", "/not/an/input", "deferred"],
                      ["--measure-tab-resume", "2m-japanese", "eager", "9"],
                      ["--measure-tabs", "2m-japanese", "eager"]])
    func rejectsInvalidResumeRequests(_ arguments: [String]) {
        #expect(TabProbeCommand.resumeRequest(for: arguments) == nil)
    }

    @Test(arguments: TabProbeCommand.Profile.allCases)
    func fixturesAreDeterministicUniqueAndAdmitted(_ profile: TabProbeCommand.Profile) throws {
        let first = profile.fixture(tabNumber: 1)
        #expect(first == profile.fixture(tabNumber: 1))
        var headers: Set<String> = []
        for number in 1...8 {
            let fixture = profile.fixture(tabNumber: number)
            #expect(fixture.name == "tab-\(number).txt")
            #expect(fixture.source.utf8.count == (profile == .smallJapanese ? 131_072 : 2_097_152))
            #expect(TabProbeCommand.isAdmitted(fixture.source))
            var lines = fixture.source.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
            let popped = lines.popLast()
            let finalLine = try #require(popped)
            #expect(finalLine.isEmpty == false)
            #expect(lines.count + 1 == fixture.lineCount)
            #expect(fixture.lineCount < 100_000)
            #expect(max(lines.map(\.count).max() ?? 0, finalLine.count) == fixture.longestLineUTF8Bytes)
            #expect(fixture.longestLineUTF8Bytes < 65_536)
            let firstLine = try #require(fixture.source.firstIndex(of: "\n"))
            let inserted = headers.insert(String(fixture.source[..<firstLine])).inserted
            #expect(inserted)
        }
    }

    @Test func reportIncludesSamplesMediansAndRetention() throws {
        let point = TabProbeCommand.MemoryPoint(physicalFootprintBytes: 500, residentBytes: 800)
        let report = TabProbeCommand.Report(profile: .limitJapanese, tabCount: 4,
            sourceUTF8BytesPerTab: 2_097_152, lineCountPerTab: 28_730, longestLineUTF8Bytes: 72,
            timings: .init(readDecode: .init([7, 1, 5, 3]), createInitialViewport: .init([6, 9, 3, 2]),
                           switchExisting: .init([3, 1, 2])),
            memory: .init(baseline: point, retained: point),
            retention: .init(snapshots: 4, mountedEditors: 4, inactiveEditors: 3, verifiedSwitches: 3))
        let line = try report.jsonLine()
        #expect(line.contains("\n") == false)
        let result = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(result["profile"] as? String == "2m-japanese")
        let timings = try #require(result["timings"] as? [String: [String: Any]])
        #expect(timings["readDecode"]?["samplesMilliseconds"] as? [Double] == [7, 1, 5, 3])
        #expect(timings["readDecode"]?["medianMilliseconds"] as? Double == 4)
        #expect(timings["switchExisting"]?["medianMilliseconds"] as? Double == 2)
        #expect(result["retention"] as? [String: Int] == ["snapshots": 4, "mountedEditors": 4,
                                                          "inactiveEditors": 3, "verifiedSwitches": 3])
        let memory = try #require(result["memory"] as? [String: Any])
        #expect(memory["retained"] as? [String: Int] == ["physicalFootprintBytes": 500, "residentBytes": 800])
    }

    @Test func noSwitchesReportsNullRatherThanZeroLatency() throws {
        let encoded = try JSONEncoder().encode(TabProbeCommand.Samples([]))
        let result = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(result["count"] as? Int == 0)
        #expect(result["samplesMilliseconds"] as? [Double] == [])
        #expect(result["medianMilliseconds"] is NSNull)
    }
}
