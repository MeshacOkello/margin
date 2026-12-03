import PDFKit
import UIKit

struct TextHit: Identifiable, Equatable {
    let id = UUID()
    let page: Int
    /// Page space, one rect per line the match spans.
    let rects: [CGRect]
    let before: String, match: String, after: String
}

extension PageRenderer {
    /// PDF user space -> page space (crop box, rotation applied, top-left origin, y down).
    func toPageSpace(_ i: Int) -> CGAffineTransform {
        guard let p = pdf.page(at: i) else { return .identity }
        return p.transform(for: .cropBox).concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: pageSize(i).height))
    }

    /// Finds printed text. Runs on the render queue because PDFKit isn't safe to use from two threads at once.
    func search(_ text: String, limit: Int = 200, done: @escaping ([TextHit]) -> Void) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count > 1 else { done([]); return }
        queue.async { [self] in
            let hits = pdf.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive]).prefix(limit).compactMap { s -> TextHit? in
                guard let p = s.pages.first else { return nil }
                let i = pdf.index(for: p), t = toPageSpace(i)
                let rects = s.selectionsByLine().compactMap { l -> CGRect? in
                    guard l.pages.first == p else { return nil }
                    let r = l.bounds(for: p).applying(t)
                    return r.isNull || r.isEmpty ? nil : r
                }
                guard !rects.isEmpty else { return nil }
                let whole = (p.string ?? "") as NSString
                let range = s.numberOfTextRanges(on: p) > 0 ? s.range(at: 0, on: p) : NSRange(location: NSNotFound, length: 0)
                guard range.location != NSNotFound, NSMaxRange(range) <= whole.length else {
                    return TextHit(page: i, rects: rects, before: "", match: s.string ?? q, after: "")
                }
                let a = max(0, range.location - 30), z = min(whole.length, NSMaxRange(range) + 50)
                func clean(_ x: String) -> String { x.replacingOccurrences(of: "\n", with: " ") }
                var before = clean(whole.substring(with: NSRange(location: a, length: range.location - a)))
                if a > 0, let gap = before.firstIndex(of: " ") { before = String(before[before.index(after: gap)...]) } // start at a whole word
                return TextHit(page: i, rects: rects, before: before,
                               match: clean(whole.substring(with: range)), after: clean(whole.substring(with: NSRange(location: NSMaxRange(range), length: z - NSMaxRange(range)))))
            }
            DispatchQueue.main.async { done(Array(hits)) }
        }
    }

    /// A flattened copy: the original pages stay vector, visible ink is drawn on top. The source file is not touched.
    func exportPDF(to url: URL, strokes: [[[Stroke]]]) throws {
        try queue.sync {
            let r = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageCount > 0 ? pageSize(0) : .zero))
            try r.writePDF(to: url) { c in
                for i in 0..<pageCount {
                    c.beginPage(withBounds: CGRect(origin: .zero, size: pageSize(i)), pageInfo: [:])
                    drawPDF(page: i, in: c.cgContext)
                    for layer in strokes[i] { for s in layer { InkDrawing.draw(s, in: c.cgContext) } }
                }
            }
        }
    }
}
