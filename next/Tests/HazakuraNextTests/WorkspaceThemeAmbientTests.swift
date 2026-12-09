import Foundation
@testable import HazakuraNext
import Testing

struct WorkspaceThemeAmbientTests {
    @Test(arguments: [ThemeAmbientParticles.Mode.yakou, .shokou])
    func particleSeedsAreDeterministicBoundedAndNonSynchronous(mode: ThemeAmbientParticles.Mode) {
        let first = ThemeAmbientParticles.seeds(for: mode, count: 24)
        let second = ThemeAmbientParticles.seeds(for: mode, count: 24)
        #expect(first == second)
        #expect(first.count == 24)
        #expect(ThemeAmbientParticles.seeds(for: mode, count: 0).isEmpty)

        for seed in first {
            #expect((0.0...1.0).contains(seed.depth))
            #expect((0.0...1.0).contains(seed.baseX))
            #expect((0.0...1.0).contains(seed.phase))
            #expect(seed.period > 5.0 && seed.period < 60.0)
            #expect(seed.twinklePeriod > 1.0 && seed.twinklePeriod < 10.0)
            #expect(seed.radius > 0)
        }
        let distinctPeriods = Set(first.map { Int(($0.period * 1000).rounded()) })
        #expect(distinctPeriods.count == first.count)
    }

    @Test(arguments: [ThemeAmbientParticles.Mode.yakou, .shokou])
    func particleSamplesMoveSmoothlyOverTimeWithoutInvalidValues(mode: ThemeAmbientParticles.Mode) {
        let seeds = ThemeAmbientParticles.seeds(for: mode, count: 12)
        let size = CGSize(width: 1280, height: 820)
        for seed in seeds {
            let f0 = ThemeAmbientParticles.sample(seed, at: 0, in: size)
            let f1 = ThemeAmbientParticles.sample(seed, at: 3.5, in: size)
            #expect(f0.point.x.isFinite && f0.point.y.isFinite)
            #expect(f1.point.x.isFinite && f1.point.y.isFinite)
            #expect((0.0...1.0).contains(f0.alpha))
            #expect((0.0...1.0).contains(f1.alpha))
            #expect(f0.point != f1.point)
        }
        #expect(ThemeAmbientParticles.wind(at: 0) != ThemeAmbientParticles.wind(at: 10))
    }
}
