import SwiftUI
import Foundation
import CoreGraphics

struct OnlineComicReader: View {
    let store: AppStore
    let comic: Comic
    @Environment(\.dismiss) private var dismiss
    @State private var pages: [PageAsset] = []
    @State private var failure: String?
    @State private var retry = 0
    @State private var visiblePages = Set<Int>()
    @Namespace private var viewport

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    VStack(spacing: 16) {
                        Text(failure).multilineTextAlignment(.center)
                        Button("重试") { retry += 1 }
                    }.padding()
                } else if pages.isEmpty { ProgressView("正在加载…") }
                else {
                    GeometryReader { geometry in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(pages.indices, id: \.self) { index in
                                    OnlinePageView(page: pages[index], platform: comic.source,
                                                   preferences: store.preferences, isVisible: visiblePages.contains(index))
                                        .background {
                                            GeometryReader { row in
                                                Color.clear.preference(key: OnlinePageBounds.self,
                                                    value: [index: row.frame(in: .named(viewport))])
                                            }
                                        }
                                }
                            }
                        }
                        .coordinateSpace(name: viewport)
                        .onPreferenceChange(OnlinePageBounds.self) { bounds in
                            let visible = bounds
                                .filter { $0.value.maxY > 0 && $0.value.minY < geometry.size.height }
                                .keys.sorted().prefix(2)
                            let next = Set(visible)
                            if next != visiblePages { visiblePages = next }
                        }
                    }.accessibilityIdentifier("onlineComicReader")
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
                .navigationTitle(comic.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
                .task(id: retry) { await load() }
        }.preferredColorScheme(store.preferences.colorScheme).tint(.primary)
            .presentationDragIndicator(.visible)
    }
    @MainActor private func load() async {
        failure = nil
        let owner = store.account
        guard let api = store.clients[owner], ComicPlatform.ofAccount(owner) == comic.source else {
            failure = "请先登录该漫画所属平台。"; return
        }
        do {
            let result: [PageAsset]
            do { result = try await api.manifest(for: comic) }
            catch JMError.authenticationExpired {
                let renewed = try await store.renewSession(owner)
                result = try await renewed.manifest(for: comic)
            }
            try Task.checkCancellation()
            guard !result.isEmpty else { throw JMError.message("没有可预览的图片。") }
            pages = result
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct OnlinePageBounds: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { _, next in next }
    }
}

private struct OnlinePageView: View {
    let page: PageAsset
    let platform: ComicPlatform
    let preferences: Preferences
    let isVisible: Bool
    @State private var image: CGImage?
    @State private var aspect: CGFloat = 0.7
    @State private var failure: String?
    @State private var retry = 0

    private struct ImageRequest: Equatable {
        let isVisible: Bool
        let retry: Int
    }

    var body: some View {
        Color.clear.aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if isVisible {
                    if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().comicImageBrightness() }
                    else if let failure {
                        VStack { Text(failure).font(.caption); Button("重试此页") { retry += 1 } }.padding()
                    } else { ProgressView() }
                }
            }
            .task(id: ImageRequest(isVisible: isVisible, retry: retry)) {
                guard isVisible else { image = nil; return }
                guard image == nil else { return }
                failure = nil
                do {
                    let result = try await OnlinePageLoader.shared.load(page, platform: platform, preferences: preferences)
                    try Task.checkCancellation()
                    aspect = CGFloat(result.width) / CGFloat(result.height)
                    image = result
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
            .onDisappear { image = nil }
    }
}

// Independent ephemeral media session: no account cookies, download jobs or PDF writes.
actor OnlinePageLoader {
    static let shared = OnlinePageLoader()
    private var cacheGeneration = UUID()
    private let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 2
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 3
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()
    func clearCache() {
        cacheGeneration = UUID()
        images.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    func load(_ page: PageAsset, platform: ComicPlatform, preferences: Preferences) async throws -> CGImage {
        let key = "\(platform.rawValue):\(page.url.absoluteString):\(page.chapterID):\(page.filename):\(page.scrambleID)" as NSString
        let generation = cacheGeneration
        if let cached = images.object(forKey: key) { return cached }
        let urls = platform == .picacg ? MediaRequest.picaURLs(page.url) : [page.url]
        var lastError: Error = JMError.message("无法加载图片。")
        for url in urls {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: MediaRequest.make(url: url, platform: platform, preferences: preferences))
                guard let response = response as? HTTPURLResponse else { throw JMError.message("图片响应无效。") }
                guard (200..<300).contains(response.statusCode) else { throw ImageHTTPError(status: response.statusCode) }
                try Task.checkCancellation()
                let image = try ImagePipeline.decoded(data, page: page)
                // Bound the size of each decoded image while preserving its aspect ratio.
                let ratio = min(1, 1200 / CGFloat(image.width), 6000 / CGFloat(image.height))
                guard ratio < 1 else {
                    if generation == cacheGeneration { images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height) }
                    return image
                }
                let width = max(1, Int(CGFloat(image.width) * ratio))
                let height = max(1, Int(CGFloat(image.height) * ratio))
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw JMError.message("图片尺寸过大。") }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                guard let resized = context.makeImage() else { throw JMError.message("无法读取图片。") }
                if generation == cacheGeneration { images.setObject(resized, forKey: key, cost: resized.bytesPerRow * resized.height) }
                return resized
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
                if !MediaRequest.canRetry(error) { throw error }
            }
        }
        throw lastError
    }
}
