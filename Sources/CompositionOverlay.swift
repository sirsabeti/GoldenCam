import SwiftUI

enum OverlayKind: String, CaseIterable, Identifiable {
    case none, thirds, phi, spiral, triangles, diagonals, center

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "خاموش"
        case .thirds: return "یک‌سوم"
        case .phi: return "Phi"
        case .spiral: return "مارپیچ طلایی"
        case .triangles: return "مثلث طلایی"
        case .diagonals: return "قطرها"
        case .center: return "مرکز"
        }
    }

    /// Overlays that can be rotated / flipped.
    var hasVariants: Bool { self == .spiral || self == .triangles }
}

/// Draws the composition guides inside the camera frame.
struct CompositionOverlay: Shape {
    var kind: OverlayKind
    var variant: Int

    func path(in r: CGRect) -> Path {
        var p = Path()
        switch kind {
        case .none:
            break
        case .thirds:
            grid(&p, r, 1.0 / 3.0)
        case .phi:
            grid(&p, r, 0.381966) // 1 / (1 + φ)
        case .center:
            p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        case .diagonals:
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        case .triangles:
            triangles(&p, r)
        case .spiral:
            spiral(&p, r)
        }
        return p
    }

    private func grid(_ p: inout Path, _ r: CGRect, _ f: CGFloat) {
        for t in [f, 1 - f] {
            let x = r.minX + r.width * t
            let y = r.minY + r.height * t
            p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
            p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
        }
    }

    /// One diagonal plus perpendiculars from the two other corners.
    private func triangles(_ p: inout Path, _ r: CGRect) {
        let flip = variant % 2 == 1
        let a = flip ? CGPoint(x: r.maxX, y: r.minY) : CGPoint(x: r.minX, y: r.minY)
        let b = flip ? CGPoint(x: r.minX, y: r.maxY) : CGPoint(x: r.maxX, y: r.maxY)
        let c1 = flip ? CGPoint(x: r.minX, y: r.minY) : CGPoint(x: r.maxX, y: r.minY)
        let c2 = flip ? CGPoint(x: r.maxX, y: r.maxY) : CGPoint(x: r.minX, y: r.maxY)
        p.move(to: a); p.addLine(to: b)
        for c in [c1, c2] {
            p.move(to: c)
            p.addLine(to: foot(of: c, onLineFrom: a, to: b))
        }
    }

    private func foot(of pt: CGPoint, onLineFrom a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let t = ((pt.x - a.x) * dx + (pt.y - a.y) * dy) / (dx * dx + dy * dy)
        return CGPoint(x: a.x + t * dx, y: a.y + t * dy)
    }

    /// Fibonacci spiral built from quarter circles in a golden rectangle,
    /// stretched to the frame. `variant` picks one of 4 orientations.
    private func spiral(_ p: inout Path, _ r: CGRect) {
        let phi: CGFloat = (1 + sqrt(5)) / 2
        var x: CGFloat = 0, y: CGFloat = 0, w: CGFloat = phi, h: CGFloat = 1
        var pts: [CGPoint] = []

        for k in 0..<12 {
            let step = k % 4
            let s = min(w, h)
            let center: CGPoint
            switch step {
            case 0: // square on the left
                center = CGPoint(x: x + s, y: y + s); x += s; w -= s
            case 1: // square on top
                center = CGPoint(x: x, y: y + s); y += s; h -= s
            case 2: // square on the right
                center = CGPoint(x: x + w - s, y: y); w -= s
            default: // square at the bottom
                center = CGPoint(x: x + w, y: y + h - s); h -= s
            }
            let start = CGFloat.pi + CGFloat(step) * .pi / 2
            for i in 0...16 {
                let a = start + CGFloat(i) / 16 * .pi / 2
                pts.append(CGPoint(x: center.x + s * cos(a), y: center.y + s * sin(a)))
            }
        }

        let portrait = r.height > r.width
        let mapped = pts.map { q -> CGPoint in
            var u = q.x / phi
            var v = q.y
            if portrait { swap(&u, &v) }
            switch variant % 4 {
            case 1: u = 1 - u
            case 2: u = 1 - u; v = 1 - v
            case 3: v = 1 - v
            default: break
            }
            return CGPoint(x: r.minX + u * r.width, y: r.minY + v * r.height)
        }
        p.addLines(mapped)
    }
}
