import Foundation
import Testing
@testable import HazakuraNextLayoutProbe

struct ReaderProbeCommandTests {
    private static let profiles: [String: Int] = [
        "128k-plain": 131_072, "128k-dense": 131_072,
        "256k-plain": 262_144, "256k-dense": 262_144,
    ]

    @Test func onlyFourProfilesAreAvailable() {
        #expect(Set(ReaderProbeCommand.Profile.allCases.map(\.rawValue)) == Set(Self.profiles.keys))
    }

    @Test(arguments: [[], ["--measure"], ["--measure-reader"], ["--measure-reader", "/not/an/input"],
                      ["--measure-reader", "128k-plain", "extra"], ["--measure-reader", "512k-plain"],
                      ["--measure-reader", "512k-dense"], ["--measure-editing", "128k-plain"]])
    func rejectsNonFixedInputs(_ arguments: [String]) {
        #expect(ReaderProbeCommand.profile(for: arguments) == nil)
    }

    @Test(arguments: ReaderProbeCommandTests.profiles.keys.sorted())
    func fixedFixturesAreDeterministicAndHaveDistinctShapes(_ name: String) throws {
        let profile = try #require(ReaderProbeCommand.profile(for: ["--measure-reader", name]))
        let source = profile.makeSource()
        let count = source.utf8.count
        let sameBytes = source.utf8.elementsEqual(profile.makeSource().utf8)
        #expect(count == Self.profiles[name])
        #expect(sameBytes)
        let lines = source.split(separator: "\n")
        #expect(lines.first == "# 川辺の朝")
        if name.hasSuffix("-dense") {
            #expect(lines.filter { $0 == "## 川辺の記録" }.count > 100)
            #expect(lines.contains("> **朝の風**を感じ、*水音*を聞く。"))
            #expect(lines.contains("- ~~前日の数~~ではなく**今日の数**"))
            #expect(lines.contains("| 朝 | *波紋* |"))
        } else {
            let onlyPlainParagraphs = lines.dropFirst().allSatisfy { $0.hasPrefix("朝の川辺") && $0.hasSuffix("。") }
            #expect(lines.count > 100)
            #expect(onlyPlainParagraphs)
        }
    }

    @Test(.serialized, arguments: ReaderProbeCommand.Profile.allCases)
    func reportsMeasuredDispositionWithoutRequiringRenderSuccess(_ profile: ReaderProbeCommand.Profile) async throws {
        let report = try await ReaderProbeCommand.measure(profile)
        let line = try report.jsonLine()
        #expect(line.contains("\n") == false)
        let json = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(json["profile"] as? String == profile.rawValue)
        #expect(json["sourceUTF8Bytes"] as? Int == Self.profiles[profile.rawValue])
        let elapsed = try #require(json["renderMilliseconds"] as? Double)
        let peak = try #require(json["peakResidentBytes"] as? Int)
        #expect(elapsed.isFinite && elapsed >= 0)
        #expect(peak > 0)
        let blocks = try #require(json["blockCount"] as? Int)
        let outcome = try #require(json["result"] as? String)
        if outcome == "rendered" {
            #expect(blocks > 0)
            #expect(json["limit"] == nil)
        } else {
            #expect(outcome == "unavailable")
            #expect(blocks == 0)
            let limit = try #require(json["limit"] as? String)
            #expect(["inputTooLarge", "tooManyBlocks", "tooComplex", "parseFailed"].contains(limit))
        }
    }
}
