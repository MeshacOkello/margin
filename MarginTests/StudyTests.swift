import PDFKit
import XCTest
@testable import Margin

@MainActor
final class StudyTests: ConversationBase {
    func region(_ r: CGRect = CGRect(x: 10, y: 10, width: 100, height: 50), page: Int = 0) -> Region {
        let l = box(r, page: page)
        return Region(lasso: l, png: EditorModel(document: document(draw: black)).capture(l)!.png)
    }

    // MARK: Saved answers

    func testACompletedAnswerIsSavedAndSurvivesReopening() async throws {
        let doc = document(), model = EditorModel(document: doc)
        model.select(box(CGRect(x: 20, y: 30, width: 100, height: 40), page: 1))
        model.askAI(explain: false)
        let s = model.ask!
        stub(s, [(200, sse("First")), (200, sse("Second")), (200, sse("Third"))])
        s.send("Why?"); await settle(s)
        XCTAssertEqual(doc.study.threads.count, 1)
        s.send("More?"); await settle(s)
        XCTAssertEqual(doc.study.threads.count, 1, "a follow-up updates the same thread")

        let again = NoteDocument(folder: doc.folder)!
        let t = try XCTUnwrap(again.study.threads.first)
        XCTAssertEqual(t.page, 1)
        XCTAssertEqual(t.turns.map(\.answer), ["First", "Second"])
        XCTAssertEqual(t.regions[0].png, s.regions[0].png)

        // Reopened, a follow-up continues the identical history.
        let r = AskSession(t)
        stub(r, [(200, sse("Third"))])
        r.send("And?"); await settle(r)
        let m = StubProtocol.requests[0].json["input"] as! [[String: Any]]
        XCTAssertEqual(m.count, 7)
        let img = (m[0]["content"] as! [[String: Any]])[0]["data"] as! String
        XCTAssertEqual(Data(base64Encoded: img), s.regions[0].png)
        XCTAssertEqual(m[1]["signature"] as? String, "SIG")
    }

    func testImagesAreStoredOnceNotTwice() {
        let r = region()
        let packed = SavedThread.pack([GeminiClient.userStep(pngs: [r.png], question: "q")], regions: [r])
        XCTAssertLessThan(packed.count, 300)
        let back = SavedThread.unpack(packed, regions: [r])
        XCTAssertEqual(back[0] as NSDictionary, GeminiClient.userStep(pngs: [r.png], question: "q") as NSDictionary)
    }

    func testThreadsSavedForThePreviousProviderStillContinue() {
        let r = region()
        let old: [[String: Any]] = [
            ["role": "user", "content": [["type": "image", "source": ["region": 0]], ["type": "text", "text": "Why?"]]],
            ["role": "assistant", "content": [["type": "thinking", "thinking": "", "signature": "X"], ["type": "text", "text": "Because"]]],
            ["role": "user", "content": "More?"], ["role": "assistant", "content": [["type": "text", "text": "Sure"]]]]
        let back = SavedThread.unpack(try! JSONSerialization.data(withJSONObject: old), regions: [r])
        let want: [[String: Any]] = [GeminiClient.userStep(pngs: [r.png], question: "Why?"), ["type": "model_output", "content": [["type": "text", "text": "Because"]]],
                                     GeminiClient.userStep(pngs: [], question: "More?"), ["type": "model_output", "content": [["type": "text", "text": "Sure"]]]]
        XCTAssertEqual(back as NSArray, want as NSArray)
    }

    func testFailedOrStoppedAnswersAreNotSaved() async {
        let doc = document(), model = EditorModel(document: doc)
        model.select(box(CGRect(x: 20, y: 30, width: 100, height: 40)))
        model.askAI(explain: false)
        let s = model.ask!
        stub(s, [(200, sse("Half", complete: false))])
        s.send("Why?"); await settle(s)
        XCTAssertTrue(doc.study.threads.isEmpty)
    }

    func testDeletingAThreadClosesItAndRemovesTheFile() async {
        let doc = document(), model = EditorModel(document: doc)
        model.select(box(CGRect(x: 20, y: 30, width: 100, height: 40)))
        model.askAI(explain: false)
        stub(model.ask!, [(200, sse("A"))])
        model.ask!.send("Why?"); await settle(model.ask!)
        model.deleteThread(doc.study.threads[0])
        XCTAssertNil(model.ask)
        XCTAssertTrue(NoteDocument(folder: doc.folder)!.study.threads.isEmpty)
    }

    func testPinsNeverAppearInWhatIsSent() async {
        let doc = document(), model = EditorModel(document: doc)
        let l = box(CGRect(x: 20, y: 30, width: 100, height: 40)), before = model.capture(l)!.png
        model.select(l); model.askAI(explain: false)
        stub(model.ask!, [(200, sse("A"))])
        model.ask!.send("Why?"); await settle(model.ask!)
        XCTAssertEqual(doc.study.threads.count, 1)
        XCTAssertEqual(model.capture(l)!.png, before)
    }

    // MARK: Several regions in one conversation

    func testAddedRegionIsSentWithTheNextQuestionOnly() async {
        let a = region(), b = region(CGRect(x: 200, y: 200, width: 60, height: 60), page: 1)
        let s = AskSession(a)
        stub(s, [(200, sse("1")), (200, sse("2")), (200, sse("3"))])
        s.send("one"); await settle(s)
        s.attach(b)
        XCTAssertEqual(s.pending, [b])
        s.send("two"); await settle(s)
        XCTAssertTrue(s.pending.isEmpty)
        s.send("three"); await settle(s)
        func images(_ i: Int) -> [Int] {
            (StubProtocol.requests[i].json["input"] as! [[String: Any]]).map { (($0["content"] as? [[String: Any]]) ?? []).filter { $0["type"] as? String == "image" }.count }
        }
        XCTAssertEqual(images(0), [1])
        XCTAssertEqual(images(1), [1, 0, 0, 1])
        XCTAssertEqual(images(2), [1, 0, 0, 1, 0, 0, 0])
        XCTAssertEqual(s.lassos, [a.lasso, b.lasso], "both outlines stay on the page")
        let sent = (StubProtocol.requests[1].json["input"] as! [[String: Any]]).flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
            .compactMap { $0["data"] as? String }
        XCTAssertNotEqual(a.png, b.png)
        XCTAssertEqual(sent, [a.png.base64EncodedString(), b.png.base64EncodedString()], "each message carries its own picture")
        XCTAssertEqual(s.turns.map(\.region), [a.id, b.id, b.id], "a card shows the region its question was about")
    }

    func testAnUnsentRegionSurvivesAFailureAndCanBeRemoved() async {
        let a = region(), b = region(CGRect(x: 200, y: 200, width: 60, height: 60))
        let s = AskSession(a)
        stub(s, [(429, "{}"), (200, sse("ok"))])
        s.attach(b)
        s.send("q"); await settle(s)
        XCTAssertEqual(s.pending.count, 2, "nothing was delivered, so both images go again")
        s.detach(b)
        s.retry(); await settle(s)
        XCTAssertEqual(s.regions, [a])
        s.detach(a)
        XCTAssertEqual(s.regions, [a], "the last region can't be removed")
    }

    // MARK: Cards

    func testSchedule() {
        var c = StudyCard(front: "f", back: "b", region: region(), imageSide: .front)
        let t0 = Date(timeIntervalSince1970: 0)
        var gaps: [Double] = []
        for _ in 0..<8 { c.grade(.good, now: t0); gaps.append(c.due.timeIntervalSince(t0) / 86400) }
        XCTAssertEqual(gaps, [1, 3, 7, 16, 35, 70, 70, 70])
        c.grade(.hard, now: t0)
        XCTAssertLessThan(c.due.timeIntervalSince(t0), 70 * 86400); XCTAssertGreaterThan(c.due.timeIntervalSince(t0), 86400)
        c.grade(.again, now: t0)
        XCTAssertEqual(c.due.timeIntervalSince(t0), 600); XCTAssertEqual(c.step, 0)
        XCTAssertEqual(StudyCard.label(600), "10 min"); XCTAssertEqual(StudyCard.label(86400 * 3), "3 d")
    }

    func testCardsPersistAndDueOnesComeFirst() {
        let doc = document()
        var later = StudyCard(front: "later", back: "x", region: region(), imageSide: .front)
        later.due = Date().addingTimeInterval(9999)
        doc.study.save(later)
        doc.study.save(StudyCard(front: "now", back: "y", region: region(), imageSide: .back))
        let again = StudyStore(folder: doc.folder)
        XCTAssertEqual(again.cards.count, 2)
        XCTAssertEqual(again.due().map(\.front), ["now"])
        again.delete(again.due()[0])
        XCTAssertEqual(StudyStore(folder: doc.folder).cards.map(\.front), ["later"])
    }

    func testCardFromPrintOnlySelectionAndFromAnswer() async {
        let doc = document(draw: black), model = EditorModel(document: doc)
        model.select(box(CGRect(x: 20, y: 30, width: 100, height: 40)))
        model.draftCardFromSelection()
        XCTAssertEqual(model.draft?.imageSide, .back)
        model.askAI(explain: false)
        stub(model.ask!, [(200, sse("Because"))])
        model.ask!.send("Why?"); await settle(model.ask!)
        model.draftCard(from: model.ask!.turns[0])
        XCTAssertEqual(model.draft?.front, "Why?"); XCTAssertEqual(model.draft?.back, "Because")
        XCTAssertEqual(model.draft?.imageSide, .front)
    }

    // MARK: Search and export

    func testSearchFindsTextWhereItIsDrawnOnUprightRotatedAndCroppedPages() async {
        for (rot, crop) in [(0, nil), (90, nil), (180, nil), (270, nil), (0, CGRect(x: 40, y: 300, width: 500, height: 480))] as [(Int, CGRect?)] {
            let doc = document(prepare: { p in
                p.page(at: 1)!.rotation = rot
                if let crop { p.page(at: 1)!.setBounds(crop, for: .cropBox) }
            }) { c in
                ("Bellman equation" as NSString).draw(at: CGPoint(x: 100, y: 150), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
            }
            let hits = await withCheckedContinuation { k in doc.renderer.search("bellman") { k.resume(returning: $0) } }
            XCTAssertEqual(hits.map(\.page).sorted(), [0, 1], "rotation \(rot)")
            guard let hit = hits.first(where: { $0.page == 1 }), let r = hit.rects.first else { return XCTFail() }
            XCTAssertEqual(hit.match.lowercased(), "bellman"); XCTAssertTrue(hit.after.contains("equation"))
            // Dark pixels must be inside the rect, and none just outside its box in the empty direction.
            let img: CGImage = doc.renderer.queue.sync { doc.renderer.render(page: 1, layers: [], rect: r, scale: 4)! }
            XCTAssertFalse(Pixels(img).allWhite, "rotation \(rot): nothing drawn where the hit claims to be")
            let clear = r.offsetBy(dx: rot % 180 == 0 ? 0 : r.width * 2, dy: rot % 180 == 0 ? r.height * 2 : 0)
            let off: CGImage = doc.renderer.queue.sync { doc.renderer.render(page: 1, layers: [], rect: clear, scale: 2)! }
            XCTAssertTrue(Pixels(off).allWhite)
        }
    }

    func testSearchIgnoresEmptyAndMissing() async {
        let doc = document()
        for q in ["", " ", "a", "zzzz"] {
            let hits = await withCheckedContinuation { k in doc.renderer.search(q) { k.resume(returning: $0) } }
            XCTAssertTrue(hits.isEmpty)
        }
    }

    func testExportKeepsTextAndDrawsVisibleInkOnly() throws {
        let doc = document(prepare: { $0.page(at: 1)!.rotation = 90 }) { c in
            ("Selectable words" as NSString).draw(at: CGPoint(x: 300, y: 600), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
        }
        doc.title = "Lecture 3/4: intro"
        doc.add(pen([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)], color: .hex(0xFF0000), width: 30), page: 0)
        doc.add(pen([CGPoint(x: 100, y: 400), CGPoint(x: 300, y: 400)], color: .hex(0x0000FF), width: 30), page: 1)
        doc.addLayer()
        doc.add(pen([CGPoint(x: 100, y: 200), CGPoint(x: 300, y: 200)], color: .hex(0x00AA00), width: 30), page: 0)
        doc.toggleLayer(doc.activeLayerID)
        let source = try Data(contentsOf: doc.folder.appendingPathComponent("source.pdf"))
        let url = try doc.exportAnnotated()
        made.append(url)
        let out = try XCTUnwrap(PageRenderer(url: url))
        XCTAssertEqual(out.pageCount, 2)
        XCTAssertEqual(out.pageSize(1), CGSize(width: 800, height: 600))
        XCTAssertTrue(out.pdf.page(at: 0)!.string!.contains("Selectable words"))
        func px(_ i: Int) -> Pixels { Pixels(out.queue.sync { out.render(page: i, layers: [], rect: CGRect(origin: .zero, size: out.pageSize(i)), scale: 1)! }) }
        let a = px(0), b = px(1)
        XCTAssertGreaterThan(a.at(200 / 600, 100 / 800).r, 200); XCTAssertLessThan(a.at(200 / 600, 100 / 800).g, 60)
        XCTAssertTrue(a.isWhite(200 / 600, 200 / 800), "hidden layer left out")
        XCTAssertGreaterThan(b.at(200 / 800, 400 / 600).b, 200); XCTAssertLessThan(b.at(200 / 800, 400 / 600).r, 60)
        XCTAssertEqual(try Data(contentsOf: doc.folder.appendingPathComponent("source.pdf")), source)
    }
}
