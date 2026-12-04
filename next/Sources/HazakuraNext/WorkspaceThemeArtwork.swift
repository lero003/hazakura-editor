import SwiftUI

/// A low-frequency wash over the window material. The opaque writing surfaces sit above it.
struct WorkspaceThemeWash: View {
    let choice: WorkspaceSession.Appearance
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if !reduceTransparency, contrast == .standard {
            if let colors {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var colors: [Color]? {
        let stops: [UInt32]
        switch choice {
        case .yakou: stops = [0x332E58, 0x223C50, 0x23233D]
        case .shokou: stops = [0xD9E9F8, 0xF9F1DC, 0xF6C6AC]
        case .edohigan: stops = [0xF2DADD, 0xF6EBDF, 0xE3DBBC]
        case .shinkai: stops = [0x215868, 0x133849, 0x0C2438]
        case .crt: stops = [0x203822, 0x102217, 0x182B1B]
        default: return nil
        }
        return stops.map { Color(hex: $0, opacity: 0.72) }
    }
}

/// Static marginal illustrations keep text entry and preview scrolling free of animation.
struct WorkspaceThemeIllustration: View {
    let choice: WorkspaceSession.Appearance
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if !reduceTransparency, contrast == .standard {
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                // Draw on a shared 240 × 168 artboard, anchored at the lower edge.
                let scale = size.width / 240
                context.translateBy(x: 0, y: size.height - 168 * scale)
                context.scaleBy(x: scale, y: scale)
                switch choice {
                case .yakou:
                    aurora(in: context)
                case .shokou:
                    dawn(in: context)
                case .edohigan:
                    cherryBranch(in: context)
                case .shinkai:
                    water(in: context)
                case .crt:
                    phosphor(in: context)
                default: break
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func aurora(in context: GraphicsContext) {
        var ribbon = Path()
        ribbon.move(to: CGPoint(x: -12, y: 126))
        ribbon.addCurve(to: CGPoint(x: 252, y: 50), control1: CGPoint(x: 95, y: 16), control2: CGPoint(x: 143, y: 163))
        ribbon.addCurve(to: CGPoint(x: -12, y: 151), control1: CGPoint(x: 125, y: 192), control2: CGPoint(x: 112, y: 52))
        ribbon.closeSubpath()
        context.fill(ribbon, with: .linearGradient(Gradient(colors: [.mint.opacity(0.38), .purple.opacity(0.2), .clear]),
                                                    startPoint: CGPoint(x: 30, y: 60), endPoint: CGPoint(x: 205, y: 147)))
        for (x, y, radius): (CGFloat, CGFloat, CGFloat) in [(21, 48, 1), (48, 32, 1.5), (83, 56, 1), (154, 24, 1),
                                                            (183, 48, 1.5), (208, 35, 1), (224, 89, 1)] {
            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)), with: .color(.white.opacity(0.6)))
        }
    }

    private func dawn(in context: GraphicsContext) {
        let sun = CGRect(x: 145, y: 82, width: 40, height: 40)
        context.fill(Path(ellipseIn: sun), with: .color(Color(hex: 0xEBA36D, opacity: 0.58)))
        for (height, color): (CGFloat, UInt32) in [(106, 0xDBA598), (132, 0x879CB6)] {
            var ridge = Path()
            ridge.move(to: CGPoint(x: -4, y: height))
            ridge.addCurve(to: CGPoint(x: 245, y: height - 3), control1: CGPoint(x: 65, y: height - 38),
                           control2: CGPoint(x: 111, y: height + 39))
            ridge.addLine(to: CGPoint(x: 245, y: 169))
            ridge.addLine(to: CGPoint(x: -4, y: 169))
            ridge.closeSubpath()
            context.fill(ridge, with: .color(Color(hex: color, opacity: 0.40)))
        }
    }

    private func cherryBranch(in context: GraphicsContext) {
        let flowers: [CGPoint] = [.init(x: 30, y: 106), .init(x: 61, y: 92), .init(x: 90, y: 95),
                                  .init(x: 83, y: 66), .init(x: 118, y: 82), .init(x: 143, y: 62)]
        var branch = Path()
        branch.move(to: CGPoint(x: -8, y: 149))
        branch.addQuadCurve(to: flowers[5], control: CGPoint(x: 49, y: 94))
        for (start, tip) in [(CGPoint(x: 15, y: 128), flowers[0]), (CGPoint(x: 42, y: 112), flowers[1]),
                             (CGPoint(x: 62, y: 102), flowers[3])] {
            branch.move(to: start)
            branch.addQuadCurve(to: tip, control: CGPoint(x: start.x + 12, y: tip.y + 6))
        }
        context.stroke(branch, with: .color(Color(hex: 0x845C5C, opacity: 0.42)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        for center in flowers {
            var blossom = context
            blossom.translateBy(x: center.x, y: center.y)
            for _ in 0..<5 {
                blossom.fill(Path(ellipseIn: CGRect(x: -3.8, y: -10, width: 7.6, height: 10)),
                             with: .color(Color(hex: 0xCA8297, opacity: 0.55)))
                blossom.rotate(by: .degrees(72))
            }
        }
    }

    private func water(in context: GraphicsContext) {
        for i in 0..<4 {
            let y = CGFloat(i) * 11 + 96
            var crest = Path()
            crest.move(to: CGPoint(x: -4, y: y))
            crest.addCurve(to: CGPoint(x: 245, y: y - 31), control1: CGPoint(x: 49, y: y - 56),
                           control2: CGPoint(x: 160, y: y + 40))
            context.stroke(crest, with: .color(.cyan.opacity(0.29 - Double(i) * 0.05)), lineWidth: 1.5)
        }
        for bubble in [CGRect(x: 176, y: 38, width: 7, height: 7), CGRect(x: 168, y: 56, width: 4, height: 4),
                       CGRect(x: 186, y: 77, width: 10, height: 10)] {
            context.stroke(Path(ellipseIn: bubble), with: .color(.mint.opacity(0.4)), lineWidth: 1)
        }
    }

    private func phosphor(in context: GraphicsContext) {
        // Fade the scan lines into the margin, keeping the document itself unfiltered.
        var lines = Path()
        for y in stride(from: 30, through: 168, by: 5) {
            lines.move(to: CGPoint(x: 0, y: y))
            lines.addLine(to: CGPoint(x: 240, y: y))
        }
        context.stroke(lines, with: .linearGradient(Gradient(colors: [.clear, .green.opacity(0.24)]),
                                                      startPoint: .init(x: 0, y: 30), endPoint: .init(x: 0, y: 168)), lineWidth: 1)
        var prompt = Path()
        prompt.move(to: CGPoint(x: 21, y: 133))
        prompt.addLine(to: CGPoint(x: 28, y: 139))
        prompt.addLine(to: CGPoint(x: 21, y: 145))
        prompt.move(to: CGPoint(x: 34, y: 145))
        prompt.addLine(to: CGPoint(x: 44, y: 145))
        context.stroke(prompt, with: .color(.green.opacity(0.55)), lineWidth: 2)
    }
}
