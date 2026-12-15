import SwiftUI

extension EnvironmentValues {
    @Entry var pauseAvatarAnimation = false
}

/// The default crystal avatar: an elongated octahedron with shaded
/// facets, bright edges, a glowing core and orbiting motes. Spins faster while she's working.
struct MistAvatar: View {
    @Environment(\.pauseAvatarAnimation) private var pausedByScreen
    private var paused: Bool { pausedByScreen || !AppSettings.shared.animateAvatars }
    var size: CGFloat = 56
    var active = false
    var color: Color = Theme.mist

    private struct Face { let pts: [CGPoint]; let depth: Double; let shade: Double }

    var body: some View {
        // The idle spin is slow, so 30fps looks the same and halves the redraw cost.
        TimelineView(.animation(minimumInterval: active ? nil : 1.0 / 30, paused: paused)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, canvasSize in
                draw(in: &ctx, size: canvasSize, t: t)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func draw(in ctx: inout GraphicsContext, size s: CGSize, t: Double) {
        let energy = active ? 0.72 + 0.05 * sin(t * 2.2) : 0.38
        let spin = (active ? 3.2 : 0.55) * t + .pi / 4
        let center = CGPoint(x: s.width / 2, y: s.height / 2 + CGFloat(sin(t * 1.5) * 0.03) * s.height)
        let unit = s.height / 3.4

        // Halo
        let haloR = unit * (1.5 + energy * 0.5)
        ctx.fill(Path(ellipseIn: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)),
                 with: .radialGradient(Gradient(colors: [color.opacity(0.18 + energy * 0.22), .clear]),
                                       center: center, startRadius: 0, endRadius: haloR))

        // Octahedron: apexes at ±1.3, equator radius 0.8, rotating about the vertical axis.
        func project(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: center.x + CGFloat(x) * unit, y: center.y - CGFloat(y) * unit)
        }
        let eq = (0..<4).map { k -> (x: Double, z: Double) in
            let a = spin + Double(k) * .pi / 2
            return (0.8 * cos(a), 0.8 * sin(a))
        }
        let light = (x: -0.55, y: 0.75, z: 0.65)
        var faces: [Face] = []
        for k in 0..<4 {
            let a = eq[k], b = eq[(k + 1) % 4]
            for apexY in [1.3, -1.3] {
                // Face normal from the cross product of two edges.
                let u = (x: a.x, y: -apexY, z: a.z), v = (x: b.x, y: -apexY, z: b.z)
                var n = (x: u.y * v.z - u.z * v.y, y: u.z * v.x - u.x * v.z, z: u.x * v.y - u.y * v.x)
                if n.y * apexY < 0 { n = (-n.x, -n.y, -n.z) }
                let len = sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
                let nz = n.z / len
                let diff = max(0, (n.x * light.x + n.y * light.y + n.z * light.z) / len)
                faces.append(Face(pts: [project(0, apexY), project(a.x, 0), project(b.x, 0)],
                                  depth: nz, shade: diff))
            }
        }

        // Back faces first, dimmed, then core, then front faces with fresnel-ish highlights.
        for f in faces where f.depth <= 0 {
            ctx.fill(path(f.pts), with: .color(color.opacity(0.18 + 0.1 * f.shade)))
        }
        let coreR = unit * (0.45 + energy * 0.4)
        ctx.fill(Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
                 with: .radialGradient(Gradient(colors: [.white.opacity(0.95), color.opacity(0.5), .clear]),
                                       center: center, startRadius: 0, endRadius: coreR))
        for f in faces where f.depth > 0 {
            let fres = pow(1 - f.depth, 2.2)
            let brightness = (0.3 + 0.7 * f.shade) * (0.78 + 0.5 * energy)
            ctx.fill(path(f.pts), with: .linearGradient(
                Gradient(colors: [color.opacity(0.55 + 0.35 * brightness), Color.white.opacity(0.15 + 0.5 * fres)]),
                startPoint: f.pts[1], endPoint: f.pts[0]))
            ctx.stroke(path(f.pts), with: .color(Color(red: 0.9, green: 0.98, blue: 1).opacity(0.85)), lineWidth: max(0.6, unit * 0.025))
        }

        // Orbiting motes
        for i in 0..<18 {
            let a = Double(i) / 18 * .pi * 2 - t * (0.25 + (active ? 3.2 : 0.55) * 0.15)
            let r = 1.25 + Double(i % 3) * 0.14
            let z = sin(a) * r
            let p = project(cos(a) * r, Double((i * 37) % 11) / 11 - 0.5)
            let d = unit * 0.06 * (z > 0 ? 1.2 : 0.8)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)),
                     with: .color(Color.white.opacity((0.35 + energy * 0.5) * (z > 0 ? 1 : 0.5))))
        }
    }

    private func path(_ pts: [CGPoint]) -> Path {
        var p = Path()
        p.addLines(pts)
        p.closeSubpath()
        return p
    }
}

#Preview {
    HStack(spacing: 30) {
        MistAvatar(size: 120)
        MistAvatar(size: 120, active: true)
    }
    .padding()
    .background(Theme.background)
}
