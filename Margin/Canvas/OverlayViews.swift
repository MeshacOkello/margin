import UIKit

/// Screen-sized view for ink that is not in a page bitmap yet: the stroke being drawn, strokes whose page is
/// still re-rendering, and ink being dragged by the lasso.
final class LiveInkView: UIView {
    struct Item { var page: Int; var stroke: Stroke }
    var live: Item? { didSet { refresh(oldValue, live) } }
    var predicted: [InkPoint] = []
    private var lastDrawn = CGRect.null
    var pending: [Item] = [] { didSet { setNeedsDisplay() } }
    var floating: [Item] = [] { didSet { setNeedsDisplay() } }
    var floatTransform = CGAffineTransform.identity { didSet { if !floating.isEmpty { setNeedsDisplay() } } }
    /// page space -> this view
    var transformForPage: (Int) -> CGAffineTransform = { _ in .identity }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh(_ old: Item?, _ new: Item?) {
        var r = lastDrawn
        if let new {
            var s = new.stroke
            s.points += predicted
            lastDrawn = s.bounds.applying(transformForPage(new.page)).insetBy(dx: -4, dy: -4)
            r = r.union(lastDrawn)
        } else { lastDrawn = .null }
        if !r.isNull { setNeedsDisplay(r) }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        for i in pending { paint(i, ctx) }
        for i in floating { paint(Item(page: i.page, stroke: i.stroke.transformed(floatTransform)), ctx) }
        if var l = live { l.stroke.points += predicted; paint(l, ctx) }
    }
    private func paint(_ i: Item, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.concatenate(transformForPage(i.page))
        InkDrawing.draw(i.stroke, in: ctx)
        ctx.restoreGState()
    }
}

/// Lasso outlines. Stored in page space and re-projected on every scroll and zoom, so dashes stay the same size
/// on screen while the outline stays glued to the page.
final class SelectionOverlay: UIView {
    var transformForPage: (Int) -> CGAffineTransform = { _ in .identity }
    var drawing: Lasso? { didSet { sync() } }
    var selected: Lasso? { didSet { sync() } }
    var asked: [Lasso] = [] { didSet { sync() } }
    var flash: (page: Int, rects: [CGRect])? { didSet { sync() } }
    var dragTransform = CGAffineTransform.identity { didSet { sync() } }
    /// Bounds of selected ink, page space, when resize handles are showing.
    var resizeBox: CGRect? { didSet { sync() } }
    var eraser: CGPoint? { didSet { sync() } }
    var eraserRadius: CGFloat = 8

    private let drawingL = CAShapeLayer(), selectedL = CAShapeLayer(), askedL = CAShapeLayer(), boxL = CAShapeLayer(), eraserL = CAShapeLayer(), flashL = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let blue = UIColor.systemBlue
        for l in [flashL, askedL, drawingL, selectedL, boxL, eraserL] {
            l.actions = ["path": NSNull(), "fillColor": NSNull()]
            l.fillColor = nil
            l.lineWidth = 1.5
            l.lineJoin = .round
            layer.addSublayer(l)
        }
        for l in [drawingL, selectedL] { l.strokeColor = blue.cgColor; l.lineDashPattern = [6, 4] }
        askedL.strokeColor = Theme.accent.cgColor
        askedL.lineDashPattern = [6, 4]
        askedL.lineWidth = 2
        flashL.fillColor = UIColor.systemYellow.withAlphaComponent(0.35).cgColor
        flashL.strokeColor = UIColor.systemOrange.cgColor
        boxL.strokeColor = blue.cgColor
        boxL.fillColor = UIColor.white.cgColor
        eraserL.strokeColor = UIColor.gray.cgColor
        eraserL.fillColor = UIColor.white.withAlphaComponent(0.6).cgColor
        let march = CABasicAnimation(keyPath: "lineDashPhase")
        march.fromValue = 0; march.toValue = -10; march.duration = 0.8; march.repeatCount = .infinity
        if !UIAccessibility.isReduceMotionEnabled { selectedL.add(march, forKey: "march") }
    }
    required init?(coder: NSCoder) { fatalError() }

    func sync() {
        drawingL.path = drawing.map { l in
            let p = CGMutablePath(); p.addLines(between: l.points)
            var t = transformForPage(l.page)
            return p.copy(using: &t) ?? p
        }
        selectedL.path = selected.map { project($0.applying(dragTransform)) }
        let all = CGMutablePath()
        for l in asked { all.addPath(project(l)) }
        askedL.path = all
        if let f = flash {
            let p = CGMutablePath(), t = transformForPage(f.page)
            for r in f.rects { p.addRoundedRect(in: r.applying(t).insetBy(dx: -3, dy: -3), cornerWidth: 3, cornerHeight: 3) }
            flashL.path = p
        } else { flashL.path = nil }
        // The asked outline also carries the edit selection while both describe the same region.
        selectedL.isHidden = selected != nil && asked.contains(selected!) && dragTransform.isIdentity
        if let b = resizeBox, let s = selected {
            let r = b.applying(dragTransform).applying(transformForPage(s.page)).insetBy(dx: -6, dy: -6)
            let p = CGMutablePath()
            for c in Self.corners(r) { p.addEllipse(in: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)) }
            boxL.path = p
        } else { boxL.path = nil }
        eraserL.path = eraser.map { CGPath(ellipseIn: CGRect(x: $0.x - eraserRadius, y: $0.y - eraserRadius, width: eraserRadius * 2, height: eraserRadius * 2), transform: nil) }
    }
    private func project(_ l: Lasso) -> CGPath {
        var t = transformForPage(l.page)
        return l.path.copy(using: &t) ?? l.path
    }
    static func corners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }
}

enum Theme {
    static let accent = UIColor(red: 0.45, green: 0.25, blue: 0.85, alpha: 1)
    static let rail = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.12, alpha: 1) : UIColor(red: 0.96, green: 0.95, blue: 0.93, alpha: 1) }
    static let desk = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.08, alpha: 1) : UIColor(red: 0.90, green: 0.89, blue: 0.87, alpha: 1) }
}
