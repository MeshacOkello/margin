import UIKit

/// Everything here lives in PAGE SPACE: the PDF page's own points (crop box, rotation applied),
/// origin top-left. Nothing in the model knows about zoom, scroll position or screen scale.

struct InkColor: Codable, Hashable {
    var r: Double, g: Double, b: Double
    var ui: UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }
    static func hex(_ v: UInt32) -> InkColor {
        InkColor(r: Double((v >> 16) & 255) / 255, g: Double((v >> 8) & 255) / 255, b: Double(v & 255) / 255)
    }
}

enum InkKind: String, Codable { case pen, highlighter }

struct InkPoint: Codable, Hashable {
    var x: CGFloat, y: CGFloat
    /// Width multiplier from Pencil pressure. 1 for finger / mouse.
    var w: CGFloat = 1
    var cg: CGPoint { CGPoint(x: x, y: y) }
}

struct Stroke: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: InkKind
    var color: InkColor
    var width: CGFloat
    var points: [InkPoint]

    var bounds: CGRect {
        guard let f = points.first else { return .null }
        var r = CGRect(origin: f.cg, size: .zero)
        for p in points { r = r.union(CGRect(origin: p.cg, size: .zero)) }
        let maxW = width * (points.map(\.w).max() ?? 1)
        return r.insetBy(dx: -maxW / 2 - 0.5, dy: -maxW / 2 - 0.5)
    }

    func transformed(_ t: CGAffineTransform) -> Stroke {
        var s = self
        s.points = points.map { let p = $0.cg.applying(t); return InkPoint(x: p.x, y: p.y, w: $0.w) }
        s.width = width * sqrt(abs(t.a * t.d - t.b * t.c))
        return s
    }

    /// Does this stroke come within `radius` of `p`?
    func hit(_ p: CGPoint, radius: CGFloat) -> Bool {
        guard bounds.insetBy(dx: -radius, dy: -radius).contains(p) else { return false }
        let reach = radius + width / 2
        if points.count == 1 { return hypot(points[0].x - p.x, points[0].y - p.y) <= reach }
        for (a, b) in zip(points, points.dropFirst()) where segDistance(p, a.cg, b.cg) <= reach { return true }
        return false
    }

    /// A lasso catches a stroke when it touches any part of it (what Noteful was observed to do).
    func touches(_ path: CGPath) -> Bool {
        guard path.boundingBoxOfPath.intersects(bounds) else { return false }
        if points.contains(where: { path.contains($0.cg, using: .winding) }) { return true }
        for (a, b) in zip(points, points.dropFirst()) {
            let n = Int(hypot(b.x - a.x, b.y - a.y) / 2)
            if n < 2 { continue }
            for i in 1..<n {
                let t = CGFloat(i) / CGFloat(n)
                if path.contains(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), using: .winding) { return true }
            }
        }
        return false
    }
}

func segDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
    let t = l == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l))
    return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
}

struct InkLayer: Codable, Identifiable {
    var id = UUID()
    var name: String
    var visible = true
    /// page index -> strokes, bottom to top
    var pages: [Int: [Stroke]] = [:]
}

/// A closed lasso outline on one page, in page space.
struct Lasso: Hashable, Codable {
    var page: Int
    var points: [CGPoint]
    var path: CGPath {
        let p = CGMutablePath()
        guard points.count > 2 else { return p }
        p.addLines(between: points)
        p.closeSubpath()
        return p
    }
    func offset(_ d: CGSize) -> Lasso { applying(CGAffineTransform(translationX: d.width, y: d.height)) }
    func applying(_ t: CGAffineTransform) -> Lasso { Lasso(page: page, points: points.map { $0.applying(t) }) }
}
