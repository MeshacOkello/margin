import PDFKit
import WebKit
import XCTest
@testable import Margin

// MARK: Helpers

/// Pixels of a decoded PNG, top-left origin.
struct Pixels {
    let w: Int, h: Int
    private let data: [UInt8]
    init(_ cg: CGImage) {
        w = cg.width; h = cg.height
        var d = [UInt8](repeating: 0, count: w * h * 4)
        let c = CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        data = d
    }
    init(png: Data) { self.init(UIImage(data: png)!.cgImage!) }
    /// fx, fy are fractions of the image.
    func at(_ fx: CGFloat, _ fy: CGFloat) -> (r: Int, g: Int, b: Int) {
        let x = min(w - 1, Int(fx * CGFloat(w))), y = min(h - 1, Int(fy * CGFloat(h))), o = (y * w + x) * 4
        return (Int(data[o]), Int(data[o + 1]), Int(data[o + 2]))
    }
    func isWhite(_ fx: CGFloat, _ fy: CGFloat) -> Bool { let p = at(fx, fy); return p.r > 250 && p.g > 250 && p.b > 250 }
    func isDark(_ fx: CGFloat, _ fy: CGFloat) -> Bool { let p = at(fx, fy); return p.r < 60 && p.g < 60 && p.b < 60 }
    var allWhite: Bool { stride(from: 0, to: data.count, by: 4).allSatisfy { data[$0] > 250 && data[$0 + 1] > 250 && data[$0 + 2] > 250 } }
}

@MainActor
class Base: XCTestCase {
    var made: [URL] = []

    override func tearDown() async throws { for u in made { try? FileManager.default.removeItem(at: u) } }

    func folder(size: CGSize = CGSize(width: 600, height: 800), pages: Int = 2, prepare: ((PDFDocument) -> Void)? = nil, draw: @escaping (CGContext) -> Void) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        made.append(dir)
        let bounds = CGRect(origin: .zero, size: size)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { c in
            for _ in 0..<pages { c.beginPage(); draw(c.cgContext) }
        }
        let pdf = PDFDocument(data: data)!
        prepare?(pdf)
        pdf.write(to: dir.appendingPathComponent("source.pdf"))
        return dir
    }
    func document(size: CGSize = CGSize(width: 600, height: 800), pages: Int = 2, prepare: ((PDFDocument) -> Void)? = nil, draw: @escaping (CGContext) -> Void = { _ in }) -> NoteDocument {
        NoteDocument(folder: folder(size: size, pages: pages, prepare: prepare, draw: draw))!
    }
    func pen(_ pts: [CGPoint], color: InkColor = .hex(0x000000), width: CGFloat = 4, kind: InkKind = .pen) -> Stroke {
        Stroke(kind: kind, color: color, width: width, points: pts.map { InkPoint(x: $0.x, y: $0.y) })
    }
    func box(_ r: CGRect, page: Int = 0) -> Lasso {
        Lasso(page: page, points: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
    }
    let black: (CGContext) -> Void = { $0.setFillColor(UIColor.black.cgColor); $0.fill(CGRect(x: 0, y: 0, width: 2000, height: 2000)) }
}

// MARK: What gets sent

@MainActor
final class CaptureTests: Base {
    func testSameBytesAtEveryZoomAndScrollPosition() {
        let doc = document { c in ("Vπ(s) small text" as NSString).draw(at: CGPoint(x: 100, y: 120), withAttributes: [.font: UIFont.systemFont(ofSize: 7)]); c.stroke(CGRect(x: 90, y: 110, width: 120, height: 40)) }
        doc.add(pen([CGPoint(x: 100, y: 140), CGPoint(x: 150, y: 150), CGPoint(x: 200, y: 138)], color: .hex(0xC8372D)), page: 0)
        let model = EditorModel(document: doc)
        let canvas = CanvasView(model: model)
        canvas.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        canvas.layoutIfNeeded()
        let lasso = Lasso(page: 0, points: [CGPoint(x: 85, y: 105), CGPoint(x: 215, y: 100), CGPoint(x: 222, y: 160), CGPoint(x: 140, y: 170), CGPoint(x: 80, y: 155)])
        let reference = model.capture(lasso)!
        for z in [0.5, 1, 2.3, 6, 12] as [CGFloat] {
            canvas.zoomToFit(); canvas.zoom(by: z)
            for y in [0, 137.5, 900] as [CGFloat] {
                canvas.scroll.contentOffset = CGPoint(x: y / 3, y: y)
                XCTAssertEqual(model.capture(lasso)!.png, reference.png, "zoom \(z) offset \(y)")
            }
        }
        canvas.frame = CGRect(x: 0, y: 0, width: 480, height: 700) // answer panel open
        canvas.layoutIfNeeded()
        XCTAssertEqual(model.capture(lasso)!.png, reference.png)
    }

    func testALassoDrawnAtAnyZoomLandsOnTheSamePagePoint() {
        let model = EditorModel(document: document())
        let canvas = CanvasView(model: model)
        canvas.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        canvas.layoutIfNeeded()
        let p = CGPoint(x: 123, y: 45)
        for z in [0.5, 1, 4, 11] as [CGFloat] {
            canvas.zoomToFit(); canvas.zoom(by: z)
            let onScreen = p.applying(canvas.pageTransform(0))
            let viaTouch = canvas.convert(onScreen, to: canvas.pages[0]) // exactly how touches become page points
            XCTAssertEqual(viaTouch.x, p.x, accuracy: 0.01)
            XCTAssertEqual(viaTouch.y, p.y, accuracy: 0.01)
        }
    }

    func testEverythingOutsideTheOutlineIsWhite() {
        let doc = document(draw: black)
        // An L: the top-right quadrant of the bounding box is outside.
        let l = Lasso(page: 0, points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 200), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 300)])
        let px = Pixels(png: EditorModel(document: doc).capture(l)!.png)
        XCTAssertTrue(px.isDark(0.25, 0.25)); XCTAssertTrue(px.isDark(0.25, 0.75)); XCTAssertTrue(px.isDark(0.75, 0.75))
        XCTAssertTrue(px.isWhite(0.75, 0.25)); XCTAssertTrue(px.isWhite(0.52, 0.02)); XCTAssertTrue(px.isWhite(0.98, 0.48))
    }

    func testInkOutsideTheOutlineIsMaskedToo() {
        let doc = document()
        doc.add(pen([CGPoint(x: 50, y: 290), CGPoint(x: 350, y: 110)], width: 12), page: 0)
        let tri = Lasso(page: 0, points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 300)])
        let px = Pixels(png: EditorModel(document: doc).capture(tri)!.png)
        XCTAssertTrue(px.isDark(0.2, 0.68), "ink inside the outline")
        XCTAssertTrue(px.isWhite(0.8, 0.32), "ink outside the outline")
    }

    func testPrintedOnlySelectionWorksWithNoInkAtAll() {
        let model = EditorModel(document: document(draw: black))
        model.select(box(CGRect(x: 100, y: 100, width: 80, height: 40)))
        XCTAssertNotNil(model.selection)
        XCTAssertTrue(model.selection!.strokes.isEmpty)
        XCTAssertTrue(model.barVisible)
        XCTAssertTrue(Pixels(png: model.capture(model.selection!.lasso)!.png).isDark(0.5, 0.5))
        model.askAI(explain: false)
        XCTAssertNotNil(model.ask)
        XCTAssertNotNil(model.selection, "the selection stays")
    }

    func testVisibleLayersAreIncludedAndHiddenOnesAreNot() {
        let doc = document()
        doc.add(pen([CGPoint(x: 110, y: 150), CGPoint(x: 190, y: 150)], color: .hex(0xFF0000), width: 20), page: 0)
        let first = doc.activeLayerID
        doc.addLayer()
        doc.add(pen([CGPoint(x: 110, y: 250), CGPoint(x: 190, y: 250)], color: .hex(0x0000FF), width: 20), page: 0)
        let model = EditorModel(document: doc), l = box(CGRect(x: 100, y: 100, width: 100, height: 200))
        var px = Pixels(png: model.capture(l)!.png)
        XCTAssertGreaterThan(px.at(0.5, 0.25).r, 200); XCTAssertLessThan(px.at(0.5, 0.25).g, 60, "inactive but visible layer is sent")
        XCTAssertGreaterThan(px.at(0.5, 0.75).b, 200)
        doc.toggleLayer(first)
        px = Pixels(png: model.capture(l)!.png)
        XCTAssertTrue(px.isWhite(0.5, 0.25), "hidden layer is not sent")
        XCTAssertGreaterThan(px.at(0.5, 0.75).b, 200)
    }

    func testLassoFiltersChangeEditingButNotWhatIsSent() {
        let doc = document()
        doc.add(pen([CGPoint(x: 110, y: 150), CGPoint(x: 190, y: 150)]), page: 0)
        let model = EditorModel(document: doc), l = box(CGRect(x: 100, y: 100, width: 100, height: 100))
        model.select(l)
        let a = model.capture(l)!.png
        XCTAssertEqual(model.selection!.strokes.count, 1)
        model.lassoInk = false
        model.select(l)
        XCTAssertEqual(model.selection!.strokes.count, 0)
        XCTAssertEqual(model.capture(l)!.png, a)
    }

    func testHighlighterTintsPaperButKeepsPrintDark() {
        let doc = document { c in c.setFillColor(UIColor.black.cgColor); c.fill(CGRect(x: 100, y: 100, width: 50, height: 100)) }
        doc.add(pen([CGPoint(x: 90, y: 150), CGPoint(x: 260, y: 150)], color: .hex(0xFFE14A), width: 60, kind: .highlighter), page: 0)
        let px = Pixels(png: EditorModel(document: doc).capture(box(CGRect(x: 100, y: 100, width: 100, height: 100)))!.png)
        XCTAssertTrue(px.isDark(0.25, 0.5))
        let tint = px.at(0.75, 0.5)
        XCTAssertGreaterThan(tint.r, 240); XCTAssertLessThan(tint.b, 210)
    }

    func testSmallSelectionsAreSharpAndLargeOnesStayWithinTheModelLimit() {
        for size in [CGSize(width: 612, height: 792), CGSize(width: 1920, height: 1080), CGSize(width: 300, height: 400)] {
            for r in [CGRect(x: 10, y: 10, width: 4, height: 4), CGRect(x: 10, y: 10, width: 20, height: 12), CGRect(x: 10, y: 10, width: 200, height: 60), CGRect(origin: .zero, size: size)] {
                let k = SelectionCapture.scale(for: r, pageSize: size)
                XCTAssertLessThanOrEqual(ceil(max(r.width, r.height) * k), SelectionCapture.maxEdge)
                XCTAssertLessThanOrEqual(ceil(r.width * k) * ceil(r.height * k), SelectionCapture.maxPixels)
                XCTAssertGreaterThanOrEqual(max(r.width, r.height) * k, SelectionCapture.minEdge - 1)
            }
        }
        // A 10 pt-tall line of math on a Letter page gets well over 100 px of height.
        let line = CGRect(x: 72, y: 72, width: 160, height: 10)
        XCTAssertGreaterThan(line.height * SelectionCapture.scale(for: line, pageSize: CGSize(width: 612, height: 792)), 100)
    }

    func testLassoRunningOffThePageIsClampedToIt() {
        let doc = document(draw: black)
        let r = EditorModel(document: doc).capture(box(CGRect(x: -50, y: -50, width: 150, height: 150)))!
        XCTAssertEqual(r.pageRect, CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertTrue(Pixels(png: r.png).isDark(0.5, 0.5))
    }

    func testScreenAndCaptureAgree() {
        let doc = document { c in c.setFillColor(UIColor.blue.cgColor); c.fillEllipse(in: CGRect(x: 120, y: 120, width: 60, height: 60)) }
        doc.add(pen([CGPoint(x: 100, y: 150), CGPoint(x: 200, y: 160)], color: .hex(0x23804A), width: 10), page: 0)
        let l = box(CGRect(x: 100, y: 100, width: 100, height: 100))
        let sent = Pixels(png: EditorModel(document: doc).capture(l)!.png)
        // What PageView shows: whole page, PDF cached first and ink drawn over it.
        let full = CGRect(origin: .zero, size: doc.renderer.pageSize(0))
        let shown: CGImage = doc.renderer.queue.sync {
            let pdf = doc.renderer.render(page: 0, layers: [], rect: full, scale: 4)
            return doc.renderer.render(page: 0, layers: doc.visibleStrokes(page: 0), rect: full, scale: 4, cachedPDF: pdf)!
        }
        let screen = Pixels(shown.cropping(to: CGRect(x: 400, y: 400, width: 400, height: 400))!)
        for i in 1..<20 { for j in 1..<20 {
            let x = CGFloat(i) / 20, y = CGFloat(j) / 20, a = sent.at(x, y), b = screen.at(x, y)
            // Anti-aliased edge pixels may differ; solid ones must not.
            let solid = [(-0.015, 0.0), (0.015, 0.0), (0.0, -0.015), (0.0, 0.015)].allSatisfy { d in let n = screen.at(x + d.0, y + d.1); return abs(n.r - b.r) + abs(n.g - b.g) + abs(n.b - b.b) < 12 }
            if solid { XCTAssertLessThan(abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b), 24, "at \(x),\(y)") }
        } }
    }

    func testRotatedAndCroppedPagesComeOutUpright() {
        // A black square near the top-left of the unrotated page.
        let draw: (CGContext) -> Void = { $0.setFillColor(UIColor.black.cgColor); $0.fill(CGRect(x: 40, y: 40, width: 100, height: 100)) }
        // rotation -> which corner (fx, fy) the square must appear in
        for (rot, fx, fy) in [(0, 0.15, 0.11), (90, 0.89, 0.15), (180, 0.85, 0.89), (270, 0.11, 0.85)] as [(Int, CGFloat, CGFloat)] {
            let doc = document(prepare: { $0.page(at: 0)!.rotation = rot }, draw: draw)
            let s = doc.renderer.pageSize(0)
            XCTAssertEqual(s, rot % 180 == 0 ? CGSize(width: 600, height: 800) : CGSize(width: 800, height: 600))
            let img: CGImage = doc.renderer.queue.sync { doc.renderer.render(page: 0, layers: [], rect: CGRect(origin: .zero, size: s), scale: 1)! }
            let px = Pixels(img)
            XCTAssertTrue(px.isDark(fx, fy), "rotation \(rot)")
            XCTAssertTrue(px.isWhite(1 - fx, 1 - fy), "rotation \(rot)")
            XCTAssertTrue(px.isWhite(1 - fx, fy), "rotation \(rot)")
            XCTAssertTrue(px.isWhite(fx, 1 - fy), "rotation \(rot)")
        }
        // Crop away the left 40 pt and the bottom 400 pt (PDF coordinates are bottom-up).
        let doc = document(prepare: { $0.page(at: 0)!.setBounds(CGRect(x: 40, y: 400, width: 560, height: 400), for: .cropBox) }, draw: draw)
        XCTAssertEqual(doc.renderer.pageSize(0), CGSize(width: 560, height: 400))
        let px = Pixels(doc.renderer.queue.sync { doc.renderer.render(page: 0, layers: [], rect: CGRect(x: 0, y: 0, width: 560, height: 400), scale: 1)! })
        XCTAssertTrue(px.isDark(50 / 560, 90 / 400))
        XCTAssertTrue(px.isWhite(150 / 560, 90 / 400)); XCTAssertTrue(px.isWhite(50 / 560, 20 / 400))
    }

    func testBlankSelectionIsStillAnImage() {
        XCTAssertTrue(Pixels(png: EditorModel(document: document()).capture(box(CGRect(x: 10, y: 10, width: 50, height: 50)))!.png).allWhite)
    }
}

// MARK: Lasso editing, layers, undo, saving

@MainActor
final class EditingTests: Base {
    func inked() -> (EditorModel, Stroke) {
        let doc = document(), s = pen([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)])
        doc.add(s, page: 0)
        return (EditorModel(document: doc), s)
    }

    func testPartlyEnclosedStrokeIsSelectedAndADistantOneIsNot() {
        let (m, s) = inked()
        m.select(box(CGRect(x: 180, y: 80, width: 20, height: 40))) // crosses the middle; no stored point is inside
        XCTAssertEqual(m.selection!.strokes, [s.id])
        m.select(box(CGRect(x: 180, y: 300, width: 20, height: 40)))
        XCTAssertTrue(m.selection!.strokes.isEmpty)
    }

    func testMoveUndoRedo() {
        let (m, _) = inked(), d = m.document
        m.select(box(CGRect(x: 90, y: 90, width: 220, height: 20)))
        m.transformSelection(CGAffineTransform(translationX: 10, y: 50))
        XCTAssertEqual(d.activeStrokes(page: 0)[0].points[0].cg, CGPoint(x: 110, y: 150))
        XCTAssertEqual(m.selection!.lasso.points[0], CGPoint(x: 100, y: 140), "outline moves with the ink")
        d.undo()
        XCTAssertEqual(d.activeStrokes(page: 0)[0].points[0].cg, CGPoint(x: 100, y: 100))
        d.redo()
        XCTAssertEqual(d.activeStrokes(page: 0)[0].points[0].cg, CGPoint(x: 110, y: 150))
        d.undo(); d.undo()
        XCTAssertTrue(d.activeStrokes(page: 0).isEmpty); XCTAssertFalse(d.canUndo); XCTAssertTrue(d.canRedo)
        d.undo() // nothing left: must be harmless
    }

    func testCutPasteDuplicateDeleteRestyle() {
        let (m, s) = inked(), d = m.document
        m.select(box(CGRect(x: 90, y: 90, width: 220, height: 20)))
        m.restyle(color: .hex(0x1F6FD0), widthFactor: 2)
        XCTAssertEqual(d.activeStrokes(page: 0)[0].width, 8); XCTAssertEqual(d.activeStrokes(page: 0)[0].color, .hex(0x1F6FD0))
        m.duplicateSelection()
        XCTAssertEqual(d.activeStrokes(page: 0).count, 2)
        XCTAssertNotEqual(m.selection!.strokes, [s.id], "the copy is selected")
        m.cutSelection()
        XCTAssertEqual(d.activeStrokes(page: 0).count, 1)
        m.pasteSpot = (1, CGPoint(x: 200, y: 400))
        m.paste()
        XCTAssertEqual(d.activeStrokes(page: 1).count, 1)
        XCTAssertEqual(d.activeStrokes(page: 1)[0].bounds.midY, 400, accuracy: 0.5)
        m.deleteSelection()
        XCTAssertTrue(d.activeStrokes(page: 1).isEmpty); XCTAssertNil(m.selection)
    }

    func testMoveToLayerKeepsTheSelectionEditable() {
        let (m, s) = inked(), d = m.document, bottom = d.activeLayerID
        d.addLayer()
        let top = d.activeLayerID
        d.activeLayerID = bottom
        m.select(box(CGRect(x: 90, y: 90, width: 220, height: 20)))
        m.moveSelection(toLayer: top)
        XCTAssertTrue(d.layers[0].pages[0]!.isEmpty)
        XCTAssertEqual(d.layers[1].pages[0]!.map(\.id), [s.id])
        XCTAssertEqual(m.selectedStrokes.map(\.id), [s.id])
    }

    func testLassoDoesNotEditOtherOrHiddenLayers() {
        let (m, _) = inked()
        m.document.addLayer()
        m.select(box(CGRect(x: 90, y: 90, width: 220, height: 20)))
        XCTAssertTrue(m.selection!.strokes.isEmpty)
    }

    func testUndoAfterDeletingALayer() {
        let d = document()
        d.addLayer()
        let id = d.activeLayerID
        d.deleteLayer(id)
        XCTAssertEqual(d.layers.count, 1)
        d.undo()
        XCTAssertEqual(d.layers.count, 2)
        d.undo(); d.undo()
        XCTAssertTrue(d.layers.contains { $0.id == d.activeLayerID })
    }

    func testAnsweredImageIsAFrozenCopyOfWhatWasCircled() {
        let (m, _) = inked()
        m.select(box(CGRect(x: 90, y: 60, width: 220, height: 80)))
        m.askAI(explain: false)
        let before = m.ask!.regions[0].png
        m.deleteSelection()
        XCTAssertEqual(m.ask!.regions[0].png, before)
    }

    func testNotesSurviveReopeningAndThePDFIsUntouched() throws {
        let (m, s) = inked(), d = m.document
        let pdf = try Data(contentsOf: d.folder.appendingPathComponent("source.pdf"))
        d.addLayer(); d.toggleLayer(d.activeLayerID); d.lastPage = 1
        d.save()
        let again = NoteDocument(folder: d.folder)!
        XCTAssertEqual(again.layers[0].pages[0]!, [s])
        XCTAssertFalse(again.layers[1].visible); XCTAssertEqual(again.lastPage, 1)
        XCTAssertEqual(try Data(contentsOf: d.folder.appendingPathComponent("source.pdf")), pdf)
    }

    func testUnreadableNotesAreSetAsideNotOverwritten() throws {
        let dir = folder { _ in }
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("notes.json"))
        let d = NoteDocument(folder: dir)!
        d.save()
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.hasPrefix("notes-unreadable") }
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(XCTUnwrap(kept))), Data("{broken".utf8))
    }

    func testImportRejectsFilesThatAreNotPDFs() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("not-\(UUID().uuidString).pdf")
        try Data("hello".utf8).write(to: u)
        made.append(u)
        let lib = Library(), n = lib.items.count
        XCTAssertNil(lib.importPDF(u))
        XCTAssertNotNil(lib.error); XCTAssertEqual(lib.items.count, n)
    }
}

// MARK: The conversation

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var replies: [(code: Int, body: String)] = []
    nonisolated(unsafe) static var requests: [(url: String, headers: [String: String], json: [String: Any])] = []
    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 65536)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { body.append(buf, count: n) }
            s.close()
        }
        let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        Self.requests.append((request.url!.absoluteString, request.allHTTPHeaderFields ?? [:], j))
        let r = Self.replies.isEmpty ? (500, "") : Self.replies.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: r.0, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(r.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
class ConversationBase: Base {
    func sse(_ text: String, status: String = "completed", complete: Bool = true) -> String {
        var ev: [[String: Any]] = [
            ["event_type": "interaction.created", "interaction": ["status": "in_progress"]],
            ["event_type": "step.start", "index": 0, "step": ["type": "thought"]],
            ["event_type": "step.delta", "index": 0, "delta": ["type": "thought_signature", "signature": "SIG"]],
            ["event_type": "step.stop", "index": 0],
            ["event_type": "something.new"],
            ["event_type": "step.start", "index": 1, "step": ["type": "model_output"]],
            ["event_type": "step.delta", "index": 1, "delta": ["type": "text", "text": String(text.prefix(2))]],
            ["event_type": "step.delta", "index": 1, "delta": ["type": "text", "text": String(text.dropFirst(2))]],
        ]
        if complete { ev += [["event_type": "step.stop", "index": 1], ["event_type": "interaction.completed", "interaction": ["status": status]]] }
        return lines(ev) + (complete ? "event: done\ndata: [DONE]\n\n" : "")
    }
    func lines(_ ev: [[String: Any]]) -> String {
        ev.map { "event: \($0["event_type"]!)\ndata: " + String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! + "\n\n" }.joined()
    }
    func stub(_ s: AskSession, _ replies: [(Int, String)]) {
        StubProtocol.replies = replies; StubProtocol.requests = []
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        s.makeClient = { GeminiClient(apiKey: "test", session: URLSession(configuration: cfg)) }
    }
    func session(_ replies: [(Int, String)]) -> AskSession {
        let l = box(CGRect(x: 10, y: 10, width: 100, height: 50))
        let s = AskSession(Region(lasso: l, png: EditorModel(document: document()).capture(l)!.png))
        stub(s, replies)
        return s
    }
    func settle(_ s: AskSession) async { for _ in 0..<300 where s.streaming { try? await Task.sleep(nanoseconds: 10_000_000) } }
}

@MainActor
final class ConversationTests: ConversationBase {

    func testRequestShapeAndFollowUpReuseTheSameImage() async throws {
        let s = session([(200, sse("First")), (200, sse("Second"))])
        s.send("Why?"); await settle(s)
        s.send("And then?"); await settle(s)
        XCTAssertEqual(s.turns.map(\.answer), ["First", "Second"])
        let a = StubProtocol.requests[0], b = StubProtocol.requests[1]
        XCTAssertEqual(a.url, "https://generativelanguage.googleapis.com/v1beta/interactions?alt=sse")
        XCTAssertEqual(a.json["model"] as? String, "gemini-3.8-flash")
        XCTAssertEqual(a.json["store"] as? Bool, false)
        XCTAssertEqual(a.json["stream"] as? Bool, true)
        XCTAssertEqual((a.json["generation_config"] as? [String: Any])?["thinking_level"] as? String, "medium")
        for k in ["temperature", "top_p", "top_k", "previous_interaction_id"] { XCTAssertNil(a.json[k]); XCTAssertNil((a.json["generation_config"] as! [String: Any])[k]) }
        XCTAssertEqual(a.headers["x-goog-api-key"], "test")
        let m = b.json["input"] as! [[String: Any]]
        XCTAssertEqual(m.map { $0["type"] as? String }, ["user_input", "thought", "model_output", "user_input"])
        let first = (a.json["input"] as! [[String: Any]])[0]
        XCTAssertEqual(first as NSDictionary, m[0] as NSDictionary, "identical image and question, so follow-ups stay on the same selection")
        let img = (first["content"] as! [[String: Any]])[0]
        XCTAssertEqual(img["mime_type"] as? String, "image/png")
        XCTAssertEqual(Data(base64Encoded: img["data"] as! String), s.regions[0].png)
        XCTAssertEqual(m[1]["signature"] as? String, "SIG", "the thought is replayed unchanged")
        XCTAssertEqual((m[2]["content"] as! [[String: Any]]) as NSArray, [["type": "text", "text": "First"]] as NSArray)
        // Nothing from the page but the image and the question.
        XCTAssertEqual((first["content"] as! [[String: Any]]).count, 2)
    }

    func testADroppedStreamIsNotUsedAndRetryWorks() async {
        let s = session([(200, sse("Half an", complete: false)), (200, sse("Whole"))])
        s.send("Q"); await settle(s)
        XCTAssertNotNil(s.error); XCTAssertTrue(s.canRetry); XCTAssertNotNil(s.turns[0].note)
        s.retry(); await settle(s)
        XCTAssertNil(s.error)
        XCTAssertEqual(s.turns.last?.answer, "Whole")
        XCTAssertEqual((StubProtocol.requests[1].json["input"] as! [[String: Any]]).count, 1)
    }

    /// The exact body Google's live service returned for a made-up key, then the shape its docs describe.
    func testBadKeyAsksForANewOneAndKeepsTheQuestion() async {
        for bad in [(400, #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID","domain":"googleapis.com"}]}}"#),
                    (401, #"{"error":{"code":"authentication","message":"nope"}}"#),
                    (403, #"{"error":{"code":403,"message":"Permission denied on the service.","status":"PERMISSION_DENIED"}}"#)] {
            let s = session([bad, (200, sse("Okay"))])
            s.needsKey = false
            s.send("Q"); await settle(s)
            XCTAssertTrue(s.needsKey, "\(bad)"); XCTAssertTrue(s.turns.isEmpty); XCTAssertTrue(s.canRetry)
            s.retry(); await settle(s)
            XCTAssertEqual(s.turns.map(\.answer), ["Okay"])
        }
    }
    func testAnOrdinaryBadRequestIsNotBlamedOnTheKey() async {
        let s = session([(400, #"{"error":{"code":"invalid_request","message":"bad field"}}"#)])
        s.needsKey = false
        s.send("Q"); await settle(s)
        XCTAssertFalse(s.needsKey)
        if case .api(400, "bad field")? = s.error {} else { XCTFail("\(String(describing: s.error))") }
    }

    func testNoKeyNeverSendsAnything() {
        let s = session([])
        s.makeClient = { nil }
        s.send("Q")
        XCTAssertTrue(s.needsKey); XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testRateLimitAndRefusal() async {
        let blocked = lines([["event_type": "step.start", "index": 0, "step": ["type": "model_output"]],
                             ["event_type": "step.delta", "index": 0, "delta": ["type": "text", "text": "partial"]],
                             ["event_type": "error", "error": ["code": "prohibited_content", "message": "blocked"]]])
        let s = session([(429, #"{"error":{"code":"quota_exceeded","message":"m"}}"#), (200, blocked)])
        s.send("Q"); await settle(s)
        if case .busy(429, _)? = s.error {} else { XCTFail("\(String(describing: s.error))") }
        s.retry(); await settle(s)
        if case .refused? = s.error {} else { XCTFail("\(String(describing: s.error))") }
        XCTAssertTrue(s.turns.isEmpty, "a declined answer's partial text is not kept")
    }
    func testOtherEndings() async {
        let s = session([(200, sse("Long", status: "incomplete")), (200, sse("Half", status: "failed")), (200, sse("")),
                         (200, lines([["event_type": "error", "error": ["code": "gateway_timeout", "message": "m"]]]))])
        s.send("a"); await settle(s)
        XCTAssertNil(s.error); XCTAssertEqual(s.turns[0].note, "The answer reached its length limit.")
        s.send("b"); await settle(s)
        if case .api? = s.error {} else { XCTFail("\(String(describing: s.error))") }
        s.send("c"); await settle(s)
        if case .empty? = s.error {} else { XCTFail("\(String(describing: s.error))") }
        s.send("d"); await settle(s)
        if case .busy(503, _)? = s.error {} else { XCTFail("\(String(describing: s.error))") }
        XCTAssertEqual((StubProtocol.requests[3].json["input"] as! [[String: Any]]).count, 4, "only the first exchange was kept")
    }
    func testOversizedConversationIsNeverSent() async {
        let l = box(CGRect(x: 10, y: 10, width: 100, height: 50))
        let s = AskSession(Region(lasso: l, png: Data(count: 16_000_000)))
        stub(s, [])
        s.send("Q"); await settle(s)
        if case .tooLarge? = s.error {} else { XCTFail("\(String(describing: s.error))") }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }
}

// MARK: Showing the answer

@MainActor
final class AnswerTests: XCTestCase {
    var web: WKWebView!
    override func setUp() async throws {
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let u = Bundle.main.url(forResource: "answer", withExtension: "html")!
        web.loadHTMLString(try String(contentsOf: u, encoding: .utf8), baseURL: nil)
        for _ in 0..<300 {
            if (try? await web.evaluateJavaScript("typeof render")) as? String == "function" { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("answer page did not load")
    }
    func html(_ answer: String) async throws -> String {
        let j = String(data: try JSONSerialization.data(withJSONObject: [["q": "q", "a": answer, "note": "", "busy": false]]), encoding: .utf8)!
        _ = try await web.evaluateJavaScript("render(\(j));0")
        return try await web.evaluateJavaScript("document.getElementById('o').innerHTML") as! String
    }

    func testMathBecomesMathML() async throws {
        for t in [#"$V_\pi(s)$"#, #"$$\sum_{s'} \Pr(s'\mid s,a)\left[r+\gamma V(s')\right]$$"#, #"$\frac{1}{1-\gamma}$"#, #"$\mathbb{E}[X]$"#, #"$$\begin{bmatrix}1&2\\3&4\end{bmatrix}$$"#, #"$\sqrt[3]{x}$"#, #"$\nabla_\theta J(\theta) \approx \hat{g}$"#, #"\(a^2\)"#, #"\[x \leq y\]"#] {
            let h = try await html(t)
            XCTAssertTrue(h.contains("<math"), t)
            XCTAssertFalse(h.contains("\\"), "raw TeX left in \(t): \(h)")
        }
    }
    func testUnknownTeXFallsBackToReadableSource() async throws {
        let h = try await html(#"see $\frac{1$ here"#)
        XCTAssertTrue(h.contains("here")); XCTAssertTrue(h.contains("frac"))
    }
    func testDollarAmountsAreNotMath() async throws {
        let h = try await html("It costs $5 and $10 total.")
        XCTAssertFalse(h.contains("<math"), h)
    }
    func testMarkdown() async throws {
        let h = try await html("**Bold** and `code`\n\n1. one\n2. two\n\n- a\n- b")
        for t in ["<b>Bold</b>", "<code>code</code>", "<ol", "<ul"] { XCTAssertTrue(h.contains(t), "\(t) in \(h)") }
    }
    func testHTMLInAnAnswerIsNeverExecuted() async throws {
        let h = try await html(#"<img src=x onerror="window.hacked=1"><script>window.hacked=1</script> [x](javascript:alert(1)) $<b>$"#)
        XCTAssertFalse(h.contains("<img")); XCTAssertFalse(h.contains("<script")); XCTAssertFalse(h.contains("href"))
        let hacked = try await web.evaluateJavaScript("String(window.hacked)") as? String
        XCTAssertEqual(hacked, "undefined")
    }
}
