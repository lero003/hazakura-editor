import SwiftUI

/// Calm, window-wide ambient backdrop for named themes. Writing paper cards sit opaque above it.
/// Ambient animation runs at 12 fps only while the window is active and accessibility motion permits.
struct WorkspaceThemeWash: View {
    let choice: WorkspaceSession.Appearance
    var animate: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var activeState

    private var shouldAnimate: Bool {
        animate && !reduceMotion && !reduceTransparency && contrast == .standard && activeState != .inactive
    }

    var body: some View {
        if !reduceTransparency, contrast == .standard, let baseColors {
            TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: !shouldAnimate)) { timeline in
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
            // Soft twinkling stars visible around the header and window corners.
            let points: [(CGFloat, CGFloat, CGFloat, Double)] = [
                (0.08, 0.05, 1.2, 0.0), (0.24, 0.03, 1.0, 1.3), (0.72, 0.04, 1.3, 2.5),
                (0.91, 0.06, 1.1, 0.8), (0.04, 0.42, 1.1, 3.1), (0.96, 0.54, 1.2, 1.9),
            ]
            for (rx, ry, r, phase) in points {
                let alpha = 0.20 + ((sin(t * 1.15 + phase) + 1) * 0.5) * 0.45
                context.fill(
                    Path(ellipseIn: CGRect(x: size.width * rx, y: size.height * ry, width: r * 2, height: r * 2)),
                    with: .color(.white.opacity(alpha))
                )
            }
        case .shokou:
            let shift = CGFloat(sin(t * (.pi * 2 / 20.0)) * 28)
            context.fill(
                Path(CGRect(x: 0, y: 0, width: size.width, height: 84)),
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xFBE4C8, opacity: 0.22), Color(hex: 0xD6E7FA, opacity: 0.10), .clear]),
                    startPoint: CGPoint(x: size.width * 0.5 + shift, y: 0),
                    endPoint: CGPoint(x: size.width * 0.5 + shift, y: 84)
                )
            )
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
}

/// Quiet marginal illustration anchored behind the lower edge of the workspace sidebar.
struct WorkspaceThemeIllustration: View {
    let choice: WorkspaceSession.Appearance
    var animate: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var activeState

    private var shouldAnimate: Bool {
        animate && !reduceMotion && !reduceTransparency && contrast == .standard && activeState != .inactive
    }

    var body: some View {
        if !reduceTransparency, contrast == .standard {
            TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: !shouldAnimate)) { timeline in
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
        let sway = CGFloat(sin(t * (.pi * 2 / 16.0)) * 9)
        var ribbon = Path()
        ribbon.move(to: CGPoint(x: -12, y: 124))
        ribbon.addCurve(
            to: CGPoint(x: 252, y: 44 + sway * 0.5),
            control1: CGPoint(x: 92, y: 14 - sway),
            control2: CGPoint(x: 146, y: 156 + sway)
        )
        ribbon.addCurve(
            to: CGPoint(x: -12, y: 151),
            control1: CGPoint(x: 126, y: 192 + sway * 0.4),
            control2: CGPoint(x: 112, y: 52 - sway * 0.4)
        )
        ribbon.closeSubpath()
        context.fill(ribbon, with: .linearGradient(
            Gradient(colors: [.mint.opacity(0.32), .indigo.opacity(0.22), .clear]),
            startPoint: CGPoint(x: 24, y: 56),
            endPoint: CGPoint(x: 215, y: 152)
        ))

        let stars: [(CGFloat, CGFloat, CGFloat, Double)] = [
            (21, 46, 1.0, 0.0), (48, 30, 1.4, 1.1), (83, 56, 1.0, 2.3), (124, 22, 1.0, 3.2),
            (154, 26, 1.2, 4.0), (183, 48, 1.4, 0.7), (208, 35, 1.0, 2.8), (224, 89, 1.1, 1.9),
        ]
        for (x, y, radius, phase) in stars {
            let twinkle = 0.35 + ((sin(t * 1.1 + phase) + 1) * 0.5) * 0.40
            context.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
                with: .color(.white.opacity(twinkle))
            )
        }
    }

    private func dawn(in context: GraphicsContext, at t: TimeInterval) {
        let pulse = CGFloat((sin(t * (.pi * 2 / 14.0)) + 1) * 0.5)
        let halo = CGRect(x: 132 - pulse * 3, y: 69 - pulse * 3, width: 66 + pulse * 6, height: 66 + pulse * 6)
        context.fill(
            Path(ellipseIn: halo),
            with: .radialGradient(
                Gradient(colors: [Color(hex: 0xF3B178, opacity: 0.34 + pulse * 0.08), .clear]),
                center: CGPoint(x: 165, y: 102),
                startRadius: 8,
                endRadius: 34 + pulse * 3
            )
        )
        let sun = CGRect(x: 147, y: 84, width: 36, height: 36)
        context.fill(Path(ellipseIn: sun), with: .color(Color(hex: 0xEEA268, opacity: 0.68)))

        let mistShift = CGFloat(sin(t * (.pi * 2 / 22.0)) * 12)
        for (height, color, alpha, shift): (CGFloat, UInt32, Double, CGFloat) in [
            (106, 0xD9A294, 0.38, 0),
            (124, 0x99ADC4, 0.36, mistShift * 0.35),
            (144, 0x6F88A6, 0.42, 0),
        ] {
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
        }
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
