import SwiftUI

enum OverlayKind: String, CaseIterable, Identifiable {
    case none, thirds, phi, spiral, phiSpiral, triangles, armature, diagonals, quadrants, rabatment, center, formats

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "خاموش"
        case .thirds: return "یک‌سوم"
        case .phi: return "Phi"
        case .spiral: return "مارپیچ طلایی"
        case .phiSpiral: return "Phi + مارپیچ"
        case .triangles: return "مثلث طلایی"
        case .armature: return "تقارن پویا"
        case .diagonals: return "قطرها"
        case .quadrants: return "شبکه ۴×۴"
        case .rabatment: return "رباتمان"
        case .center: return "مرکز"
        case .formats: return "قاب شبکه‌ها"
        }
    }

    var variantCount: Int {
        switch self {
        case .spiral, .phiSpiral, .formats: return 4
        case .triangles: return 2
        default: return 1
        }
    }

    var hasVariants: Bool { variantCount > 1 }

    /// Use golden-ratio power points (instead of thirds) for the AI assistant.
    var prefersPhi: Bool {
        switch self {
        case .phi, .spiral, .phiSpiral, .triangles: return true
        default: return false
        }
    }

    func variantLabel(_ v: Int) -> String? {
        guard self == .formats else { return nil }
        return ["1:1", "4:5", "9:16", "16:9"][v % 4]
    }
}

enum OverlayColor: String, CaseIterable, Identifiable {
    case white, red, yellow, green
    var id: String { rawValue }
    var title: String {
        switch self {
        case .white: return "سفید"
        case .red: return "قرمز"
        case .yellow: return "زرد"
        case .green: return "سبز"
        }
    }
    var color: Color {
        switch self {
        case .white: return .white
        case .red: return .red
        case .yellow: return .yellow
        case .green: return .green
        }
    }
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
            lines(&p, r, [1.0 / 3.0, 2.0 / 3.0])
        case .phi:
            lines(&p, r, [0.381966, 0.618034])
        case .spiral:
            spiral(&p, r)
        case .phiSpiral:
            lines(&p, r, [0.381966, 0.618034])
            spiral(&p, r)
        case .triangles:
            triangles(&p, r)
        case .armature:
            armature(&p, r)
        case .diagonals:
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        case .quadrants:
            lines(&p, r, [0.25, 0.5, 0.75])
        case .rabatment:
            rabatment(&p, r)
        case .center:
            lines(&p, r, [0.5])
            let c = min(r.width, r.height) * 0.08
            p.addEllipse(in: CGRect(x: r.midX - c, y: r.midY - c, width: c * 2, height: c * 2))
        case .formats:
            formats(&p, r)
        }
        return p
    }

    private func lines(_ p: inout Path, _ r: CGRect, _ fractions: [CGFloat]) {
        for t in fractions {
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

    /// Dynamic symmetry: both diagonals plus the four reciprocals.
    private func armature(_ p: inout Path, _ r: CGRect) {
        let tl = CGPoint(x: r.minX, y: r.minY), tr = CGPoint(x: r.maxX, y: r.minY)
        let bl = CGPoint(x: r.minX, y: r.maxY), br = CGPoint(x: r.maxX, y: r.maxY)
        p.move(to: tl); p.addLine(to: br)
        p.move(to: tr); p.addLine(to: bl)
        let w = r.width, h = r.height
        ray(&p, from: tr, dx: -h, dy: w, in: r)
        ray(&p, from: bl, dx: h, dy: -w, in: r)
        ray(&p, from: tl, dx: h, dy: w, in: r)
        ray(&p, from: br, dx: -h, dy: -w, in: r)
    }

    private func ray(_ p: inout Path, from o: CGPoint, dx: CGFloat, dy: CGFloat, in r: CGRect) {
        var best = CGFloat.greatestFiniteMagnitude
        if dx != 0 {
            for x in [r.minX, r.maxX] {
                let t = (x - o.x) / dx
                if t > 1e-6 { best = min(best, t) }
            }
        }
        if dy != 0 {
            for y in [r.minY, r.maxY] {
                let t = (y - o.y) / dy
                if t > 1e-6 { best = min(best, t) }
            }
        }
        guard best < CGFloat.greatestFiniteMagnitude else { return }
        p.move(to: o)
        p.addLine(to: CGPoint(x: o.x + dx * best, y: o.y + dy * best))
    }

    /// Squares built on each short side.
    private func rabatment(_ p: inout Path, _ r: CGRect) {
        if r.height >= r.width {
            for y in [r.minY + r.width, r.maxY - r.width] {
                p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
            }
        } else {
            for x in [r.minX + r.height, r.maxX - r.height] {
                p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
            }
        }
    }

    /// Crop guide for social formats.
    private func formats(_ p: inout Path, _ r: CGRect) {
        let ratios: [CGFloat] = [1, 4.0 / 5.0, 9.0 / 16.0, 16.0 / 9.0] // width / height
        let ar = ratios[variant % 4]
        var w = r.width
        var h = r.width / ar
        if h > r.height {
            h = r.height
            w = h * ar
        }
        p.addRect(CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
    }

    /// Fibonacci spiral from quarter circles in a golden rectangle, stretched to the frame.
    private func spiral(_ p: inout Path, _ r: CGRect) {
        let phi: CGFloat = (1 + sqrt(5)) / 2
        var x: CGFloat = 0, y: CGFloat = 0, w: CGFloat = phi, h: CGFloat = 1
        var pts: [CGPoint] = []

        for k in 0..<12 {
            let step = k % 4
            let s = min(w, h)
            let center: CGPoint
            switch step {
            case 0:
                center = CGPoint(x: x + s, y: y + s); x += s; w -= s
            case 1:
                center = CGPoint(x: x, y: y + s); y += s; h -= s
            case 2:
                center = CGPoint(x: x + w - s, y: y); w -= s
            default:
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
            let n = CompositionOverlay.mapSpiral(q, variant: variant, portrait: portrait)
            return CGPoint(x: r.minX + n.x * r.width, y: r.minY + n.y * r.height)
        }
        p.addLines(mapped)
    }

    /// Golden-rectangle coordinates (φ × 1) → normalized frame coordinates.
    static func mapSpiral(_ q: CGPoint, variant: Int, portrait: Bool) -> CGPoint {
        let phi: CGFloat = (1 + sqrt(5)) / 2
        var u = q.x / phi
        var v = q.y
        if portrait { swap(&u, &v) }
        switch variant % 4 {
        case 1: u = 1 - u
        case 2: u = 1 - u; v = 1 - v
        case 3: v = 1 - v
        default: break
        }
        return CGPoint(x: u, y: v)
    }

    /// The point the golden spiral converges to.
    static func spiralEye(variant: Int, portrait: Bool) -> CGPoint {
        let phi: CGFloat = (1 + sqrt(5)) / 2
        var x: CGFloat = 0, y: CGFloat = 0, w: CGFloat = phi, h: CGFloat = 1
        for k in 0..<40 {
            let s = min(w, h)
            switch k % 4 {
            case 0: x += s; w -= s
            case 1: y += s; h -= s
            case 2: w -= s
            default: h -= s
            }
        }
        return mapSpiral(CGPoint(x: x + w / 2, y: y + h / 2), variant: variant, portrait: portrait)
    }
}

/// A place in the frame where a composition rule wants the subject.
struct PowerPoint {
    var kind: OverlayKind
    var variant: Int
    var point: CGPoint
}

enum PowerPoints {
    /// Every power point of every rule, for a portrait 3:4 frame (normalized, top-left origin).
    static let all: [PowerPoint] = {
        var out: [PowerPoint] = []
        let t: CGFloat = 1.0 / 3.0
        for p in [CGPoint(x: t, y: t), CGPoint(x: 1 - t, y: t), CGPoint(x: t, y: 1 - t), CGPoint(x: 1 - t, y: 1 - t)] {
            out.append(PowerPoint(kind: .thirds, variant: 0, point: p))
        }
        let g: CGFloat = 0.381966
        for p in [CGPoint(x: g, y: g), CGPoint(x: 1 - g, y: g), CGPoint(x: g, y: 1 - g), CGPoint(x: 1 - g, y: 1 - g)] {
            out.append(PowerPoint(kind: .phi, variant: 0, point: p))
        }
        for v in 0..<4 {
            out.append(PowerPoint(kind: .spiral, variant: v,
                                  point: CompositionOverlay.spiralEye(variant: v, portrait: true)))
        }
        // Golden triangles: feet of the perpendiculars, in real 3:4 geometry
        let W: CGFloat = 3, H: CGFloat = 4
        for v in 0..<2 {
            let flip = v == 1
            let a = flip ? CGPoint(x: W, y: 0) : CGPoint(x: 0, y: 0)
            let b = flip ? CGPoint(x: 0, y: H) : CGPoint(x: W, y: H)
            let cs = flip ? [CGPoint(x: 0, y: 0), CGPoint(x: W, y: H)] : [CGPoint(x: W, y: 0), CGPoint(x: 0, y: H)]
            for c in cs {
                let dx = b.x - a.x, dy = b.y - a.y
                let k = ((c.x - a.x) * dx + (c.y - a.y) * dy) / (dx * dx + dy * dy)
                out.append(PowerPoint(kind: .triangles, variant: v,
                                      point: CGPoint(x: (a.x + k * dx) / W, y: (a.y + k * dy) / H)))
            }
        }
        out.append(PowerPoint(kind: .center, variant: 0, point: CGPoint(x: 0.5, y: 0.5)))
        return out
    }()
}
