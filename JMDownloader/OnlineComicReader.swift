import SwiftUI
import Foundation
import CoreGraphics
import CryptoKit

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
                        Text(tr(failure)).multilineTextAlignment(.center)
                        Button(tr("重试")) { retry += 1 }
                    }.padding()
                } else if pages.isEmpty { ProgressView(tr("正在加载…")).tint(.primary) }
                else {
                    GeometryReader { geometry in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(pages.indices, id: \.self) { index in
                                    OnlinePageView(page: pages[index], index: index, comic: comic,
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
                                .keys
                            let next = Set(visible)
                            if next != visiblePages { visiblePages = next }
                        }
                    }.accessibilityIdentifier("onlineComicReader")
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
                .navigationTitle(comic.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
                .task(id: retry) { await load() }
        }.preferredColorScheme(store.preferences.colorScheme).tint(.primary)
            .presentationDragIndicator(.visible)
    }
    @MainActor private func load() async {
        failure = nil
        guard let owner = store.accountForComics(on: comic.source), let api = store.clients[owner] else {
            failure = tr("请先登录该漫画所属平台。"); return
        }
        do {
            let cache = OnlinePageLoader.shared
            let generation = await cache.generation
            if let cached = await cache.manifest(for: comic, owner: owner) {
                try Task.checkCancellation()
                pages = cached
                return
            }
            let result: [PageAsset]
            do { result = try await api.manifest(for: comic) }
            catch JMError.authenticationExpired {
                let renewed = try await store.renewSession(owner)
                result = try await renewed.manifest(for: comic)
            }
            try Task.checkCancellation()
            guard !result.isEmpty else { throw JMError.message(tr("没有可预览的图片。")) }
            await cache.saveManifest(result, for: comic, owner: owner, generation: generation)
            try Task.checkCancellation()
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
    let index: Int
    let comic: Comic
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
                        VStack { Text(tr(failure)).font(.caption); Button(tr("重试此页")) { retry += 1 } }.padding()
                    } else { ProgressView().tint(.primary) }
                }
            }
            .task(id: ImageRequest(isVisible: isVisible, retry: retry)) {
                guard isVisible else { image = nil; return }
                guard image == nil else { return }
                failure = nil
                do {
                    let result = try await OnlinePageLoader.shared.load(page, index: index, comic: comic, preferences: preferences)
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
    private(set) var generation = UUID()
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("JMDownloaderOnlinePreview", isDirectory: true)
    private let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    func clearCache() throws {
        generation = UUID()
        images.removeAllObjects()
        do { try FileManager.default.removeItem(at: directory) }
        catch CocoaError.fileNoSuchFile { }
    }

    func manifest(for comic: Comic, owner: String) -> [PageAsset]? {
        let url = file("manifest:\(owner):\(DownloadCatalog.key(comic))")
        guard let data = try? Data(contentsOf: url), let pages = try? JSONDecoder().decode([PageAsset].self, from: data),
              !pages.isEmpty else { return nil }
        return pages
    }

    func saveManifest(_ pages: [PageAsset], for comic: Comic, owner: String, generation: UUID) {
        guard generation == self.generation, let data = try? JSONEncoder().encode(pages) else { return }
        save(data, at: file("manifest:\(owner):\(DownloadCatalog.key(comic))"))
    }

    func load(_ page: PageAsset, index: Int, comic: Comic, preferences: Preferences) async throws -> CGImage {
        let platform = comic.source
        let key = "page:\(DownloadCatalog.key(comic)):\(index):\(page.chapterID):\(page.filename):\(page.scrambleID)" as NSString
        let stamp = generation
        if let cached = images.object(forKey: key) { return cached }
        let cacheFile = file(key as String)
        if let data = try? Data(contentsOf: cacheFile) {
            if let image = try? Self.decodedPreview(data, page: page) {
                images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
                return image
            }
            try? FileManager.default.removeItem(at: cacheFile)
        }
        let (data, image) = try await MediaLoader.shared.load(page.url, platform: platform, preferences: preferences) { data in
            (data, try Self.decodedPreview(data, page: page))
        }
        try Task.checkCancellation()
        if stamp == generation {
            save(data, at: cacheFile)
            images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        }
        return image
    }

    private static func decodedPreview(_ data: Data, page: PageAsset) throws -> CGImage {
        let image = try ImagePipeline.decoded(data, page: page)
        let ratio = min(1, 1200 / CGFloat(image.width), 6000 / CGFloat(image.height))
        guard ratio < 1 else { return image }
        let width = max(1, Int(CGFloat(image.width) * ratio))
        let height = max(1, Int(CGFloat(image.height) * ratio))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw JMError.message(tr("图片尺寸过大。"))
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let resized = context.makeImage() else { throw JMError.message(tr("无法读取图片。")) }
        return resized
    }

    private func save(_ data: Data, at url: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func file(_ key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name)
    }
}
