import SwiftUI

/// Deterministic ambient particle field shared by the Yakou (nightlight) and Shokou (dawn) themes.
struct ThemeAmbientParticles: Sendable {
    enum Mode: Sendable {
        case yakou
        case shokou
    }

    struct Seed: Equatable, Sendable {
        let index: Int
        let depth: Double
        let baseX: Double
        let phase: Double
        let period: Double
        let swayAmp: Double
        let swayCycles: Double
        let twinklePeriod: Double
        let twinklePhase: Double
        let radius: CGFloat
        let colorIndex: Int
        let hasHalo: Bool
    }

    struct Frame: Equatable, Sendable {
        let point: CGPoint
        let radius: CGFloat
        let alpha: Double
    }

    static func wind(at t: TimeInterval) -> Double {
        0.65 * sin(t * 0.13) + 0.35 * sin(t * 0.047 + 1.7)
    }

    static func seeds(for mode: Mode, count: Int) -> [Seed] {
        guard count > 0 else { return [] }
        return (0..<count).map { index in
            var rng = SplitMix64(seed: 0x85EBCA6B ^ UInt64(index + 1) &* 0x9E3779B97F4A7C15)
            let depth = fract(Double(index) * 0.6180339887 + rng.nextUnit() * 0.08)
            let basePeriod = mode == .yakou ? 17.5 : 15.0
            let jitter = mode == .yakou ? 8.5 : 7.0
            let period = (basePeriod + rng.nextUnit() * jitter) * (1.42 - 0.55 * depth)
            let radiusBase: Double = mode == .yakou ? 1.15 : 1.05
            let radiusDepth: Double = mode == .yakou ? 2.15 : 1.75
            let colorIndex = index % 5
            let hasHalo = mode == .yakou ? (depth > 0.32) : (colorIndex == 0 || colorIndex == 1 || depth > 0.55)
            return Seed(
                index: index,
                depth: depth,
                baseX: fract(Double(index) * 0.6180339887 + rng.nextUnit() * 0.06),
                phase: rng.nextUnit(),
                period: period,
                swayAmp: 0.005 + 0.014 * depth,
                swayCycles: 0.6 + rng.nextUnit() * 1.4,
                twinklePeriod: 2.4 + rng.nextUnit() * 3.6,
                twinklePhase: rng.nextUnit(),
                radius: CGFloat(radiusBase + radiusDepth * depth),
                colorIndex: colorIndex,
                hasHalo: hasHalo
            )
        }
    }

    static func sample(_ seed: Seed, at t: TimeInterval, in size: CGSize) -> Frame {
        let u = fract(seed.phase + t / seed.period)
        let travelHeight = max(1, size.height) + 40
        let y = (1 - u) * travelHeight - 20
        let sway = sin((u * seed.swayCycles + seed.phase) * .pi * 2) * seed.swayAmp
        let windTerm = wind(at: t + seed.phase * 7.0) * 0.011 * (0.35 + seed.depth)
        let x = (seed.baseX + sway + windTerm) * max(1, size.width)
        let fadeIn = smoothstep(0, 0.12, u)
        let fadeOut = 1 - smoothstep(0.84, 1, u)
        let twinkleWave = 0.5 + 0.5 * sin((t / seed.twinklePeriod + seed.twinklePhase) * .pi * 2)
        let twinkle = 1 - 0.42 * (1 - twinkleWave)
        let depthAlpha = 0.24 + 0.66 * seed.depth
        return Frame(
            point: CGPoint(x: x, y: y),
            radius: seed.radius,
            alpha: min(1, max(0, depthAlpha * fadeIn * fadeOut * twinkle))
        )
    }

    private static func fract(_ value: Double) -> Double {
        let f = value - floor(value)
        return f >= 1 ? 0 : f
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value - edge0) / max(0.0001, edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    private struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt64) { self.state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        mutating func nextUnit() -> Double {
            Double(next() >> 11) / Double(1 << 53)
        }
    }
}

/// Calm, window-wide ambient backdrop for named themes. Writing paper cards sit opaque above it.
/// Ambient animation runs at 20 fps only while the window is active and accessibility motion permits.
struct WorkspaceThemeWash: View {
    let choice: WorkspaceSession.Appearance
    var animate: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var activeState

    private static let yakouParticles = ThemeAmbientParticles.seeds(for: .yakou, count: 28)
    private static let shokouParticles = ThemeAmbientParticles.seeds(for: .shokou, count: 26)

    private var shouldAnimate: Bool {
        animate && !reduceMotion && !reduceTransparency && contrast == .standard && activeState != .inactive
    }

    var body: some View {
        if !reduceTransparency, contrast == .standard, let baseColors {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !shouldAnimate)) { timeline in
                let time = shouldAnimate ? timeline.date.timeIntervalSinceReferenceDate : 0
                Canvas { context, size in
                    guard size.width > 0, size.height > 0 else { return }
                    let rect = CGRect(origin: .zero, size: size)
                    context.fill(
                        Path(rect),
                        with: .linearGradient(
                            Gradient(colors: baseColors),
                            startPoint: .zero,
                            endPoint: CGPoint(x: size.width, y: size.height)
                        )
                    )
                    if let glow = ambientGlow(in: size, at: time) {
                        context.fill(
                            Path(rect),
                            with: .radialGradient(
                                Gradient(colors: glow.colors),
                                center: glow.center,
                                startRadius: 14,
                                endRadius: max(size.width, size.height) * 0.62
                            )
                        )
                    }
                    drawMarginAccent(in: context, size: size, at: time)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var baseColors: [Color]? {
        let stops: [UInt32]
        switch choice {
        case .yakou: stops = [0x1F2138, 0x192334, 0x151722]
        case .shokou: stops = [0xDFECFA, 0xF8F3E8, 0xF5D9CA]
        case .edohigan: stops = [0xF5E3E6, 0xF9F2EC, 0xEFE8DA]
        case .shinkai: stops = [0x184150, 0x102D3B, 0x0A1D28]
        case .crt: stops = [0x132417, 0x0E1B12, 0x112115]
        default: return nil
        }
        return stops.map { Color(hex: $0, opacity: 0.72) }
    }

    private func ambientGlow(in size: CGSize, at t: TimeInterval) -> (colors: [Color], center: CGPoint)? {
        let breath = (sin(t * (.pi * 2 / 16.0)) + 1) * 0.5
        let driftX = CGFloat(sin(t * (.pi * 2 / 22.0)) * 0.06)
        let driftY = CGFloat(cos(t * (.pi * 2 / 18.0)) * 0.04)

        switch choice {
        case .yakou:
            let alpha = 0.12 + breath * 0.08
            return (
                [Color(hex: 0x7A6BFF, opacity: alpha), Color(hex: 0x4EC4BE, opacity: alpha * 0.45), .clear],
                CGPoint(x: size.width * (0.78 + driftX), y: size.height * (0.14 + driftY))
            )
        case .shokou:
            let alpha = 0.16 + breath * 0.07
            return (
                [Color(hex: 0xF5B586, opacity: alpha), Color(hex: 0xFCE8C4, opacity: alpha * 0.45), .clear],
                CGPoint(x: size.width * (0.82 + driftX), y: size.height * (0.12 + driftY))
            )
        case .edohigan:
            let alpha = 0.14 + breath * 0.07
            return (
                [Color(hex: 0xDE9FB0, opacity: alpha), Color(hex: 0xFBE9DF, opacity: alpha * 0.45), .clear],
                CGPoint(x: size.width * (0.22 + driftX), y: size.height * (0.78 + driftY))
            )
        case .shinkai:
            let alpha = 0.12 + breath * 0.06
            return (
                [Color(hex: 0x62CCD8, opacity: alpha), Color(hex: 0x205A6E, opacity: alpha * 0.45), .clear],
                CGPoint(x: size.width * (0.50 + driftX), y: size.height * (0.04 + abs(driftY)))
            )
        case .crt:
            let alpha = 0.08 + breath * 0.06
            return (
                [Color(hex: 0x3ECF64, opacity: alpha), .clear],
                CGPoint(x: size.width * 0.50, y: size.height * (0.45 + driftY))
            )
        default:
            return nil
        }
    }

    private func drawMarginAccent(in context: GraphicsContext, size: CGSize, at t: TimeInterval) {
        switch choice {
        case .yakou:
            drawYakouWashAccent(in: context, size: size, at: t)
        case .shokou:
            drawShokouWashAccent(in: context, size: size, at: t)
        case .edohigan:
            // Translucent petals drifting across header and sidebar edges.
            let specs: [(rx: CGFloat, period: Double, phase: Double)] = [
                (0.14, 16.0, 0.05), (0.34, 19.0, 0.42), (0.68, 17.5, 0.71), (0.88, 15.0, 0.24),
            ]
            for spec in specs {
                let raw = ((t / spec.period) + spec.phase).truncatingRemainder(dividingBy: 1.0)
                let p = raw < 0 ? raw + 1.0 : raw
                let x = size.width * spec.rx + CGFloat(sin(p * .pi * 3) * 24)
                let y = CGFloat(p) * size.height
                let fade = sin(p * .pi)
                var pc = context
                pc.translateBy(x: x, y: y)
                pc.rotate(by: .radians(sin(p * .pi * 4) * 0.8))
                pc.fill(
                    Path(ellipseIn: CGRect(x: -3, y: -1.4, width: 6, height: 2.8)),
                    with: .color(Color(hex: 0xCE7E96, opacity: 0.42 * fade))
                )
            }
        case .shinkai:
            let shift = CGFloat(sin(t * (.pi * 2 / 14.0)) * 24)
            var ray = Path()
            ray.move(to: CGPoint(x: size.width * 0.28 + shift, y: 0))
            ray.addLine(to: CGPoint(x: size.width * 0.44 + shift, y: 0))
            ray.addLine(to: CGPoint(x: size.width * 0.56 + shift, y: 120))
            ray.addLine(to: CGPoint(x: size.width * 0.18 + shift, y: 120))
            ray.closeSubpath()
            context.fill(ray, with: .linearGradient(
                Gradient(colors: [.cyan.opacity(0.10), .clear]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: 120)
            ))
        case .crt:
            let phase = (t / 11.0).truncatingRemainder(dividingBy: 1.0)
            let y = CGFloat(phase < 0 ? phase + 1.0 : phase) * size.height
            context.fill(
                Path(CGRect(x: 0, y: y - 16, width: size.width, height: 32)),
                with: .linearGradient(
                    Gradient(colors: [.clear, .green.opacity(0.06), .clear]),
                    startPoint: CGPoint(x: 0, y: y - 16),
                    endPoint: CGPoint(x: 0, y: y + 16)
                )
            )
        default:
            break
        }
    }

    private func drawYakouWashAccent(in context: GraphicsContext, size: CGSize, at t: TimeInterval) {
        // Two parallax aurora curtains drifting gently on non-integer periods (22s and 37s).
        let sway1 = CGFloat(sin(t * (.pi * 2 / 22.0)) * size.height * 0.055)
        let sway2 = CGFloat(cos(t * (.pi * 2 / 37.0) + 1.2) * size.height * 0.045)

        var aurora1 = Path()
        aurora1.move(to: CGPoint(x: -40, y: size.height * 0.16 + sway1))
        aurora1.addCurve(
            to: CGPoint(x: size.width + 40, y: size.height * 0.07 - sway1 * 0.6),
            control1: CGPoint(x: size.width * 0.32, y: size.height * 0.02 - sway1),
            control2: CGPoint(x: size.width * 0.66, y: size.height * 0.28 + sway1)
        )
        aurora1.addLine(to: CGPoint(x: size.width + 40, y: 0))
        aurora1.addLine(to: CGPoint(x: -40, y: 0))
        aurora1.closeSubpath()
        context.fill(
            aurora1,
            with: .linearGradient(
                Gradient(colors: [
                    Color(hex: 0x8575FF, opacity: 0.14),
                    Color(hex: 0x5548C8, opacity: 0.08),
                    .clear,
                ]),
                startPoint: CGPoint(x: size.width * 0.15, y: 0),
                endPoint: CGPoint(x: size.width * 0.72, y: size.height * 0.26)
            )
        )

        var aurora2 = Path()
        aurora2.move(to: CGPoint(x: -40, y: size.height * 0.25 - sway2))
        aurora2.addCurve(
            to: CGPoint(x: size.width + 40, y: size.height * 0.19 + sway2 * 0.8),
            control1: CGPoint(x: size.width * 0.36, y: size.height * 0.34 + sway2),
            control2: CGPoint(x: size.width * 0.70, y: size.height * 0.08 - sway2)
        )
        aurora2.addLine(to: CGPoint(x: size.width + 40, y: 0))
        aurora2.addLine(to: CGPoint(x: -40, y: 0))
        aurora2.closeSubpath()
        context.fill(
            aurora2,
            with: .linearGradient(
                Gradient(colors: [
                    Color(hex: 0x4FD6C8, opacity: 0.11),
                    Color(hex: 0x2E8F98, opacity: 0.05),
                    .clear,
                ]),
                startPoint: CGPoint(x: size.width * 0.85, y: 0),
                endPoint: CGPoint(x: size.width * 0.25, y: size.height * 0.32)
            )
        )

        // Rising starlight motes on the shared night wind.
        let palette: [UInt32] = [0xA89EFF, 0x7986FF, 0x66DFD4, 0xC8C2FF, 0xF2F4FF]
        for seed in Self.yakouParticles {
            let frame = ThemeAmbientParticles.sample(seed, at: t, in: size)
            guard frame.alpha > 0.01 else { continue }
            let color = Color(hex: palette[seed.colorIndex % palette.count])
            if seed.hasHalo {
                let hr = frame.radius * 3.0
                context.fill(
                    Path(ellipseIn: CGRect(x: frame.point.x - hr, y: frame.point.y - hr, width: hr * 2, height: hr * 2)),
                    with: .radialGradient(
                        Gradient(colors: [color.opacity(frame.alpha * 0.36), .clear]),
                        center: frame.point,
                        startRadius: 0.5,
                        endRadius: hr
                    )
                )
            }
            let r = frame.radius
            context.fill(
                Path(ellipseIn: CGRect(x: frame.point.x - r, y: frame.point.y - r, width: r * 2, height: r * 2)),
                with: .color(color.opacity(frame.alpha * 0.72))
            )
        }

        // Occasional quiet shooting star in the upper margin (visible for 1.3s every 19s).
        let cycle = t.truncatingRemainder(dividingBy: 19.0)
        let normalizedCycle = cycle < 0 ? cycle + 19.0 : cycle
        if normalizedCycle < 1.3 {
            let p = normalizedCycle / 1.3
            let fade = sin(p * .pi)
            let head = CGPoint(x: size.width * (0.28 + 0.18 * p), y: size.height * (0.04 + 0.09 * p))
            let tail = CGPoint(x: head.x - 42, y: head.y - 21)
            var trail = Path()
            trail.move(to: tail)
            trail.addLine(to: head)
            context.stroke(
                trail,
                with: .linearGradient(
                    Gradient(colors: [.clear, Color(hex: 0xD8D4FF, opacity: 0.58 * fade)]),
                    startPoint: tail,
                    endPoint: head
                ),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
            )
            context.fill(
                Path(ellipseIn: CGRect(x: head.x - 1.5, y: head.y - 1.5, width: 3, height: 3)),
                with: .color(Color.white.opacity(0.8 * fade))
            )
        }
    }

    private func drawShokouWashAccent(in context: GraphicsContext, size: CGSize, at t: TimeInterval) {
        // Warm upper horizon glow visible across the toolbar and side margins.
        let shift = CGFloat(sin(t * (.pi * 2 / 18.0)) * 38)
        context.fill(
            Path(CGRect(x: 0, y: 0, width: size.width, height: 120)),
            with: .linearGradient(
                Gradient(colors: [
                    Color(hex: 0xF5B582, opacity: 0.34),
                    Color(hex: 0xF9D5B4, opacity: 0.16),
                    .clear,
                ]),
                startPoint: CGPoint(x: size.width * 0.72 + shift, y: 0),
                endPoint: CGPoint(x: size.width * 0.48 + shift * 0.5, y: 120)
            )
        )

        // Four crisp, narrower crepuscular dawn sunbeams fanning from upper-right across chrome & margins.
        let beams: [(originX: CGFloat, spreadTop: CGFloat, spreadBottom: CGFloat, period: Double, phase: Double, color: UInt32)] = [
            (0.92, 0.036, 0.14, 13.0, 0.2, 0xE67E44),
            (0.84, 0.042, 0.16, 18.5, 1.4, 0xD96550),
            (0.76, 0.034, 0.13, 23.0, 2.5, 0xE89B44),
            (0.68, 0.040, 0.15, 29.0, 3.6, 0xDF7A66),
        ]
        for beam in beams {
            let sway = CGFloat(sin(t * (.pi * 2 / beam.period) + beam.phase) * 0.042)
            let breath = 0.15 + ((sin(t * (.pi * 2 / (beam.period * 0.65)) + beam.phase) + 1) * 0.5) * 0.13
            var ray = Path()
            let ox = size.width * (beam.originX + sway)
            let targetX = ox - size.width * 0.26
            let targetY = size.height * 0.56
            ray.move(to: CGPoint(x: ox - size.width * beam.spreadTop, y: 0))
            ray.addLine(to: CGPoint(x: ox + size.width * beam.spreadTop, y: 0))
            ray.addLine(to: CGPoint(x: targetX + size.width * beam.spreadBottom, y: targetY))
            ray.addLine(to: CGPoint(x: targetX - size.width * beam.spreadBottom, y: targetY))
            ray.closeSubpath()
            context.fill(
                ray,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(hex: beam.color, opacity: breath),
                        Color(hex: beam.color, opacity: breath * 0.32),
                        .clear,
                    ]),
                    startPoint: CGPoint(x: ox, y: 0),
                    endPoint: CGPoint(x: targetX, y: targetY)
                )
            )
        }

        // Four drifting morning cloud ribbons gliding smoothly left-to-right across the upper sky margin.
        let clouds: [(y: CGFloat, w: CGFloat, h: CGFloat, period: Double, phase: Double, color: UInt32, alpha: Double)] = [
            (18, 220, 22, 22.0, 0.08, 0xE08B73, 0.34),
            (38, 280, 28, 29.0, 0.41, 0xE8A78B, 0.38),
            (60, 195, 19, 25.0, 0.72, 0x7CA3C9, 0.26),
            (80, 250, 24, 38.0, 0.24, 0xE08B73, 0.28),
        ]
        for cloud in clouds {
            let raw = ((t / cloud.period) + cloud.phase).truncatingRemainder(dividingBy: 1.0)
            let u = raw < 0 ? raw + 1.0 : raw
            let cx = -cloud.w * 0.6 + CGFloat(u) * (size.width + cloud.w * 1.2)
            let edgeFade = sin(u * .pi)
            let verticalBob = CGFloat(sin(u * .pi * 3 + cloud.phase * 6) * 4)
            let rect = CGRect(x: cx - cloud.w * 0.5, y: cloud.y + verticalBob, width: cloud.w, height: cloud.h)
            context.fill(
                Path(ellipseIn: rect),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(hex: cloud.color, opacity: cloud.alpha * edgeFade),
                        Color(hex: cloud.color, opacity: cloud.alpha * 0.45 * edgeFade),
                        .clear,
                    ]),
                    center: CGPoint(x: rect.midX, y: rect.midY),
                    startRadius: 2,
                    endRadius: cloud.w * 0.55
                )
            )
        }

        // Occasional gliding distant dawn birds in a quiet V-formation (7.5s visible every 15s).
        let birdCycle = t.truncatingRemainder(dividingBy: 15.0)
        let normalizedBird = birdCycle < 0 ? birdCycle + 15.0 : birdCycle
        if normalizedBird < 7.5 {
            let p = normalizedBird / 7.5
            let fade = sin(p * .pi)
            let leadX = size.width * (0.12 + 0.46 * p)
            let leadY = size.height * (0.075 - 0.042 * p)
            let offsets: [(dx: CGFloat, dy: CGFloat, scale: CGFloat)] = [
                (0, 0, 1.0),
                (-16, 7, 0.85),
                (-22, -6, 0.8),
            ]
            for (index, bird) in offsets.enumerated() {
                let flap = CGFloat(sin(t * 5.2 + Double(index) * 0.85) * 2.3) * bird.scale
                let bx = leadX + bird.dx
                let by = leadY + bird.dy
                let span = 5.5 * bird.scale
                var wings = Path()
                wings.move(to: CGPoint(x: bx - span, y: by - 1.5 + flap))
                wings.addQuadCurve(
                    to: CGPoint(x: bx, y: by + 0.8),
                    control: CGPoint(x: bx - span * 0.48, y: by - 3.6 + flap * 0.6)
                )
                wings.addQuadCurve(
                    to: CGPoint(x: bx + span, y: by - 1.5 + flap),
                    control: CGPoint(x: bx + span * 0.48, y: by - 3.6 + flap * 0.6)
                )
                context.stroke(
                    wings,
                    with: .color(Color(hex: 0x3D5A78, opacity: 0.54 * fade)),
                    style: StrokeStyle(lineWidth: 1.35 * bird.scale, lineCap: .round, lineJoin: .round)
                )
            }
        }

        // Drifting morning dust motes catching early sunbeams on high-contrast dawn colors.
        let palette: [UInt32] = [0xD87630, 0xC85E52, 0x467AA8, 0xE5963E, 0x5E8EB8]
        for seed in Self.shokouParticles {
            let frame = ThemeAmbientParticles.sample(seed, at: t, in: size)
            guard frame.alpha > 0.01 else { continue }
            let color = Color(hex: palette[seed.colorIndex % palette.count])
            let alphaScale = (seed.colorIndex == 0 || seed.colorIndex == 1 || seed.colorIndex == 3) ? 0.78 : 0.58
            if seed.hasHalo {
                let hr = frame.radius * 3.0
                context.fill(
                    Path(ellipseIn: CGRect(x: frame.point.x - hr, y: frame.point.y - hr, width: hr * 2, height: hr * 2)),
                    with: .radialGradient(
                        Gradient(colors: [color.opacity(frame.alpha * 0.42), .clear]),
                        center: frame.point,
                        startRadius: 0.5,
                        endRadius: hr
                    )
                )
                // Crisp 4-point diamond sunlight glint.
                let arm = frame.radius * 2.45
                var glint = Path()
                glint.move(to: CGPoint(x: frame.point.x - arm, y: frame.point.y))
                glint.addLine(to: CGPoint(x: frame.point.x + arm, y: frame.point.y))
                glint.move(to: CGPoint(x: frame.point.x, y: frame.point.y - arm))
                glint.addLine(to: CGPoint(x: frame.point.x, y: frame.point.y + arm))
                context.stroke(
                    glint,
                    with: .color(color.opacity(frame.alpha * alphaScale * 0.9)),
                    style: StrokeStyle(lineWidth: 0.95, lineCap: .round)
                )
            }
            let r = frame.radius * 1.15
            context.fill(
                Path(ellipseIn: CGRect(x: frame.point.x - r, y: frame.point.y - r, width: r * 2, height: r * 2)),
                with: .color(color.opacity(frame.alpha * alphaScale))
            )
        }
    }
}

/// Quiet marginal illustration anchored behind the lower edge of the workspace sidebar.
struct WorkspaceThemeIllustration: View {
    let choice: WorkspaceSession.Appearance
    var animate: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var activeState

    private static let yakouSidebarParticles = ThemeAmbientParticles.seeds(for: .yakou, count: 8)
    private static let shokouSidebarParticles = ThemeAmbientParticles.seeds(for: .shokou, count: 8)

    private var shouldAnimate: Bool {
        animate && !reduceMotion && !reduceTransparency && contrast == .standard && activeState != .inactive
    }

    var body: some View {
        if !reduceTransparency, contrast == .standard {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !shouldAnimate)) { timeline in
                let time = shouldAnimate ? timeline.date.timeIntervalSinceReferenceDate : 0
                Canvas { context, size in
                    guard size.width > 0, size.height > 0 else { return }
                    // Draw on a shared 240 × 168 artboard, anchored at the lower edge.
                    let scale = size.width / 240
                    context.translateBy(x: 0, y: size.height - 168 * scale)
                    context.scaleBy(x: scale, y: scale)
                    switch choice {
                    case .yakou:
                        aurora(in: context, at: time)
                    case .shokou:
                        dawn(in: context, at: time)
                    case .edohigan:
                        cherryBranch(in: context, at: time)
                    case .shinkai:
                        water(in: context, at: time)
                    case .crt:
                        phosphor(in: context, at: time)
                    default: break
                    }
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.55), location: 0.25),
                        .init(color: .black, location: 0.65),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func aurora(in context: GraphicsContext, at t: TimeInterval) {
        let sway1 = CGFloat(sin(t * (.pi * 2 / 16.0)) * 9)
        let sway2 = CGFloat(cos(t * (.pi * 2 / 25.0) + 0.9) * 7)

        var ribbon = Path()
        ribbon.move(to: CGPoint(x: -12, y: 124))
        ribbon.addCurve(
            to: CGPoint(x: 252, y: 44 + sway1 * 0.5),
            control1: CGPoint(x: 92, y: 14 - sway1),
            control2: CGPoint(x: 146, y: 156 + sway1)
        )
        ribbon.addCurve(
            to: CGPoint(x: -12, y: 151),
            control1: CGPoint(x: 126, y: 192 + sway1 * 0.4),
            control2: CGPoint(x: 112, y: 52 - sway1 * 0.4)
        )
        ribbon.closeSubpath()
        context.fill(ribbon, with: .linearGradient(
            Gradient(colors: [.mint.opacity(0.34), .indigo.opacity(0.24), .clear]),
            startPoint: CGPoint(x: 24, y: 56),
            endPoint: CGPoint(x: 215, y: 152)
        ))

        // Second parallax aurora ribbon in violet-teal.
        var upperRibbon = Path()
        upperRibbon.move(to: CGPoint(x: -10, y: 88 + sway2 * 0.5))
        upperRibbon.addCurve(
            to: CGPoint(x: 250, y: 92 - sway2 * 0.6),
            control1: CGPoint(x: 78, y: 132 + sway2),
            control2: CGPoint(x: 170, y: 26 - sway2)
        )
        upperRibbon.addCurve(
            to: CGPoint(x: -10, y: 116),
            control1: CGPoint(x: 162, y: 66 - sway2 * 0.5),
            control2: CGPoint(x: 88, y: 152 + sway2 * 0.5)
        )
        upperRibbon.closeSubpath()
        context.fill(upperRibbon, with: .linearGradient(
            Gradient(colors: [Color(hex: 0x9C94EC, opacity: 0.26), Color(hex: 0x4EC4BE, opacity: 0.18), .clear]),
            startPoint: CGPoint(x: 210, y: 40),
            endPoint: CGPoint(x: 36, y: 140)
        ))

        // Rising starlight motes drifting upward through the aurora.
        let artboard = CGSize(width: 240, height: 168)
        for seed in Self.yakouSidebarParticles {
            let frame = ThemeAmbientParticles.sample(seed, at: t, in: artboard)
            guard frame.alpha > 0.01 else { continue }
            let r = frame.radius * 0.85
            context.fill(
                Path(ellipseIn: CGRect(x: frame.point.x - r, y: frame.point.y - r, width: r * 2, height: r * 2)),
                with: .color(Color(hex: 0xD2CEFF, opacity: frame.alpha * 0.55))
            )
        }

        let stars: [(CGFloat, CGFloat, CGFloat, Double, Bool)] = [
            (21, 46, 1.0, 0.0, false), (48, 30, 1.4, 1.1, true), (83, 56, 1.0, 2.3, false), (124, 22, 1.0, 3.2, false),
            (154, 26, 1.3, 4.0, true), (183, 48, 1.4, 0.7, false), (208, 35, 1.0, 2.8, false), (224, 89, 1.1, 1.9, false),
            (66, 86, 1.1, 2.9, false), (112, 68, 1.2, 0.4, true), (195, 108, 1.0, 3.5, false), (34, 110, 1.0, 1.6, false),
        ]
        for (x, y, radius, phase, isCross) in stars {
            let wave = (sin(t * 1.15 + phase) + 1) * 0.5
            let twinkle = 0.30 + wave * 0.52
            if isCross {
                let arm = radius * (2.4 + CGFloat(wave) * 1.4)
                var star = Path()
                star.move(to: CGPoint(x: x - arm, y: y))
                star.addLine(to: CGPoint(x: x + arm, y: y))
                star.move(to: CGPoint(x: x, y: y - arm))
                star.addLine(to: CGPoint(x: x, y: y + arm))
                context.stroke(star, with: .color(.white.opacity(twinkle * 0.72)), lineWidth: 0.9)
            }
            context.fill(
                Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                with: .color(.white.opacity(twinkle))
            )
        }
    }

    private func dawn(in context: GraphicsContext, at t: TimeInterval) {
        let pulse = CGFloat((sin(t * (.pi * 2 / 9.0)) + 1) * 0.5)
        let sunCenter = CGPoint(x: 165, y: 102)

        // Three gliding dawn cloud ribbons drifting smoothly across the upper sidebar sky.
        let sidebarClouds: [(y: CGFloat, w: CGFloat, h: CGFloat, period: Double, phase: Double, color: UInt32, alpha: Double)] = [
            (28, 86, 11, 18.0, 0.12, 0xE38E76, 0.44),
            (44, 110, 14, 24.0, 0.52, 0xF0B795, 0.58),
            (58, 74, 10, 20.0, 0.81, 0xE38E76, 0.42),
        ]
        for cloud in sidebarClouds {
            let raw = ((t / cloud.period) + cloud.phase).truncatingRemainder(dividingBy: 1.0)
            let u = raw < 0 ? raw + 1.0 : raw
            let cx = -cloud.w * 0.55 + CGFloat(u) * (240 + cloud.w * 1.1)
            let fade = sin(u * .pi)
            let rect = CGRect(x: cx - cloud.w * 0.5, y: cloud.y - cloud.h * 0.5, width: cloud.w, height: cloud.h)
            context.fill(
                Path(ellipseIn: rect),
                with: .radialGradient(
                    Gradient(colors: [Color(hex: cloud.color, opacity: cloud.alpha * fade), .clear]),
                    center: CGPoint(x: rect.midX, y: rect.midY),
                    startRadius: 1,
                    endRadius: cloud.w * 0.52
                )
            )
        }

        // Twelve alternating long/short rotating & shimmering sunbeams behind the ridges.
        let baseAngle = t * (.pi * 2 / 26.0)
        for i in 0..<12 {
            let isLong = i.isMultiple(of: 2)
            let angle = baseAngle + Double(i) * (.pi / 6.0)
            let rayBreath = 0.36 + ((sin(t * 1.55 + Double(i) * 0.9) + 1) * 0.5) * 0.28
            let innerRadius: CGFloat = 20
            let outerRadius: CGFloat = (isLong ? 64 : 46) + pulse * 7
            let inner = CGPoint(x: sunCenter.x + CGFloat(cos(angle)) * innerRadius,
                                y: sunCenter.y + CGFloat(sin(angle)) * innerRadius)
            let outer = CGPoint(x: sunCenter.x + CGFloat(cos(angle)) * outerRadius,
                                y: sunCenter.y + CGFloat(sin(angle)) * outerRadius)
            let rayColor = isLong ? UInt32(0xE07A3C) : UInt32(0xF09C52)
            var ray = Path()
            ray.move(to: inner)
            ray.addLine(to: outer)
            context.stroke(
                ray,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: rayColor, opacity: rayBreath), .clear]),
                    startPoint: inner,
                    endPoint: outer
                ),
                style: StrokeStyle(lineWidth: isLong ? 2.4 : 1.5, lineCap: .round)
            )
        }

        // Two softly pulsing concentric dawn halo rings around the sun.
        for ringIndex in 0..<2 {
            let ringPhase = fractTime((t / 6.0) + Double(ringIndex) * 0.5)
            let ringRadius = 22 + CGFloat(ringPhase) * 26
            let ringAlpha = 0.32 * sin(ringPhase * .pi)
            context.stroke(
                Path(ellipseIn: CGRect(x: sunCenter.x - ringRadius, y: sunCenter.y - ringRadius,
                                       width: ringRadius * 2, height: ringRadius * 2)),
                with: .color(Color(hex: 0xE68545, opacity: ringAlpha)),
                lineWidth: 1.2
            )
        }

        let halo = CGRect(x: 128 - pulse * 4, y: 65 - pulse * 4, width: 74 + pulse * 8, height: 74 + pulse * 8)
        context.fill(
            Path(ellipseIn: halo),
            with: .radialGradient(
                Gradient(colors: [Color(hex: 0xEE9856, opacity: 0.44 + pulse * 0.12), .clear]),
                center: sunCenter,
                startRadius: 8,
                endRadius: 38 + pulse * 4
            )
        )
        let sun = CGRect(x: 147, y: 84, width: 36, height: 36)
        context.fill(Path(ellipseIn: sun), with: .color(Color(hex: 0xE88D4E, opacity: 0.82)))

        let mistShift1 = CGFloat(sin(t * (.pi * 2 / 16.0)) * 18)
        let mistShift2 = CGFloat(cos(t * (.pi * 2 / 23.0)) * 16)
        for (index, item) in [
            (106.0 as CGFloat, UInt32(0xD9A294), 0.42, CGFloat(0)),
            (124.0 as CGFloat, UInt32(0x8FA6C0), 0.40, mistShift1 * 0.35),
            (144.0 as CGFloat, UInt32(0x617D9E), 0.46, CGFloat(0)),
        ].enumerated() {
            let (height, color, alpha, shift) = item
            var ridge = Path()
            ridge.move(to: CGPoint(x: -16 + shift, y: height))
            ridge.addCurve(
                to: CGPoint(x: 256 + shift, y: height - 3),
                control1: CGPoint(x: 65 + shift, y: height - 34),
                control2: CGPoint(x: 120 + shift, y: height + 32)
            )
            ridge.addLine(to: CGPoint(x: 256, y: 169))
            ridge.addLine(to: CGPoint(x: -16, y: 169))
            ridge.closeSubpath()
            context.fill(ridge, with: .color(Color(hex: color, opacity: alpha)))

            if index == 0 {
                // High-contrast rolling morning mist ribbon nestled between the far and middle ridges.
                var mist1 = Path()
                mist1.move(to: CGPoint(x: -24 + mistShift1, y: 115))
                mist1.addCurve(
                    to: CGPoint(x: 264 + mistShift1, y: 112),
                    control1: CGPoint(x: 78 + mistShift1, y: 103),
                    control2: CGPoint(x: 162 + mistShift1, y: 124)
                )
                mist1.addLine(to: CGPoint(x: 264, y: 132))
                mist1.addLine(to: CGPoint(x: -24, y: 132))
                mist1.closeSubpath()
                context.fill(mist1, with: .color(Color(hex: 0xFFF9F2, opacity: 0.52)))
            } else if index == 1 {
                var mist2 = Path()
                mist2.move(to: CGPoint(x: -24 + mistShift2, y: 134))
                mist2.addCurve(
                    to: CGPoint(x: 264 + mistShift2, y: 131),
                    control1: CGPoint(x: 86 + mistShift2, y: 141),
                    control2: CGPoint(x: 174 + mistShift2, y: 124)
                )
                mist2.addLine(to: CGPoint(x: 264, y: 149))
                mist2.addLine(to: CGPoint(x: -24, y: 149))
                mist2.closeSubpath()
                context.fill(mist2, with: .color(Color(hex: 0xFCE2CC, opacity: 0.48)))
            }
        }

        // Two tiny soaring dawn birds gliding across the upper sidebar sky.
        let birdProgress = fractTime(t / 13.5)
        let birdFade = sin(birdProgress * .pi)
        let bx0 = 24 + CGFloat(birdProgress) * 168
        let by0 = 56 - CGFloat(birdProgress) * 18
        for (i, offset) in [(CGFloat(0), CGFloat(0)), (CGFloat(-14), CGFloat(6))].enumerated() {
            let flap = CGFloat(sin(t * 4.8 + Double(i) * 1.1) * 1.8)
            let bx = bx0 + offset.0
            let by = by0 + offset.1
            var wings = Path()
            wings.move(to: CGPoint(x: bx - 4.2, y: by - 1.0 + flap))
            wings.addQuadCurve(to: CGPoint(x: bx, y: by + 0.6), control: CGPoint(x: bx - 2.0, y: by - 2.8 + flap * 0.6))
            wings.addQuadCurve(to: CGPoint(x: bx + 4.2, y: by - 1.0 + flap), control: CGPoint(x: bx + 2.0, y: by - 2.8 + flap * 0.6))
            context.stroke(
                wings,
                with: .color(Color(hex: 0x3B5878, opacity: 0.56 * birdFade)),
                style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
            )
        }

        // Rich golden-amber & sky-blue morning dust motes lifting off the ridges.
        let artboard = CGSize(width: 240, height: 168)
        for seed in Self.shokouSidebarParticles {
            let frame = ThemeAmbientParticles.sample(seed, at: t, in: artboard)
            guard frame.alpha > 0.01 else { continue }
            let r = frame.radius * 0.92
            let color = seed.colorIndex.isMultiple(of: 2) ? Color(hex: 0xD87630) : Color(hex: 0x4478A6)
            if seed.index.isMultiple(of: 2) {
                let arm = r * 2.1
                var glint = Path()
                glint.move(to: CGPoint(x: frame.point.x - arm, y: frame.point.y))
                glint.addLine(to: CGPoint(x: frame.point.x + arm, y: frame.point.y))
                glint.move(to: CGPoint(x: frame.point.x, y: frame.point.y - arm))
                glint.addLine(to: CGPoint(x: frame.point.x, y: frame.point.y + arm))
                context.stroke(
                    glint,
                    with: .color(color.opacity(frame.alpha * 0.65)),
                    style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
                )
            }
            context.fill(
                Path(ellipseIn: CGRect(x: frame.point.x - r, y: frame.point.y - r, width: r * 2, height: r * 2)),
                with: .color(color.opacity(frame.alpha * 0.78))
            )
        }
    }

    private func fractTime(_ value: Double) -> Double {
        let f = value - floor(value)
        return f >= 1 ? 0 : f
    }

    private func cherryBranch(in context: GraphicsContext, at t: TimeInterval) {
        let flowers: [CGPoint] = [.init(x: 28, y: 108), .init(x: 61, y: 92), .init(x: 90, y: 95),
                                  .init(x: 83, y: 66), .init(x: 118, y: 82), .init(x: 143, y: 62)]
        var branch = Path()
        branch.move(to: CGPoint(x: -8, y: 149))
        branch.addQuadCurve(to: flowers[5], control: CGPoint(x: 49, y: 94))
        for (start, tip) in [(CGPoint(x: 15, y: 128), flowers[0]), (CGPoint(x: 42, y: 112), flowers[1]),
                             (CGPoint(x: 62, y: 102), flowers[3])] {
            branch.move(to: start)
            branch.addQuadCurve(to: tip, control: CGPoint(x: start.x + 12, y: tip.y + 6))
        }
        context.stroke(branch, with: .color(Color(hex: 0x7A5052, opacity: 0.42)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        for center in flowers {
            var blossom = context
            blossom.translateBy(x: center.x, y: center.y)
            for _ in 0..<5 {
                blossom.fill(Path(ellipseIn: CGRect(x: -3.8, y: -10, width: 7.6, height: 10)),
                             with: .color(Color(hex: 0xCD7E96, opacity: 0.52)))
                blossom.rotate(by: .degrees(72))
            }
            blossom.fill(Path(ellipseIn: CGRect(x: -1.8, y: -1.8, width: 3.6, height: 3.6)),
                         with: .color(Color(hex: 0xF2B8C6, opacity: 0.65)))
        }

        // Gently drifting sakura petals on slow sinusoidal arcs.
        let petals: [(startX: CGFloat, startY: CGFloat, period: Double, phase: Double)] = [
            (116, 62, 11.0, 0.0),
            (142, 58, 13.5, 0.33),
            (168, 72, 10.5, 0.61),
            (194, 52, 14.0, 0.18),
        ]
        for item in petals {
            let progress = ((t / item.period) + item.phase).truncatingRemainder(dividingBy: 1.0)
            let p = progress < 0 ? progress + 1.0 : progress
            let x = item.startX + CGFloat(sin(p * .pi * 2) * 14 + p * 22)
            let y = item.startY + CGFloat(p * 102)
            let fade = sin(p * .pi)
            var petalContext = context
            petalContext.translateBy(x: x, y: y)
            petalContext.rotate(by: .radians(sin(p * .pi * 3) * 0.7))
            petalContext.fill(
                Path(ellipseIn: CGRect(x: -2.6, y: -1.3, width: 5.2, height: 2.6)),
                with: .color(Color(hex: 0xD2859B, opacity: 0.55 * fade))
            )
        }
    }

    private func water(in context: GraphicsContext, at t: TimeInterval) {
        for i in 0..<4 {
            let y = CGFloat(i) * 11 + 96
            let phase = t * (.pi * 2 / 14.0) + Double(i) * 0.7
            let wave1 = CGFloat(sin(phase) * 5)
            let wave2 = CGFloat(cos(phase * 0.8) * 5)
            var crest = Path()
            crest.move(to: CGPoint(x: -4, y: y + wave1 * 0.4))
            crest.addCurve(
                to: CGPoint(x: 245, y: y - 28 + wave2 * 0.4),
                control1: CGPoint(x: 54, y: y - 50 - wave1),
                control2: CGPoint(x: 158, y: y + 34 + wave2)
            )
            context.stroke(crest, with: .color(.cyan.opacity(0.28 - Double(i) * 0.045)), lineWidth: 1.4)
        }

        let bubbles: [(x: CGFloat, r: CGFloat, period: Double, phase: Double)] = [
            (176, 3.5, 10.0, 0.1),
            (166, 2.2, 12.5, 0.45),
            (188, 4.5, 14.0, 0.75),
            (150, 2.6, 11.5, 0.28),
        ]
        for b in bubbles {
            let raw = ((t / b.period) + b.phase).truncatingRemainder(dividingBy: 1.0)
            let p = raw < 0 ? raw + 1.0 : raw
            let y = 136 - CGFloat(p * 104)
            let x = b.x + CGFloat(sin(p * .pi * 4) * 4)
            let alpha = 0.42 * sin(p * .pi)
            context.stroke(
                Path(ellipseIn: CGRect(x: x - b.r, y: y - b.r, width: b.r * 2, height: b.r * 2)),
                with: .color(.mint.opacity(alpha)),
                lineWidth: 1
            )
        }
    }

    private func phosphor(in context: GraphicsContext, at t: TimeInterval) {
        var lines = Path()
        for y in stride(from: 24, through: 168, by: 4) {
            lines.move(to: CGPoint(x: 0, y: y))
            lines.addLine(to: CGPoint(x: 240, y: y))
        }
        context.stroke(lines, with: .linearGradient(
            Gradient(colors: [.clear, .green.opacity(0.20)]),
            startPoint: .init(x: 0, y: 24),
            endPoint: .init(x: 0, y: 168)
        ), lineWidth: 1)

        // Quiet single phosphor sweep band across the margin corner.
        let sweepPhase = (t / 9.0).truncatingRemainder(dividingBy: 1.0)
        let sweepY = CGFloat(sweepPhase < 0 ? sweepPhase + 1.0 : sweepPhase) * 168
        context.fill(
            Path(CGRect(x: 0, y: sweepY - 10, width: 240, height: 20)),
            with: .linearGradient(
                Gradient(colors: [.clear, .green.opacity(0.08), .clear]),
                startPoint: .init(x: 0, y: sweepY - 10),
                endPoint: .init(x: 0, y: sweepY + 10)
            )
        )

        let bezel = CGRect(x: 14, y: 122, width: 78, height: 34)
        context.stroke(Path(roundedRect: bezel, cornerRadius: 4), with: .color(.green.opacity(0.26)), lineWidth: 1)

        var chevron = Path()
        chevron.move(to: CGPoint(x: 23, y: 133))
        chevron.addLine(to: CGPoint(x: 30, y: 139))
        chevron.addLine(to: CGPoint(x: 23, y: 145))
        context.stroke(chevron, with: .color(.green.opacity(0.58)), lineWidth: 2)

        let cursorOpacity = 0.20 + ((sin(t * (.pi * 2 / 1.4)) + 1) * 0.5) * 0.48
        var cursor = Path()
        cursor.move(to: CGPoint(x: 36, y: 145))
        cursor.addLine(to: CGPoint(x: 47, y: 145))
        context.stroke(cursor, with: .color(.green.opacity(cursorOpacity)), lineWidth: 2)
    }
}
