import Foundation
import Testing
@testable import HazakuraNextLayoutProbe

struct EditingProbeCommandTests {
    @Test(arguments: EditingProbeCommand.Profile.allCases)
    func fixedFixturesHaveEqualByteCountsPerSizeAndDifferentLineShapes(_ profile: EditingProbeCommand.Profile) {
        let source = profile.makeSource()
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(source.utf8.count == (profile.rawValue.hasPrefix("256k-") ? 262_144 : 2_097_152))
        #expect(lines.last?.isEmpty == false)
        switch profile {
        case .smallShort, .limitShort:
            #expect(lines.count > 1_000)
            #expect(lines.first?.utf8.count == 63)
            #expect(lines.map { $0.utf8.count }.max() == 64)
        case .smallJapanese, .limitJapanese:
            #expect(lines.count > 1_000)
            #expect(lines.first?.hasPrefix("春の川辺") == true)
            #expect(lines.map { $0.utf8.count }.max() == 72)
        case .smallSingleLine, .limitSingleLine:
            #expect(lines.count == 1)
            #expect(source.utf16.count == source.utf8.count)
        }
    }

    @Test(arguments: [[], ["--measure"], ["--measure-editing"], ["--measure-editing", "/not/an/input"],
                      ["--measure-editing", "2m-short", "extra"], ["--measure-editing", "8m-single-line"]])
    func rejectsNonFixedInputs(_ arguments: [String]) {
        #expect(EditingProbeCommand.profile(for: arguments) == nil)
    }

    @Test(arguments: EditingProbeCommand.Profile.allCases)
    func acceptsOnlyTheExplicitProfile(_ profile: EditingProbeCommand.Profile) {
        #expect(EditingProbeCommand.profile(for: ["--measure-editing", profile.rawValue]) == profile)
    }
}
