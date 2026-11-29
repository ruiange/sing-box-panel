import SwiftUI

enum GlassPalette {
    static let ink = Color(red: 0.045, green: 0.075, blue: 0.15)
    static let secondary = Color(red: 0.24, green: 0.29, blue: 0.40)
    static let green = Color(red: 0.035, green: 0.76, blue: 0.18)
}

struct GlassPanel<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let cornerRadius: CGFloat
    private let content: Content

    init(cornerRadius: CGFloat = 20, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .clipShape(outline)
            .background {
                ZStack {
                    if reduceTransparency {
                        outline.fill(Color(red: 0.94, green: 0.96, blue: 0.98))
                    } else {
                        outline.fill(.ultraThinMaterial).opacity(0.28)
                        outline.fill(LinearGradient(
                            colors: [.white.opacity(0.63), .white.opacity(0.25), .white.opacity(0.44)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                    }
                }
                .shadow(color: GlassPalette.ink.opacity(0.055), radius: 12, y: 5)
            }
            .overlay {
                outline.strokeBorder(.white.opacity(0.9), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct GlassBackdrop: View {
    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [
                        Color(red: 0.99, green: 0.90, blue: 0.94),
                        Color(red: 0.83, green: 0.89, blue: 0.98),
                        Color(red: 0.80, green: 0.84, blue: 0.95)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                glow(.mint, radius: size.width * 0.41, x: 0.23, y: 0.60, size: size)
                glow(.white, radius: size.width * 0.34, x: 0.39, y: 0.21, size: size)
                glow(.pink, radius: size.width * 0.37, x: 0.90, y: 0.78, size: size)
                glow(.cyan, radius: size.width * 0.32, x: 0.93, y: 0.18, size: size)

                RefractedFold()
                    .frame(width: size.width * 0.19, height: size.height * 0.21)
                    .rotationEffect(.degrees(-17))
                    .position(x: size.width * 0.55, y: size.height * 0.025)
                RefractedFold()
                    .frame(width: size.width * 0.27, height: size.height * 0.29)
                    .rotationEffect(.degrees(-9))
                    .position(x: size.width * 0.028, y: size.height * 0.70)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func glow(_ color: Color, radius: CGFloat, x: CGFloat, y: CGFloat, size: CGSize) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(0.29), color.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: radius))
            .frame(width: radius * 2, height: radius * 2)
            .position(x: size.width * x, y: size.height * y)
    }
}

// Two translucent surfaces share an edge, like a folded sheet of colored glass.
private struct RefractedFold: View {
    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let rear = Path { path in
                path.move(to: CGPoint(x: 0, y: size.height * 0.16))
                path.addQuadCurve(to: CGPoint(x: size.width * 0.83, y: size.height * 0.23),
                                  control: CGPoint(x: size.width * 0.66, y: -size.height * 0.26))
                path.addQuadCurve(to: CGPoint(x: size.width * 0.13, y: size.height * 0.79),
                                  control: CGPoint(x: size.width * 1.02, y: size.height * 0.60))
                path.addQuadCurve(to: CGPoint(x: 0, y: size.height * 0.16),
                                  control: CGPoint(x: -size.width * 0.04, y: size.height * 0.60))
                path.closeSubpath()
            }
            let front = Path { path in
                path.move(to: CGPoint(x: size.width * 0.04, y: size.height * 0.76))
                path.addQuadCurve(to: CGPoint(x: size.width, y: size.height * 0.41),
                                  control: CGPoint(x: size.width * 1.04, y: size.height * 0.04))
                path.addQuadCurve(to: CGPoint(x: size.width * 0.08, y: size.height),
                                  control: CGPoint(x: size.width * 0.97, y: size.height * 0.76))
                path.addQuadCurve(to: CGPoint(x: size.width * 0.04, y: size.height * 0.76),
                                  control: CGPoint(x: size.width * 0.16, y: size.height * 0.90))
                path.closeSubpath()
            }
            ZStack {
                rear.fill(LinearGradient(colors: [.pink.opacity(0.22), .white.opacity(0.44), .cyan.opacity(0.4)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                rear.stroke(.white.opacity(0.8), lineWidth: 1)
                front.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(0.64), location: 0),
                    .init(color: .cyan.opacity(0.28), location: 0.32),
                    .init(color: .green.opacity(0.26), location: 0.57),
                    .init(color: .white.opacity(0.88), location: 0.78),
                    .init(color: .blue.opacity(0.24), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                front.stroke(.white.opacity(0.9), lineWidth: 1.3)
            }
        }
    }
}
