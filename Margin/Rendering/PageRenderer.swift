import PDFKit
import UIKit

/// The single place pixels are made. The screen and the AI capture both come through here, so what is
/// sent is, by construction, what is shown.
///
/// Confined to `queue`: PDFKit drawing is not safe to run concurrently on one document.
final class PageRenderer {
    let pdf: PDFDocument
    let queue = DispatchQueue(label: "margin.render", qos: .userInitiated)
    private let sizes: [CGSize]

    init?(url: URL) {
        guard let d = PDFDocument(url: url), d.pageCount > 0, !d.isLocked else { return nil }
        pdf = d
        sizes = (0..<d.pageCount).map { i in
            guard let p = d.page(at: i) else { return CGSize(width: 612, height: 792) }
            let b = p.bounds(for: .cropBox)
            return p.rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
        }
    }

    var pageCount: Int { sizes.count }
    func pageSize(_ i: Int) -> CGSize { sizes[i] }

    /// Renders `rect` (page space) at `scale` pixels per page point.
    /// Must be called on `queue`.
    func render(page: Int, layers: [[Stroke]], rect: CGRect, scale: CGFloat, clip: CGPath? = nil,
                cachedPDF: CGImage? = nil) -> CGImage? {
        guard let ctx = Self.context(rect: rect, scale: scale) else { return nil }
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(rect.insetBy(dx: -2, dy: -2))
        if let clip {
            ctx.addPath(clip)
            ctx.clip(using: .winding)
        }
        if let cachedPDF {
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cachedPDF, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        } else {
            drawPDF(page: page, in: ctx)
        }
        for strokes in layers { for s in strokes where s.bounds.intersects(rect) { InkDrawing.draw(s, in: ctx) } }
        return ctx.makeImage()
    }

    /// Context whose user space is page space (top-left origin, y down), showing exactly `rect`.
    static func context(rect: CGRect, scale: CGFloat) -> CGContext? {
        let w = Int(ceil(rect.width * scale)), h = Int(ceil(rect.height * scale))
        guard w > 0, h > 0, w * h < 80_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        return ctx
    }

    func drawPDF(page i: Int, in ctx: CGContext) {
        guard let p = pdf.page(at: i) else { return }
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: sizes[i]))
        ctx.translateBy(x: 0, y: sizes[i].height)
        ctx.scaleBy(x: 1, y: -1)
        p.draw(with: .cropBox, to: ctx) // PDFKit, not CGPDF: also draws annotations already in the file
        ctx.restoreGState()
    }
}

enum InkDrawing {
    /// `ctx` user space must be page space.
    static func draw(_ s: Stroke, in ctx: CGContext) {
        guard let first = s.points.first else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch s.kind {
        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(s.color.ui.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(s.width)
            ctx.setLineCap(.butt)
            ctx.addPath(centerline(s.points))
            ctx.strokePath()
        case .pen:
            ctx.setFillColor(s.color.ui.cgColor)
            ctx.setStrokeColor(s.color.ui.cgColor)
            if s.points.count < 3 || s.points.allSatisfy({ abs($0.w - first.w) < 0.02 }) {
                if s.points.count == 1 {
                    let d = s.width * first.w
                    ctx.fillEllipse(in: CGRect(x: first.x - d / 2, y: first.y - d / 2, width: d, height: d))
                } else {
                    ctx.setLineWidth(s.width * first.w)
                    ctx.addPath(centerline(s.points))
                    ctx.strokePath()
                }
                return
            }
            // Variable width: one short round-capped quad per point, joined at segment midpoints.
            let p = s.points
            for i in 1..<p.count {
                let a = i == 1 ? p[0].cg : mid(p[i - 2].cg, p[i - 1].cg)
                let b = i == p.count - 1 ? p[i].cg : mid(p[i - 1].cg, p[i].cg)
                ctx.setLineWidth(max(0.1, s.width * (p[i - 1].w + p[i].w) / 2))
                ctx.move(to: a)
                ctx.addQuadCurve(to: b, control: p[i - 1].cg)
                ctx.strokePath()
            }
        }
    }

    static func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

    static func centerline(_ p: [InkPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let f = p.first else { return path }
        path.move(to: f.cg)
        if p.count == 1 { path.addLine(to: CGPoint(x: f.x + 0.01, y: f.y)) }
        for i in 1..<max(1, p.count) {
            if i < p.count - 1 { path.addQuadCurve(to: mid(p[i].cg, p[i + 1].cg), control: p[i].cg) }
            else { path.addLine(to: p[i].cg) }
        }
        return path
    }
}
