import UIKit

/// One PDF page. Its bounds ARE page space, so `touch.location(in: pageView)` is already a page coordinate at any zoom.
/// Shows a whole-page bitmap, plus a sharper patch for whatever is on screen when zoomed in.
final class PageView: UIView {
    let index: Int
    private let renderer: PageRenderer
    private let base = CALayer()
    private let patch = CALayer()
    private var baseScale: CGFloat = 0
    private var basePDF: CGImage?
    private var patchPDF: (rect: CGRect, scale: CGFloat, image: CGImage)?
    private var baseJob = 0, patchJob = 0

    init(index: Int, renderer: PageRenderer) {
        self.index = index
        self.renderer = renderer
        super.init(frame: CGRect(origin: .zero, size: renderer.pageSize(index)))
        backgroundColor = .white
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = bounds.width / 200
        layer.shadowOffset = .zero
        layer.shadowPath = CGPath(rect: bounds, transform: nil)
        for l in [base, patch] {
            l.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
            layer.addSublayer(l)
        }
        base.frame = bounds
        patch.isHidden = true
        isAccessibilityElement = true
        accessibilityLabel = "Page \(index + 1)"
        accessibilityIdentifier = "page-\(index + 1)"
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Redraw the page bitmap. `done` runs once these strokes are on screen.
    func renderBase(strokes: [[Stroke]], scale: CGFloat, done: (() -> Void)? = nil) {
        let k = snapped(scale)
        baseJob += 1
        let job = baseJob, rect = bounds, i = index, r = renderer
        let cached = k == baseScale ? basePDF : nil
        r.queue.async { [weak self] in
            let pdf = cached ?? r.render(page: i, layers: [], rect: rect, scale: k)
            let img = r.render(page: i, layers: strokes, rect: rect, scale: k, cachedPDF: pdf)
            DispatchQueue.main.async {
                guard let self else { return }
                if job == self.baseJob {
                    self.baseScale = k
                    self.basePDF = pdf
                    self.base.contents = img
                }
                done?()
            }
        }
    }
    var hasBase: Bool { base.contents != nil }
    func needsBase(scale: CGFloat) -> Bool { !hasBase || snapped(scale) != baseScale }
    private func snapped(_ s: CGFloat) -> CGFloat { ceil(bounds.width * s) / bounds.width }

    func renderPatch(strokes: [[Stroke]], visible: CGRect, scale: CGFloat, done: (() -> Void)? = nil) {
        let want = visible.intersection(bounds)
        guard scale > baseScale * 1.05, !want.isEmpty else { clearPatch(); done?(); return }
        // Align to whole device pixels so nothing is resampled.
        let x0 = floor(want.minX * scale) / scale, y0 = floor(want.minY * scale) / scale
        let x1 = ceil(want.maxX * scale) / scale, y1 = ceil(want.maxY * scale) / scale
        let rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        patchJob += 1
        let job = patchJob, i = index, r = renderer
        let cached = patchPDF.flatMap { $0.rect == rect && $0.scale == scale ? $0.image : nil }
        r.queue.async { [weak self] in
            let pdf = cached ?? r.render(page: i, layers: [], rect: rect, scale: scale)
            let img = r.render(page: i, layers: strokes, rect: rect, scale: scale, cachedPDF: pdf)
            DispatchQueue.main.async {
                guard let self else { return }
                if job == self.patchJob, let pdf {
                    self.patchPDF = (rect, scale, pdf)
                    self.patch.frame = rect
                    self.patch.contents = img
                    self.patch.isHidden = false
                }
                done?()
            }
        }
    }
    func clearPatch() { patchJob += 1; patch.isHidden = true; patch.contents = nil; patchPDF = nil }

    func purge() { baseJob += 1; base.contents = nil; basePDF = nil; baseScale = 0; clearPatch() }
}
