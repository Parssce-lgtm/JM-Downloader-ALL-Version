import SwiftUI
import CoreImage


enum ReaderMode: String, CaseIterable {
    case vertical = "连续滚动", forward = "从左向右", reverse = "从右向左"
}

struct ReaderOptions: View {
    @AppStorage("readerMode") private var mode = ReaderMode.vertical
    @AppStorage("readerSpread") private var spread = false
    @AppStorage("readerAutoSpeed") private var speed = 42.0
    @AppStorage("readerTrim") private var trim = false
    @AppStorage("readerEnhance") private var enhance = false
    @AppStorage("readerContrast") private var contrast = 1.0
    @AppStorage("readerScrub") private var scrub = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section(tr("翻页方式")) {
                    Picker(tr("翻页方式"), selection: $mode) {
                        ForEach(ReaderMode.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                    }.pickerStyle(.inline).labelsHidden()
                    Toggle(tr("横屏双页"), isOn: $spread)
                    Toggle(tr("长按右侧滑动选页"), isOn: $scrub)
                }
                Section(tr("自动滚动速度")) {
                    Slider(value: $speed, in: 12...140, step: 2)
                    Text("\(Int(speed)) pt/s").monospacedDigit().font(.caption)
                }
                Section(tr("画面")) {
                    Toggle(tr("自动去白边"), isOn: $trim)
                    Toggle(tr("降噪与锐化"), isOn: $enhance)
                    HStack {
                        Text(tr("对比度"))
                        Slider(value: $contrast, in: 0.75...1.5, step: 0.05)
                        Text(contrast, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                    Button(tr("重置")) { trim = false; enhance = false; contrast = 1 }
                }
            }
            .settingsSwitchTint().navigationTitle(tr("阅读设置")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
        }
    }
}

struct ReaderImageOptions: Equatable, Sendable {
    let trim: Bool
    let enhance: Bool
    let contrast: Double

    func process(_ image: CGImage, using context: CIContext) -> CGImage {
        let cropped = trim ? trimmed(image) : image
        guard enhance || contrast != 1 else { return cropped }
        var input = CIImage(cgImage: cropped)
        let bounds = input.extent
        if enhance {
            input = input.clampedToExtent()
                .applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.018, "inputSharpness": 0.3])
                .applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.4])
        }
        if contrast != 1 {
            input = input.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: contrast])
        }
        return context.createCGImage(input, from: bounds) ?? cropped
    }

    // Measure a low-resolution grayscale copy. Keep a margin and reject aggressive
    // crops on title pages or pages with sparse line art.
    private func trimmed(_ image: CGImage) -> CGImage {
        let side = 192
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let samples = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var x0 = side, y0 = side, x1 = -1, y1 = -1
        for y in 0..<side {
            for x in 0..<side where samples[y * side + x] < 242 {
                x0 = min(x0, x); x1 = max(x1, x)
                y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        guard x1 - x0 > side / 2, y1 - y0 > side / 2 else { return image }
        let dx = CGFloat(image.width) / CGFloat(side), dy = CGFloat(image.height) / CGFloat(side)
        let crop = CGRect(x: CGFloat(max(0, x0 - 2)) * dx, y: CGFloat(max(0, y0 - 2)) * dy,
                          width: CGFloat(min(side, x1 + 3) - max(0, x0 - 2)) * dx,
                          height: CGFloat(min(side, y1 + 3) - max(0, y0 - 2)) * dy)
        return image.cropping(to: crop.integral) ?? image
    }
}

// Drive only the scroll view's offset. No SwiftUI timer or per-frame state publication.
struct ReaderAutoScroll: UIViewRepresentable {
    let speed: Double
    @Binding var running: Bool
    func makeUIView(context: Context) -> UIView { UIView() }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func updateUIView(_ view: UIView, context: Context) {
        let control = context.coordinator
        control.anchor = view
        control.speed = CGFloat(speed)
        control.stopAction = { running = false }
        if running { control.start() } else { control.stop() }
    }
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator: NSObject {
        weak var anchor: UIView?
        weak var scroll: UIScrollView?
        var stopAction: (() -> Void)?
        var speed: CGFloat = 0
        private var link: CADisplayLink?
        private var previous: CFTimeInterval = 0
        private var position: CGFloat?
        func start() {
            guard link == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            self.link = link
            link.add(to: .main, forMode: .common)
        }
        func stop() {
            link?.invalidate()
            link = nil; previous = 0; position = nil; scroll = nil
        }
        @objc private func tick(_ link: CADisplayLink) {
            if scroll == nil {
                var ancestor = anchor?.superview
                while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
                scroll = ancestor as? UIScrollView
            }
            guard let scroll, scroll.window != nil, !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating else {
                stop(); stopAction?(); return
            }
            let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            guard scroll.contentOffset.y + 0.5 < end else { stop(); stopAction?(); return }
            let delta = previous == 0 ? 0 : min(0.05, link.timestamp - previous)
            previous = link.timestamp
            let y = min(end, (position ?? scroll.contentOffset.y) + speed * CGFloat(delta))
            position = y
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
    }
}

struct ReaderScrubber: ViewModifier {
    let document: ReaderDocument
    let renderer: PDFReaderRenderer
    let count: Int
    let jump: (Int) -> Void
    @AppStorage("readerScrub") private var enabled = true
    @GestureState private var preview: Int?

    private func page(at y: CGFloat, length: CGFloat) -> Int {
        min(count - 1, max(0, Int(y / length * CGFloat(count))))
    }

    func body(content: Content) -> some View {
        content.overlay {
            if enabled && count > 1 {
                GeometryReader { geo in
                    let length = max(1, geo.size.height)
                    let drag = LongPressGesture(minimumDuration: 0.4, maximumDistance: 10)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .updating($preview) { value, index, _ in
                            if case .second(true, let movement?) = value {
                                index = page(at: movement.location.y, length: length)
                            }
                        }
                        .onEnded { value in
                            if case .second(true, let movement?) = value {
                                jump(page(at: movement.location.y, length: length))
                            }
                        }

                    // Only the gesture target is narrow. Neither the thumbnail nor the
                    // labels inherit that proposal, even with large Dynamic Type.
                    Color.clear.frame(width: 22, height: length)
                        .contentShape(Rectangle()).gesture(drag)
                        .position(x: geo.size.width - 11, y: length / 2)
                        .accessibilityHidden(true)
                    if let preview {
                        let x = geo.size.width - 12
                        let offset = CGFloat(preview) / CGFloat(count - 1)
                        let thumb = 8 + max(0, length - 16) * offset
                        let height = min(214, length)
                        let width = min(156, max(80, geo.size.width - 44))
                        let center = min(max(height / 2, thumb), length - height / 2)
                        Group {
                            Capsule().fill(.regularMaterial).frame(width: 6, height: length)
                                .position(x: x, y: length / 2)
                            Circle().fill(.primary).frame(width: 14, height: 14)
                                .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                                .position(x: x, y: thumb)
                            ScrubPreview(document: document, renderer: renderer, index: preview, count: count,
                                         width: width, height: height)
                                .position(x: x - 18 - width / 2, y: center)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .padding(.vertical, 52)
            }
        }
    }
}

private struct ScrubPreview: View {
    let document: ReaderDocument
    let renderer: PDFReaderRenderer
    let index: Int
    let count: Int
    let width: CGFloat
    let height: CGFloat
    @State private var rendered: (page: Int, image: CGImage)?

    var body: some View {
        let label = String(format: tr("第 %ld 页"), index + 1)
        let total = String(format: tr("共 %ld 页"), count)
        VStack(spacing: 4) {
            if height >= 118 {
                Group {
                    if let rendered, rendered.page == index {
                        Image(decorative: rendered.image, scale: 1).resizable().scaledToFit()
                    } else {
                        Image(systemName: "book.closed").foregroundStyle(.secondary)
                    }
                }
                .frame(width: width - 20, height: height - 76)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            Text(verbatim: label).font(.headline).monospacedDigit()
            Text(verbatim: total).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.55)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(width: width - 16)
        .frame(width: width, height: height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.12)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label + " · " + total)
        .accessibilityIdentifier("readerScrubPreview")
        .task(id: index) {
            guard height >= 118 else { return }
            do {
                // The page counter follows every change. Only decode a thumbnail
                // when the finger has stayed on its page for a few frames.
                try await Task.sleep(nanoseconds: document.isOnline ? 170_000_000 : 48_000_000)
                let image = try await document.image(at: index, width: 260, using: renderer)
                try Task.checkCancellation()
                rendered = (index, image)
            } catch { /* The page number and navigation remain available. */ }
        }
    }
}

struct ReaderBitmap: View {
    let document: ReaderDocument
    let page: Int
    let renderer: PDFReaderRenderer
    let options: ReaderImageOptions
    var continuousWidth: CGFloat?
    var viewportHeight: CGFloat?
    let ratio: CGFloat
    @State private var visible = false
    @State private var loadedRatio: CGFloat?
    @State private var retry = 0

    private struct Request: Equatable {
        let active: Bool
        let options: ReaderImageOptions
        let retry: Int
    }
    @State private var bitmap: CGImage?
    @State private var failure: String?

    var body: some View {
        let active = !document.isOnline || viewportHeight == nil || visible
        return Group {
            if let bitmap {
                Image(decorative: bitmap, scale: 1).resizable().scaledToFit().comicImageBrightness()
            } else if let failure {
                VStack(spacing: 12) {
                    Text(tr(failure)).font(.caption).multilineTextAlignment(.center)
                    if document.isOnline { Button(tr("重试此页")) { retry += 1 } }
                }.padding()
            } else {
                ProgressView().tint(.primary)
            }
        }
        .frame(width: continuousWidth, height: continuousWidth.map { width in
            if options.trim, let bitmap { return width * CGFloat(bitmap.height) / CGFloat(bitmap.width) }
            return width * (loadedRatio ?? ratio)
        })
        .modifier(OnlinePageVisibility(height: document.isOnline ? viewportHeight : nil, visible: $visible))
        .task(id: Request(active: active, options: options, retry: retry)) {
            guard active else { bitmap = nil; return }
            failure = nil
            do {
                let image = try await document.image(at: page, width: 1200, using: renderer)
                try Task.checkCancellation()
                if options.trim || options.enhance || options.contrast != 1 {
                    let processed = try await renderer.enhanced(image, options: options)
                    try Task.checkCancellation()
                    bitmap = processed
                } else { bitmap = image }
                if document.isOnline, let bitmap {
                    loadedRatio = CGFloat(bitmap.height) / CGFloat(bitmap.width)
                }
            } catch is CancellationError {} catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .onDisappear { bitmap = nil }
    }
}

// Publish a boolean per row instead of recomputing the entire online reader
// on every scroll offset change. Offscreen rows retain their measured height.
private struct OnlinePageVisibility: ViewModifier {
    let height: CGFloat?
    @Binding var visible: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let height {
            content.onGeometryChange(for: Bool.self) { proxy in
                let frame = proxy.frame(in: .named("pdfViewport"))
                return frame.maxY > 0 && frame.minY < height
            } action: { visible = $0 }
        } else { content }
    }
}

extension PDFReaderRenderer {
    func enhanced(_ image: CGImage, options: ReaderImageOptions) throws -> CGImage {
        try Task.checkCancellation()
        return options.process(image, using: processingContext)
    }
}
