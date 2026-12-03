import UIKit

/// Turns a lasso into the image the AI sees.
///
/// Inputs are the document model and the lasso, both in page space. There is deliberately no parameter for
/// zoom, scroll offset or screen scale, so the same lasso always yields the same bytes.
enum SelectionCapture {
    /// Enough for a full page of small print, and well under the API's request size limit.
    static let maxEdge: CGFloat = 2576
    static let maxPixels: CGFloat = 3_750_000
    /// Density cap, in pixels across a full page width, so a tiny circled symbol is sharp without being absurd.
    static let maxPageWidthPixels: CGFloat = 9600
    /// Upsample very small selections so they are never sent as a thumbnail.
    static let minEdge: CGFloat = 480

    struct Result: Equatable {
        let png: Data
        let pixelSize: CGSize
        let pageRect: CGRect
        let page: Int
    }

    static func rect(for lasso: Lasso, pageSize: CGSize) -> CGRect {
        lasso.path.boundingBoxOfPath.intersection(CGRect(origin: .zero, size: pageSize))
    }

    static func scale(for rect: CGRect, pageSize: CGSize) -> CGFloat {
        let long = max(rect.width, rect.height)
        guard long > 0 else { return 1 }
        let density = max(maxPageWidthPixels / max(pageSize.width, pageSize.height), minEdge / long)
        let fit = (maxEdge - 1) / long
        let area = sqrt((maxPixels - 10_000) / (rect.width * rect.height))
        return min(density, fit, area)
    }

    /// `layers`: strokes of each VISIBLE layer on this page, bottom to top.
    static func capture(lasso: Lasso, layers: [[Stroke]], renderer: PageRenderer) -> Result? {
        let size = renderer.pageSize(lasso.page)
        let r = rect(for: lasso, pageSize: size)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        let k = scale(for: r, pageSize: size)
        let img = renderer.queue.sync {
            renderer.render(page: lasso.page, layers: layers, rect: r, scale: k, clip: lasso.path)
        }
        guard let img, let png = UIImage(cgImage: img).pngData() else { return nil }
        return Result(png: png, pixelSize: CGSize(width: img.width, height: img.height), pageRect: r, page: lasso.page)
    }
}
