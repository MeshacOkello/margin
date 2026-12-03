import Combine
import SwiftUI

enum Tool: String, CaseIterable { case pen, highlighter, eraser, lasso, hand
    var icon: String {
        switch self { case .pen: "pencil.tip"; case .highlighter: "highlighter"; case .eraser: "eraser"; case .lasso: "lasso"; case .hand: "hand.raised" }
    }
}

struct Selection: Equatable {
    var lasso: Lasso
    /// Strokes on the active layer the lasso caught. Empty for printed-only selections, which are still valid.
    var strokes: Set<UUID>
}

/// State of one open notebook: tools, the selection, and the Ask AI session.
@MainActor
final class EditorModel: ObservableObject {
    let document: NoteDocument
    @Published var tool: Tool = .pen { didSet { if tool != oldValue { lastTool = oldValue; if tool != .lasso { clearSelection() } } } }
    private(set) var lastTool: Tool = .pen

    static let penColors: [InkColor] = [.hex(0x141A3C), .hex(0xC8372D), .hex(0x1F6FD0), .hex(0x23804A)]
    static let markColors: [InkColor] = [.hex(0xFFE14A), .hex(0x8BE28B), .hex(0xFF9EC4), .hex(0x8CC8FF)]
    /// Widths are per 1000 pt of page width, so a pen feels the same on a Letter page and a 1920-wide slide.
    static let penWidths: [CGFloat] = [1.2, 2, 3, 5]
    static let markWidths: [CGFloat] = [10, 16, 24, 36]
    @Published var penColor = penColors[0]
    @Published var penWidth = penWidths[1]
    @Published var markColor = markColors[0]
    @Published var markWidth = markWidths[1]
    @Published var eraserWidth: CGFloat = 14
    @Published var lassoRectangle = false
    @Published var lassoInk = true
    @Published var lassoHighlights = true
    @Published var fingerDraws: Bool = UserDefaults.standard.object(forKey: "fingerDraws") as? Bool ?? true {
        didSet { UserDefaults.standard.set(fingerDraws, forKey: "fingerDraws") }
    }

    @Published var selection: Selection?
    @Published var barVisible = false
    @Published var resizing = false
    /// Set when the user taps blank page with ink on the clipboard.
    @Published var pasteSpot: (page: Int, point: CGPoint)?
    @Published var ask: AskSession?
    @Published var showMarkers = true
    @Published var draft: StudyCard?
    /// Ask the canvas to bring something into view and flash it.
    struct Jump: Equatable { var page: Int; var rects: [CGRect]; var id = UUID() }
    @Published var jump: Jump?
    @Published var currentPage = 0

    static var clipboard: [Stroke] = []

    init(document: NoteDocument) { self.document = document; currentPage = document.lastPage }

    func width(_ kind: InkKind, page: Int) -> CGFloat {
        (kind == .pen ? penWidth : markWidth) * document.renderer.pageSize(page).width / 1000
    }

    // MARK: Selection

    func clearSelection() { selection = nil; barVisible = false; resizing = false; pasteSpot = nil }

    func select(_ lasso: Lasso) {
        pasteSpot = nil
        resizing = false
        let path = lasso.path
        let ids = document.layers[document.activeIndex].visible
            ? document.activeStrokes(page: lasso.page).filter { ($0.kind == .pen ? lassoInk : lassoHighlights) && $0.touches(path) }.map(\.id)
            : []
        selection = Selection(lasso: lasso, strokes: Set(ids))
        barVisible = true
    }

    var selectedStrokes: [Stroke] {
        guard let s = selection else { return [] }
        return document.activeStrokes(page: s.lasso.page).filter { s.strokes.contains($0.id) }
    }

    func transformSelection(_ t: CGAffineTransform) {
        guard let s = selection, !s.strokes.isEmpty else { return }
        let i = document.activeIndex, pg = s.lasso.page
        document.edit(pages: [pg]) { ls in
            ls[i].pages[pg] = ls[i].pages[pg]?.map { s.strokes.contains($0.id) ? $0.transformed(t) : $0 }
        }
        selection?.lasso = s.lasso.applying(t)
    }

    func copySelection() { Self.clipboard = selectedStrokes }
    func deleteSelection() {
        guard let s = selection, !s.strokes.isEmpty else { return }
        let i = document.activeIndex, pg = s.lasso.page
        document.edit(pages: [pg]) { $0[i].pages[pg]?.removeAll { s.strokes.contains($0.id) } }
        clearSelection()
    }
    func cutSelection() { copySelection(); deleteSelection() }
    func duplicateSelection() {
        guard let s = selection else { return }
        let step = document.renderer.pageSize(s.lasso.page).width / 60
        let d = CGAffineTransform(translationX: step, y: step)
        insert(selectedStrokes.map { $0.transformed(d) }, page: s.lasso.page, lasso: s.lasso.applying(d))
    }
    func paste() {
        guard let spot = pasteSpot, !Self.clipboard.isEmpty else { return }
        let b = Self.clipboard.reduce(CGRect.null) { $0.union($1.bounds) }
        let t = CGAffineTransform(translationX: spot.point.x - b.midX, y: spot.point.y - b.midY)
        let r = b.applying(t).insetBy(dx: -8, dy: -8)
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        insert(Self.clipboard.map { $0.transformed(t) }, page: spot.page, lasso: Lasso(page: spot.page, points: corners))
    }
    private func insert(_ strokes: [Stroke], page: Int, lasso: Lasso) {
        let fresh = strokes.map { s -> Stroke in var c = s; c.id = UUID(); return c }
        let i = document.activeIndex
        document.edit(pages: [page]) { $0[i].pages[page, default: []].append(contentsOf: fresh) }
        pasteSpot = nil
        tool = .lasso
        selection = Selection(lasso: lasso, strokes: Set(fresh.map(\.id)))
        barVisible = true
    }
    func restyle(color: InkColor? = nil, widthFactor: CGFloat? = nil) {
        guard let s = selection else { return }
        let i = document.activeIndex, pg = s.lasso.page
        document.edit(pages: [pg]) { ls in
            ls[i].pages[pg] = ls[i].pages[pg]?.map { st in
                guard s.strokes.contains(st.id) else { return st }
                var c = st
                if let color { c.color = color }
                if let widthFactor { c.width *= widthFactor }
                return c
            }
        }
    }
    func moveSelection(toLayer id: UUID) {
        guard let s = selection, let to = document.layers.firstIndex(where: { $0.id == id }), to != document.activeIndex else { return }
        let moving = selectedStrokes, i = document.activeIndex, pg = s.lasso.page
        document.edit(pages: [pg]) { ls in
            ls[i].pages[pg]?.removeAll { s.strokes.contains($0.id) }
            ls[to].pages[pg, default: []].append(contentsOf: moving)
        }
        document.activeLayerID = id // keep the same strokes selected and editable
    }

    // MARK: Capture and Ask AI

    /// The circled region as pixels. Depends only on the document and the lasso.
    func capture(_ lasso: Lasso) -> SelectionCapture.Result? {
        SelectionCapture.capture(lasso: lasso, layers: document.visibleStrokes(page: lasso.page), renderer: document.renderer)
    }
    func copySelectionImage() {
        guard let s = selection, let c = capture(s.lasso) else { return }
        UIPasteboard.general.setData(c.png, forPasteboardType: "public.png")
    }
    func askAI(explain: Bool) {
        guard let s = selection, let c = capture(s.lasso) else { return }
        barVisible = false
        open(AskSession(Region(lasso: s.lasso, png: c.png)))
        if explain { ask?.send(StudyAction.explain.prompt) }
    }
    /// Circle something else, on any page, and bring it into the open conversation.
    func addSelectionToAsk() {
        guard let s = selection, let a = ask, let c = capture(s.lasso) else { return }
        a.attach(Region(lasso: s.lasso, png: c.png))
        clearSelection()
        objectWillChange.send()
        askChanged.send()
    }
    let askChanged = PassthroughSubject<Void, Never>()
    private func open(_ session: AskSession) {
        ask?.stop()
        session.onCommit = { [weak self] in self?.document.study.save($0) }
        ask = session
    }
    func openThread(_ t: SavedThread) {
        guard ask?.id != t.id else { return }
        clearSelection()
        open(AskSession(t))
        jump = Jump(page: t.page, rects: [t.regions[0].lasso.path.boundingBoxOfPath])
    }
    func deleteThread(_ t: SavedThread) {
        if ask?.id == t.id { closeAsk() }
        document.study.delete(t)
    }
    func closeAsk() { ask?.stop(); ask?.onCommit = nil; ask = nil }

    // MARK: Review cards

    /// A card from a circled region alone: you write the prompt, the picture is the answer.
    func draftCardFromSelection() {
        guard let s = selection, let c = capture(s.lasso) else { return }
        barVisible = false
        draft = StudyCard(front: "", back: "", region: Region(lasso: s.lasso, png: c.png), imageSide: .back)
    }
    /// A card from an answer: the picture and question on the front, the answer on the back.
    func draftCard(from turn: AskSession.Turn) {
        guard let a = ask, let r = a.regions.first(where: { $0.id == turn.region }) ?? a.regions.first else { return }
        draft = StudyCard(front: turn.question, back: turn.answer, region: r, imageSide: .front)
    }
}
