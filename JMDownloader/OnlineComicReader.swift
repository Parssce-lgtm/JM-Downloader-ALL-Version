import SwiftUI
import Foundation
import CoreGraphics
import CryptoKit

// The two readers share controls, scrolling, page selection and image adjustments.
// Only the source of a page and the persistence namespace differ.
enum ReaderDocument: Sendable {
    case local(LocalPDF)
    case online(id: String, comic: Comic, pages: [PageAsset], preferences: Preferences)

    var id: String {
        switch self {
        case .local(let file): file.id
        case .online(let id, _, _, _): id
        }
    }

    var title: String {
        switch self {
        case .local(let file): file.title
        case .online(_, let comic, _, _): comic.title
        }
    }

    var isOnline: Bool {
        if case .online = self { return true }
        return false
    }

    func open(using renderer: PDFReaderRenderer) async throws -> [CGFloat] {
        switch self {
        case .local(let file):
            return try await renderer.open(file.url)
        case .online(_, _, let pages, _):
            // Intrinsic heights become available as visible pages load.
            return Array(repeating: 1 / 0.7, count: pages.count)
        }
    }

    func image(at index: Int, width: Int, using renderer: PDFReaderRenderer) async throws -> CGImage {
        switch self {
        case .local(let file):
            return try await renderer.image(url: file.url, index: index, width: width)
        case .online(_, let comic, let pages, let preferences):
            guard pages.indices.contains(index) else { throw JMError.message(tr("没有可预览的图片。")) }
            let image = try await OnlinePageLoader.shared.load(pages[index], index: index, comic: comic, preferences: preferences)
            try Task.checkCancellation()
            if width >= image.width { return image }
            return try OnlinePageLoader.scaled(image, width: width)
        }
    }
}

struct OnlineComicReader: View {
    let store: AppStore
    let comic: Comic
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var document: ReaderDocument?
    @State private var failure: String?
    @State private var retry = 0
    @State private var saveError: String?
    @StateObject private var reading = PDFReadingStore(url: DiskStore.root.appendingPathComponent("online-reading.json"))

    var body: some View {
        NavigationStack {
            if let document {
                ComicReader(document: document, reading: reading, startPage: nil, onSaveFailure: { saveError = $0 })
            } else {
                VStack(spacing: 16) {
                    if let failure {
                        Text(tr(failure)).multilineTextAlignment(.center)
                        Button(tr("重试")) { retry += 1 }
                        Button(tr("完成")) { dismiss() }
                    } else { ProgressView(tr("正在加载…")).tint(.primary) }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(comic.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ReaderTrailingControl(scheme: store.preferences.colorScheme ?? scheme) {
                        Menu {
                            AppButton(tr("关闭阅读"), systemImage: "xmark") { dismiss() }
                        } label: { Image(systemName: "ellipsis").foregroundStyle(.primary) }
                        .accessibilityLabel(tr("更多"))
                    }
                }
                .readerToolbarAppearance(store.preferences.colorScheme ?? scheme)
                .presentationDragIndicator(.visible)
            }
        }
        .preferredColorScheme(store.preferences.colorScheme).tint(.primary)
        .task(id: retry) { await load() }
        .onDisappear { if let saveError { store.alert = saveError } }
    }

    @MainActor private func load() async {
        guard document == nil else { return }
        failure = nil
        guard let owner = store.accountForComics(on: comic.source), let api = store.clients[owner] else {
            failure = tr("请先登录该漫画所属平台。"); return
        }
        do {
            let cache = OnlinePageLoader.shared
            let generation = await cache.generation
            let result: [PageAsset]
            if let cached = await cache.manifest(for: comic, owner: owner) {
                result = cached
            } else {
                do { result = try await api.manifest(for: comic) }
                catch JMError.authenticationExpired {
                    let renewed = try await store.renewSession(owner)
                    result = try await renewed.manifest(for: comic)
                }
                try Task.checkCancellation()
                guard !result.isEmpty else { throw JMError.message(tr("没有可预览的图片。")) }
                await cache.saveManifest(result, for: comic, owner: owner, generation: generation)
            }
            try Task.checkCancellation()
            let key = owner + "\u{0}" + DownloadCatalog.key(comic)
            let id = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            document = .online(id: id, comic: comic, pages: result, preferences: store.preferences)
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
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
        return try scaled(image, width: 1200)
    }

    static func scaled(_ image: CGImage, width limit: Int) throws -> CGImage {
        let ratio = min(1, CGFloat(limit) / CGFloat(image.width), 6000 / CGFloat(image.height))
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
