import Combine
import UIKit

/// Scrolling, zooming stack of pages plus all touch handling.
/// Every touch is converted to page space on arrival and stays there.
final class CanvasView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    let model: EditorModel
    let scroll = UIScrollView()
    private let content = UIView()
    private(set) var pages: [PageView] = []
    private let live = LiveInkView()
    private let overlay = SelectionOverlay()
    private let bar = SelectionBar()
    private let ink = InkGesture(target: nil, action: nil)
    private let tap = UITapGestureRecognizer()
    private var bag = Set<AnyCancellable>()
    private var doc: NoteDocument { model.document }

    private enum Drag { case none, draw(Int), erase, lasso(Int), move, resize(anchor: CGPoint, start: CGPoint) }
    private var drag = Drag.none
    private var dragStart = CGPoint.zero
    private var erased = false
    private var wasFit = true
    private var didInitialLayout = false
    private var lastSize = CGSize.zero
    private var markers: [UUID: UIButton] = [:]
    private var flashEnd: DispatchWorkItem?
    private var covered: CGFloat = 0 // how much of the bottom the keyboard hides

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = Theme.desk
        clipsToBounds = true
        scroll.delegate = self
        scroll.bouncesZoom = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delaysContentTouches = false
        scroll.scrollsToTop = false
        addSubview(scroll)
        scroll.addSubview(content)
        buildPages()
        addSubview(live)
        addSubview(overlay)
        addSubview(bar)
        live.transformForPage = { [unowned self] in self.pageTransform($0) }
        overlay.transformForPage = live.transformForPage

        ink.addTarget(self, action: #selector(inkChanged))
        ink.delegate = self
        ink.onPencilSeen = { [weak self] in if self?.model.fingerDraws == true { self?.model.fingerDraws = false } }
        scroll.addGestureRecognizer(ink)
        tap.addTarget(self, action: #selector(tapped))
        tap.delegate = self
        scroll.addGestureRecognizer(tap)
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)

        bar.attach(model)
        bind()
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
            .sink { [weak self] in self?.keyboardMoved($0) }.store(in: &bag)
        applyTool()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Pages and geometry

    private func buildPages() {
        let r = doc.renderer
        let w = (0..<r.pageCount).map { r.pageSize($0).width }.max() ?? 612
        let gap = w / 90
        var y = gap
        for i in 0..<r.pageCount {
            let p = PageView(index: i, renderer: r)
            p.frame.origin = CGPoint(x: (w - p.bounds.width) / 2, y: y)
            y += p.bounds.height + gap
            content.addSubview(p)
            pages.append(p)
        }
        content.frame = CGRect(x: 0, y: 0, width: w, height: y)
        scroll.contentSize = content.bounds.size
    }

    /// page space -> canvas (screen) space
    func pageTransform(_ i: Int) -> CGAffineTransform {
        let o = pages[i].convert(CGPoint.zero, to: self), z = scroll.zoomScale
        return CGAffineTransform(a: z, b: 0, c: 0, d: z, tx: o.x, ty: o.y)
    }
    private var pixelScale: CGFloat { window?.screen.scale ?? traitCollection.displayScale }
    private var fitScale: CGFloat { max(0.05, (bounds.width - 24) / max(1, content.bounds.width)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize, bounds.width > 10 else { return }
        let center = scroll.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.minY), to: content)
        lastSize = bounds.size
        scroll.frame = bounds
        live.frame = bounds
        overlay.frame = bounds
        scroll.minimumZoomScale = fitScale * 0.5
        scroll.maximumZoomScale = fitScale * 12
        if !didInitialLayout || wasFit { scroll.zoomScale = fitScale }
        if !didInitialLayout {
            didInitialLayout = true
            center_()
            go(toPage: model.currentPage, animated: false)
        } else {
            center_()
            scroll.contentOffset.y = clampY(center.y * scroll.zoomScale)
            revealAsked(animated: false, zoomOut: true)
        }
        settle()
    }
    private func keyboardMoved(_ n: Notification) {
        guard let window, let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let floating = end.width < window.screen.bounds.width * 0.8
        let overlap = model.ask == nil || floating ? 0 : max(0, bounds.maxY - convert(end, from: window.screen.coordinateSpace).minY)
        guard abs(overlap - covered) > 1 else { return }
        covered = min(overlap, bounds.height * 0.7)
        center_()
        if covered == 0 { scroll.contentOffset.y = clampY(scroll.contentOffset.y) }
        revealAsked(animated: true)
    }
    private func center_() {
        let z = content.frame.size
        scroll.contentInset = UIEdgeInsets(top: max(0, (bounds.height - z.height) / 2), left: max(0, (bounds.width - z.width) / 2), bottom: 40 + covered, right: max(0, (bounds.width - z.width) / 2))
        if z.width < bounds.width { scroll.contentOffset.x = -(bounds.width - z.width) / 2 }
    }
    private func clampY(_ y: CGFloat) -> CGFloat {
        max(-scroll.contentInset.top, min(y, max(-scroll.contentInset.top, content.frame.height - bounds.height + scroll.contentInset.bottom)))
    }
    func go(toPage i: Int, animated: Bool) {
        guard pages.indices.contains(i) else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: clampY(pages[i].frame.minY * scroll.zoomScale - 10)), animated: animated)
        if !animated { settle() }
    }
    /// Keep the circled region on screen when the answer panel opens or the layout changes.
    func revealAsked(animated: Bool, zoomOut: Bool = false) {
        guard let l = model.ask?.lassos.last else { return }
        var safe = bounds.insetBy(dx: 8, dy: 8)
        safe.size.height -= covered
        var box = l.path.boundingBoxOfPath.applying(pageTransform(l.page)).insetBy(dx: -20, dy: -20)
        let k = min(safe.width / box.width, safe.height / box.height)
        if zoomOut, k < 1 {
            setZoom(max(scroll.minimumZoomScale, scroll.zoomScale * k))
            box = l.path.boundingBoxOfPath.applying(pageTransform(l.page)).insetBy(dx: -20, dy: -20)
        }
        var dx: CGFloat = 0, dy: CGFloat = 0
        if box.width > safe.width || box.minX < safe.minX { dx = box.minX - safe.minX } else if box.maxX > safe.maxX { dx = box.maxX - safe.maxX }
        if box.height > safe.height || box.minY < safe.minY { dy = box.minY - safe.minY } else if box.maxY > safe.maxY { dy = box.maxY - safe.maxY }
        guard dx != 0 || dy != 0 else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x + dx, y: clampY(scroll.contentOffset.y + dy)), animated: animated)
    }

    // MARK: Rendering

    private func visible(_ i: Int) -> CGRect { pages[i].convert(bounds, from: self).intersection(pages[i].bounds) }
    private var excluded: Set<UUID> = []
    private func strokes(_ i: Int) -> [[Stroke]] { doc.visibleStrokes(page: i, excluding: excluded) }
    private var visiblePages: [Int] { pages.indices.filter { !visible($0).isEmpty } }

    /// After movement stops: make sure nearby pages have bitmaps and what's on screen is sharp.
    private func settle() {
        guard didInitialLayout else { return }
        let vis = visiblePages
        guard let lo = vis.first, let hi = vis.last else { return }
        let base = fitScale * pixelScale
        for i in pages.indices {
            if i >= lo - 1, i <= hi + 1 {
                if pages[i].needsBase(scale: base) { pages[i].renderBase(strokes: strokes(i), scale: base) }
            } else if i < lo - 3 || i > hi + 3 { pages[i].purge() }
            if vis.contains(i) { pages[i].renderPatch(strokes: strokes(i), visible: visible(i), scale: scroll.zoomScale * pixelScale) }
            else { pages[i].clearPatch() }
        }
        if let cur = vis.max(by: { visible($0).height < visible($1).height }), cur != model.currentPage {
            model.currentPage = cur
            doc.lastPage = cur
        }
    }

    private func redraw(_ which: Set<Int>?, done: (() -> Void)? = nil) {
        let vis = visiblePages, group = DispatchGroup()
        for i in pages.indices where which?.contains(i) ?? true {
            guard pages[i].hasBase || vis.contains(i) else { continue }
            group.enter()
            pages[i].renderBase(strokes: strokes(i), scale: fitScale * pixelScale) { group.leave() }
            if vis.contains(i) {
                group.enter()
                pages[i].renderPatch(strokes: strokes(i), visible: visible(i), scale: scroll.zoomScale * pixelScale) { group.leave() }
            }
        }
        if let done { group.notify(queue: .main, execute: done) }
    }

    private func reproject() {
        overlay.sync()
        placeMarkers()
        if !live.pending.isEmpty || !live.floating.isEmpty || live.live != nil { live.setNeedsDisplay() }
        placeBar()
    }

    // MARK: Model binding

    private func bind() {
        doc.inkChanged.sink { [weak self] pages in
            guard let self else { return }
            let showing = Set(self.live.pending.map(\.stroke.id))
            self.redraw(pages) { self.live.pending.removeAll { showing.contains($0.stroke.id) } }
            self.reconcile()
        }.store(in: &bag)
        model.askChanged.receive(on: RunLoop.main).sink { [weak self] in self?.syncSelection() }.store(in: &bag)
        model.$jump.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] j in self?.show(j) }.store(in: &bag)
        Publishers.Merge3(doc.study.$threads.map { _ in () }, model.$showMarkers.map { _ in () }, model.$ask.map { _ in () })
            .receive(on: RunLoop.main).sink { [weak self] in self?.syncMarkers() }.store(in: &bag)
        model.$tool.receive(on: RunLoop.main).sink { [weak self] _ in self?.applyTool() }.store(in: &bag)
        model.$fingerDraws.receive(on: RunLoop.main).sink { [weak self] _ in self?.applyTool() }.store(in: &bag)
        Publishers.MergeMany(model.$selection.map { _ in () }.eraseToAnyPublisher(), model.$ask.map { _ in () }.eraseToAnyPublisher(),
                             model.$barVisible.map { _ in () }.eraseToAnyPublisher(), model.$resizing.map { _ in () }.eraseToAnyPublisher(),
                             model.$pasteSpot.map { _ in () }.eraseToAnyPublisher())
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.syncSelection() }.store(in: &bag)
    }

    // MARK: Saved answers

    /// Small pins beside regions that have a saved answer. They are views above the page, never page content,
    /// so they are not in the ink, the export, or what Ask AI sees.
    private func syncMarkers() {
        let threads = model.showMarkers ? doc.study.threads : []
        for (id, b) in markers where !threads.contains(where: { $0.id == id }) { b.removeFromSuperview(); markers[id] = nil }
        for t in threads where markers[t.id] == nil {
            var c = UIButton.Configuration.filled()
            c.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            c.baseBackgroundColor = Theme.accent
            c.cornerStyle = .capsule
            c.contentInsets = .zero
            let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                guard let self, let t = self.doc.study.threads.first(where: { $0.id == t.id }) else { return }
                self.model.openThread(t)
            })
            b.accessibilityLabel = "Saved answer: \(t.title)"
            b.accessibilityIdentifier = "marker"
            insertSubview(b, belowSubview: bar)
            markers[t.id] = b
        }
        placeMarkers()
    }
    private func placeMarkers() {
        var taken: [CGPoint] = []
        for t in doc.study.threads {
            guard let b = markers[t.id] else { continue }
            let l = t.regions[0].lasso
            guard pages.indices.contains(l.page) else { b.isHidden = true; continue }
            let r = l.path.boundingBoxOfPath.applying(pageTransform(l.page))
            var p = CGPoint(x: r.maxX + 4, y: r.minY - 4)
            while taken.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 22 }) { p.x += 27 }
            taken.append(p)
            b.isHidden = !bounds.insetBy(dx: -30, dy: -30).contains(p)
            b.alpha = model.ask?.id == t.id ? 1 : 0.8
            b.bounds = CGRect(x: 0, y: 0, width: 25, height: 25)
            b.center = p
        }
    }

    /// Scroll (and zoom out if needed) so these page rects are visible, and flash them.
    private func show(_ j: EditorModel.Jump) {
        guard didInitialLayout, pages.indices.contains(j.page) else { return }
        let box = j.rects.reduce(CGRect.null) { $0.union($1) }
        if box.isNull { go(toPage: j.page, animated: false) } else {
            let k = min((bounds.width - 60) / max(1, box.width), (bounds.height - covered - 60) / max(1, box.height))
            if scroll.zoomScale > k { setZoom(max(scroll.minimumZoomScale, k)) }
            let c = pages[j.page].convert(CGPoint(x: box.midX, y: box.midY), to: content), z = scroll.zoomScale, w = content.frame.width
            let x = w < bounds.width ? -(bounds.width - w) / 2 : max(0, min(c.x * z - bounds.width / 2, w - bounds.width))
            scroll.contentOffset = CGPoint(x: x, y: clampY(c.y * z - (bounds.height - covered) / 2))
            settle()
        }
        overlay.flash = (j.page, j.rects)
        reproject()
        flashEnd?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.overlay.flash = nil }
        flashEnd = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: w)
    }

    /// Undo or layer changes can remove selected strokes; drop ids that no longer exist.
    private func reconcile() {
        guard let s = model.selection else { return }
        let alive = s.strokes.intersection(doc.activeStrokes(page: s.lasso.page).map(\.id))
        if alive != s.strokes { model.selection?.strokes = alive }
    }

    private func syncSelection() {
        if case .none = drag {
            overlay.selected = model.selection?.lasso
            overlay.asked = model.ask?.lassos ?? []
            overlay.resizeBox = model.resizing ? inkBounds : nil
        }
        bar.update()
        placeBar()
    }
    private var inkBounds: CGRect? {
        let b = model.selectedStrokes.reduce(CGRect.null) { $0.union($1.bounds) }
        return b.isNull ? nil : b
    }

    private func placeBar() {
        let anchor: CGRect
        if let s = model.selection { anchor = s.lasso.path.boundingBoxOfPath.applying(pageTransform(s.lasso.page)) }
        else if let p = model.pasteSpot { anchor = CGRect(origin: p.point.applying(pageTransform(p.page)), size: .zero) }
        else { bar.isHidden = true; return }
        var dragging = false
        if case .none = drag {} else { dragging = true }
        bar.isHidden = !model.barVisible || dragging || scroll.isZooming
        guard !bar.isHidden else { return }
        let fit = bar.fittedSize(maxWidth: bounds.width - 16)
        var y = anchor.minY - fit.height - 12
        if y < 8 { y = anchor.maxY + 12 }
        if y + fit.height > bounds.height - 8 { y = max(8, min(anchor.midY, bounds.height - fit.height - 8)) }
        let x = max(8, min(anchor.midX - fit.width / 2, bounds.width - fit.width - 8))
        bar.frame = CGRect(x: x, y: y, width: fit.width, height: fit.height).integral
    }

    // MARK: Tools

    private func applyTool() {
        let hand = model.tool == .hand
        ink.isEnabled = !hand
        ink.fingerDraws = model.fingerDraws
        scroll.panGestureRecognizer.minimumNumberOfTouches = hand || !model.fingerDraws ? 1 : 2
        var kinds: [NSNumber] = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirect.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        if hand { kinds.append(NSNumber(value: UITouch.TouchType.pencil.rawValue)) }
        scroll.panGestureRecognizer.allowedTouchTypes = kinds
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive t: UITouch) -> Bool {
        // With finger drawing on, taps are handled by the ink gesture itself.
        g !== tap || (model.tool == .hand || !model.fingerDraws) && t.type != .pencil
    }

    private func page(at p: CGPoint) -> Int? {
        pages.first { $0.convert($0.bounds, to: self).contains(p) }?.index
    }

    private func point(_ t: UITouch, page i: Int) -> InkPoint {
        let p = t.preciseLocation(in: pages[i]), b = pages[i].bounds
        let w: CGFloat = t.type == .pencil && t.maximumPossibleForce > 0 ? 0.45 + 1.1 * pow(min(1, t.force / t.maximumPossibleForce * 1.6), 0.8) : 1
        return InkPoint(x: min(max(p.x, b.minX), b.maxX), y: min(max(p.y, b.minY), b.maxY), w: w)
    }

    @objc private func inkChanged() {
        switch ink.state {
        case .began: begin()
        case .changed: move()
        case .ended: move(); finish()
        case .cancelled: abort()
        default: break
        }
    }

    private func begin() {
        guard let t = ink.touch else { return }
        let here = t.preciseLocation(in: self)
        dragStart = here
        let hit = page(at: here)
        switch model.tool {
        case .pen, .highlighter:
            guard let i = hit, doc.layers[doc.activeIndex].visible else { return }
            let kind: InkKind = model.tool == .pen ? .pen : .highlighter
            drag = .draw(i)
            live.live = .init(page: i, stroke: Stroke(kind: kind, color: kind == .pen ? model.penColor : model.markColor, width: model.width(kind, page: i), points: [point(t, page: i)]))
        case .eraser:
            drag = .erase
            erased = false
            erase(t)
        case .lasso:
            model.pasteSpot = nil
            if let s = model.selection {
                let T = pageTransform(s.lasso.page), local = here.applying(T.inverted())
                if model.resizing, let b = inkBounds {
                    let cs = SelectionOverlay.corners(b), screen = SelectionOverlay.corners(b.applying(T).insetBy(dx: -6, dy: -6))
                    if let k = screen.firstIndex(where: { hypot($0.x - here.x, $0.y - here.y) < 24 }) {
                        drag = .resize(anchor: cs[(k + 2) % 4], start: local)
                        lift()
                        return
                    }
                }
                if s.lasso.path.contains(local, using: .winding) {
                    drag = .move
                    return
                }
            }
            guard let i = hit else { model.clearSelection(); return }
            model.resizing = false
            drag = .lasso(i)
            overlay.drawing = Lasso(page: i, points: [point(t, page: i).cg])
            bar.isHidden = true
        case .hand: break
        }
    }

    /// Take the selected ink out of the page bitmap and float it in the live view.
    private func lift() {
        guard let s = model.selection, !s.strokes.isEmpty, live.floating.isEmpty else { return }
        live.floatTransform = .identity
        live.floating = model.selectedStrokes.map { .init(page: s.lasso.page, stroke: $0) }
        excluded = s.strokes
        redraw([s.lasso.page])
        bar.isHidden = true
    }

    private func move() {
        guard let t = ink.touch else { return }
        let here = t.preciseLocation(in: self)
        switch drag {
        case .draw(let i):
            guard var item = live.live else { return }
            item.stroke.points.append(contentsOf: fresh(ink.coalesced, i, after: item.stroke.points.last))
            live.predicted = ink.predicted.map { point($0, page: i) } // display only, never stored
            live.live = item
        case .erase: erase(t)
        case .lasso(let i):
            guard var l = overlay.drawing else { return }
            if model.lassoRectangle, let a = l.points.first {
                let p = point(t, page: i).cg
                l.points = [a, CGPoint(x: p.x, y: a.y), p, CGPoint(x: a.x, y: p.y), a]
            } else {
                for c in ink.coalesced {
                    let p = point(c, page: i).cg
                    if let q = l.points.last, hypot(p.x - q.x, p.y - q.y) * scroll.zoomScale < 1 { continue }
                    l.points.append(p)
                }
            }
            overlay.drawing = l
        case .move:
            guard let s = model.selection, !s.strokes.isEmpty else { return }
            if live.floating.isEmpty, hypot(here.x - dragStart.x, here.y - dragStart.y) < 6 { return }
            lift()
            let z = scroll.zoomScale
            setDrag(CGAffineTransform(translationX: (here.x - dragStart.x) / z, y: (here.y - dragStart.y) / z))
        case .resize(let a, let st):
            guard let s = model.selection else { return }
            let p = here.applying(pageTransform(s.lasso.page).inverted())
            let k = max(0.1, hypot(p.x - a.x, p.y - a.y) / max(1, hypot(st.x - a.x, st.y - a.y)))
            setDrag(CGAffineTransform(translationX: a.x, y: a.y).scaledBy(x: k, y: k).translatedBy(x: -a.x, y: -a.y))
        case .none: break
        }
    }
    private func setDrag(_ t: CGAffineTransform) { live.floatTransform = t; overlay.dragTransform = t }

    private func fresh(_ ts: [UITouch], _ i: Int, after last: InkPoint?) -> [InkPoint] {
        var out: [InkPoint] = [], prev = last
        let eps = 0.4 / scroll.zoomScale
        for t in ts {
            let p = point(t, page: i)
            if let q = prev, hypot(p.x - q.x, p.y - q.y) < eps { continue }
            out.append(p)
            prev = p
        }
        return out
    }

    private func finish() {
        let was = drag
        drag = .none
        switch was {
        case .draw(let i):
            guard let item = live.live else { return }
            live.live = nil
            live.predicted = []
            live.pending.append(item)
            doc.add(item.stroke, page: i)
        case .erase:
            overlay.eraser = nil
            if !erased { break }
        case .lasso(let i):
            let l = overlay.drawing
            overlay.drawing = nil
            guard let l else { return }
            let box = l.path.boundingBoxOfPath
            if l.points.count < 4 || max(box.width, box.height) * scroll.zoomScale < 10 || box.width * box.height == 0 {
                tappedOutside(page: i, point: l.points[0])
            } else { model.select(l) }
        case .move, .resize:
            let t = overlay.dragTransform
            overlay.dragTransform = .identity
            if live.floating.isEmpty { // a tap inside the selection
                model.barVisible.toggle()
                break
            }
            let moved = live.floating.map { LiveInkView.Item(page: $0.page, stroke: $0.stroke.transformed(t)) }
            live.pending.append(contentsOf: moved)
            live.floating = []
            excluded = []
            model.transformSelection(t)
            model.barVisible = true
        case .none: break
        }
        syncSelection()
    }

    private func abort() {
        let was = drag
        drag = .none
        live.live = nil
        live.predicted = []
        overlay.drawing = nil
        overlay.eraser = nil
        overlay.dragTransform = .identity
        if !live.floating.isEmpty {
            live.floating = []
            excluded = []
            redraw(model.selection.map { [$0.lasso.page] })
        }
        if case .lasso = was { syncSelection() }
        syncSelection()
    }

    private func erase(_ t: UITouch) {
        let here = t.preciseLocation(in: self)
        overlay.eraserRadius = model.eraserWidth
        overlay.eraser = here
        guard let i = page(at: here) else { return }
        let radius = model.eraserWidth / scroll.zoomScale
        let path = ink.coalesced.map { point($0, page: i).cg }
        let doomed = Set(doc.activeStrokes(page: i).filter { s in path.contains { s.hit($0, radius: radius) } }.map(\.id))
        guard !doomed.isEmpty else { return }
        if !erased { doc.checkpoint(); erased = true }
        let L = doc.activeIndex
        doc.amend(pages: [i]) { $0[L].pages[i]?.removeAll { doomed.contains($0.id) } }
    }

    private func tappedOutside(page i: Int, point p: CGPoint) {
        let had = model.selection != nil
        model.clearSelection()
        if !had, !EditorModel.clipboard.isEmpty {
            model.pasteSpot = (i, p)
            model.barVisible = true
        }
    }

    @objc private func tapped() {
        guard model.tool == .lasso else { return }
        let here = tap.location(in: self)
        if let s = model.selection, s.lasso.path.contains(here.applying(pageTransform(s.lasso.page).inverted()), using: .winding) {
            model.barVisible.toggle()
        } else if let i = page(at: here) {
            tappedOutside(page: i, point: here.applying(pageTransform(i).inverted()))
        }
    }

    // MARK: Pencil hardware

    func pencilInteractionDidTap(_ i: UIPencilInteraction) {
        switch UIPencilInteraction.preferredTapAction {
        case .switchPrevious: model.tool = model.lastTool
        case .ignore: break
        default: model.tool = model.tool == .eraser ? model.lastTool : .eraser
        }
    }
    @available(iOS 17.5, *)
    func pencilInteraction(_ i: UIPencilInteraction, didReceiveSqueeze s: UIPencilInteraction.Squeeze) {
        if s.phase == .ended { model.tool = model.tool == .lasso ? model.lastTool : .lasso }
    }
    @available(iOS 17.5, *)
    func pencilInteraction(_ i: UIPencilInteraction, didReceiveTap t: UIPencilInteraction.Tap) { pencilInteractionDidTap(i) }

    // MARK: Scrolling

    func viewForZooming(in s: UIScrollView) -> UIView? { content }
    func scrollViewDidScroll(_ s: UIScrollView) { reproject() }
    func scrollViewDidZoom(_ s: UIScrollView) { center_(); reproject() }
    func scrollViewDidEndZooming(_ s: UIScrollView, with v: UIView?, atScale k: CGFloat) {
        wasFit = abs(k - fitScale) < fitScale * 0.03
        settle()
        placeBar()
    }
    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate d: Bool) { if !d { settle() } }
    func scrollViewDidEndDecelerating(_ s: UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ s: UIScrollView) { settle() }

    func zoom(by f: CGFloat) {
        let k = max(scroll.minimumZoomScale, min(scroll.maximumZoomScale, scroll.zoomScale * f))
        setZoom(k)
    }
    func zoomToFit() { setZoom(fitScale) }
    func setZoom(_ k: CGFloat) {
        let mid = content.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self)
        scroll.zoomScale = k
        wasFit = abs(k - fitScale) < fitScale * 0.03
        center_()
        let z = content.frame.size
        let x = z.width < bounds.width ? -(bounds.width - z.width) / 2 : max(0, min(mid.x * k - bounds.width / 2, z.width - bounds.width))
        scroll.contentOffset = CGPoint(x: x, y: clampY(mid.y * k - bounds.height / 2))
        settle()
        reproject()
    }
}
