import Foundation
import CoreGraphics
import PDFKit
import CoreImage

enum PDFReaderViewport {
    static func isCenter(_ point: CGPoint, size: CGSize) -> Bool {
        CGRect(origin: .zero, size: size)
            .insetBy(dx: size.width * 0.25, dy: size.height * 0.30)
            .contains(point)
    }

    static func page(in frames: [Int: CGRect], viewport: CGRect, count: Int) -> Int? {
        guard count > 0, !viewport.isEmpty else { return nil }
        // A short final page can occupy less of the screen than the preceding page.
        if let last = frames[count - 1], last.intersects(viewport),
           last.maxY <= viewport.maxY + 1, last.minY >= viewport.minY {
            return count - 1
        }
        var best: Int?
        var largest: CGFloat = 0
        for (index, frame) in frames where index >= 0 && index < count {
            let height = frame.intersection(viewport).height
            if height > largest || (height == largest && height > 0 && index < (best ?? count)) {
                best = index
                largest = height
            }
        }
        return best
    }
}

// One document per open reader. Serialize Quartz access and let cancelled
// offscreen requests leave the queue before they allocate a bitmap.
actor PDFReaderRenderer {
    lazy var processingContext = CIContext(options: [.cacheIntermediates: false])
    private var document: CGPDFDocument?
    private var source: URL?
    private let images = NSCache<NSString, CGImage>()
    private let previews = NSCache<NSString, CGImage>()

    init() {
        previews.countLimit = 10
        previews.totalCostLimit = 5 * 1024 * 1024
        images.countLimit = 4
        images.totalCostLimit = 32 * 1024 * 1024
    }

    func open(_ url: URL) throws -> [CGFloat] {
        try Task.checkCancellation()
        guard let pdf = CGPDFDocument(url as CFURL), pdf.isUnlocked, pdf.numberOfPages > 0 else {
            throw JMError.message(tr("PDF 无法读取，可能已损坏或需要密码。"))
        }
        let ratios = try (1...pdf.numberOfPages).map { index -> CGFloat in
            try Task.checkCancellation()
            guard let page = pdf.page(at: index) else { throw JMError.message(tr("PDF 页面无法读取。")) }
            return try PDFPageLayout.aspectRatio(of: page)
        }
        images.removeAllObjects()
        previews.removeAllObjects()
        source = url
        document = pdf
        return ratios
    }

    func image(url: URL, index: Int, width: Int) throws -> CGImage {
        try Task.checkCancellation()
        guard url == source, let document, index >= 0, index < document.numberOfPages else {
            throw JMError.message(tr("PDF 页面无法读取。"))
        }
        let cache = width <= 320 ? previews : images
        let key = "\(index):\(width)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        return try autoreleasepool {
            guard let page = document.page(at: index + 1) else { throw JMError.message(tr("PDF 页面无法读取。")) }
            let ratio = try PDFPageLayout.aspectRatio(of: page)
            let w = max(1, Int(min(CGFloat(width), 6000 / ratio)))
            let h = max(1, Int(min(6000, CGFloat(w) * ratio)))
            guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw JMError.message(tr("无法创建 PDF 页面预览。"))
            }
            let bounds = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            try Task.checkCancellation()
            guard let image = context.makeImage() else { throw JMError.message(tr("PDF 页面绘制失败。")) }
            cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
            return image
        }
    }
}

enum PDFPageLayout {
    static func aspectRatio(of page: CGPDFPage) throws -> CGFloat {
        let box = page.getBoxRect(.cropBox)
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else {
            throw JMError.message(tr("PDF 页面尺寸无效。"))
        }
        let ratio = page.rotationAngle % 180 == 0 ? box.height / box.width : box.width / box.height
        guard ratio.isFinite, ratio > 0 else { throw JMError.message(tr("PDF 页面尺寸无效。")) }
        return ratio
    }
    static func aspectRatios(url: URL) async throws -> [CGFloat] {
        try await PDFReaderRenderer().open(url)
    }
    static func image(url: URL, page index: Int, width: Int) async throws -> CGImage {
        try await Task.detached(priority: .userInitiated) {
            guard let document = PDFDocument(url: url), !document.isLocked,
                  let page = document.page(at: index), let reference = page.pageRef else {
                throw JMError.message(tr("PDF 无法读取，可能已损坏或需要密码。"))
            }
            let ratio = try aspectRatio(of: reference)
            let pixelWidth = max(1, Int(min(CGFloat(width), 6000 / ratio)))
            let pixelHeight = max(1, Int(min(6000, CGFloat(pixelWidth) * ratio)))
            let size = CGSize(width: pixelWidth, height: pixelHeight)
            guard let image = page.thumbnail(of: size, for: .cropBox).cgImage else {
                throw JMError.message(tr("PDF 页面绘制失败。"))
            }
            if image.width == pixelWidth && image.height == pixelHeight { return image }
            // Keep the display bitmap bounded even when the framework returns
            // a thumbnail at the device's backing scale.
            guard let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw JMError.message(tr("无法创建 PDF 页面预览。"))
            }
            context.draw(image, in: CGRect(origin: .zero, size: size))
            guard let resized = context.makeImage() else { throw JMError.message(tr("PDF 页面绘制失败。")) }
            return resized
        }.value
    }

}
