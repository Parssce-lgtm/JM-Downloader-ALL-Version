#if DEBUG
import UIKit

extension AppStore {
    func loadUIFixture() {
        account = "preview"
        clients[account] = FixtureAPI()
        preferences.tagBlacklist = "AI"
        if ProcessInfo.processInfo.arguments.contains("--light-fixture") { preferences.appearance = "浅色" }
        if ProcessInfo.processInfo.arguments.contains("--dark-fixture") { preferences.appearance = "深色" }
        if ProcessInfo.processInfo.arguments.contains("--pdf-category-fixture") {
            preferences.thumbnailPreviewEnabled = true
            try? pdfLibrary.updateArrangement { $0.categorizes = true }
            try? FileManager.default.createDirectory(at: DiskStore.documents, withIntermediateDirectories: true)
            for index in 1...17 {
                let title = String(format: "展开检查 %02d", index)
                let url = DiskStore.documents.appendingPathComponent("\(title) [JMComic \(94000 + index)].pdf")
                var bounds = CGRect(x: 0, y: 0, width: 240, height: 360)
                let metadata: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextKeywords: index <= 15 ? ["展开检查"] : []]
                if let writer = CGContext(url as CFURL, mediaBox: &bounds, metadata as CFDictionary) {
                    writer.beginPDFPage(nil)
                    writer.setFillColor([UIColor.systemPink, .systemGreen, .systemOrange][index % 3].cgColor)
                    writer.fill(bounds)
                    writer.setFillColor(UIColor.white.cgColor)
                    writer.fill(CGRect(x: 30, y: 30, width: 180, height: 40))
                    writer.endPDFPage(); writer.closePDF()
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--pdf-menu-fixture") {
            if ProcessInfo.processInfo.arguments.contains("--reset-pdf-menu-fixture") {
                try? FileManager.default.createDirectory(at: DiskStore.documents, withIntermediateDirectories: true)
                for (title, id) in [("本地保留检查", "91001"), ("本地删除检查", "91002"), ("本地组合检查", "91003")] {
                    let url = DiskStore.documents.appendingPathComponent("\(title) [JMComic \(id)].pdf")
                    var bounds = CGRect(x: 0, y: 0, width: 240, height: 360)
                    if let writer = CGContext(url as CFURL, mediaBox: &bounds, [kCGPDFContextTitle: title] as CFDictionary) {
                        writer.beginPDFPage(nil); writer.setFillColor(UIColor.systemBlue.cgColor)
                        writer.fill(bounds); writer.endPDFPage(); writer.closePDF()
                    }
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--pdf-reader-fixture") {
            let url = DiskStore.documents.appendingPathComponent("连续阅读检查 [JMComic 90001].pdf")
            try? FileManager.default.createDirectory(at: DiskStore.documents, withIntermediateDirectories: true)
            var media = CGRect(x: 0, y: 0, width: 240, height: 360)
            if let context = CGContext(url as CFURL, mediaBox: &media, [kCGPDFContextTitle: "连续阅读检查"] as CFDictionary) {
                let standard = [CGSize(width: 240, height: 360), CGSize(width: 240, height: 480),
                                CGSize(width: 360, height: 240), CGSize(width: 240, height: 360)]
                let sizes = ProcessInfo.processInfo.arguments.contains("--pdf-resume-fixture")
                    ? Array(repeating: standard[0], count: 12) : standard
                for (index, size) in sizes.enumerated() {
                    var bounds = CGRect(origin: .zero, size: size)
                    let box = Data(bytes: &bounds, count: MemoryLayout<CGRect>.size)
                    context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
                    let colors: [UIColor] = ProcessInfo.processInfo.arguments.contains("--pdf-contrast-fixture")
                        ? [.white, .black, .white, .black] : [.systemRed, .systemGreen, .systemBlue, .systemYellow]
                    context.setFillColor(colors[index % colors.count].cgColor)
                    context.fill(bounds)
                    context.endPDFPage()
                }
                context.closePDF()
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--menu-progress-fixture") {
            Task { [weak self] in
                // Let the UI test open the native menu before changing progress.
                try? await Task.sleep(for: .seconds(8))
                guard let self else { return }
                for burst in 0..<3 {
                    if burst > 0 { try? await Task.sleep(for: .seconds(8)) }
                    self.refreshing = true; self.recommending = true
                    for value in 1...20 {
                        self.favoriteLoad = .init(stage: "收藏加载检查", fraction: Double(value) / 20, completed: value, total: 20)
                        self.recommendationLoad = .init(stage: "推荐加载检查", fraction: Double(value) / 20, completed: value, total: 20)
                        if let id = self.jobs.last?.id { self.change(id) { $0.message = "进度检查 \(value)" } }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    self.refreshing = false; self.recommending = false
                }
            }
        }
        var comics = [Comic(id: "10001", title: "已保存的漫画", folders: ["默认收藏"]),
                      Comic(id: "10002", title: "正在下载的漫画", folders: ["默认收藏"]),
                      Comic(id: "10003", title: "等待继续的漫画", folders: ["默认收藏"])]
        if ProcessInfo.processInfo.arguments.contains("--long-library-fixture") {
            comics += (4...75).map { Comic(id: "\(10000 + $0)", title: "列表漫画 \($0)", folders: ["默认收藏"]) }
        }
        libraries[account] = Library(favorites: comics)
        if ProcessInfo.processInfo.arguments.contains("--legacy-blacklist-fixture") {
            libraries[account]?.excluded = [comics[0]]
            libraries[account]?.hiddenComicKeys = [DownloadCatalog.key(comics[0]), DownloadCatalog.key(comics[2])]
            libraries[account]?.hiddenComics = [comics[2]]
            libraries[account]?.dislikedComicKeys = [DownloadCatalog.key(comics[0])]
        }
        if ProcessInfo.processInfo.arguments.contains("--favorite-loading-fixture") { libraries[account]?.favorites = [] }
        jobs = [DownloadJob(owner: account, comic: comics[0], state: .completed),
                DownloadJob(owner: account, comic: comics[2], state: .paused),
                DownloadJob(owner: account, comic: comics[1], state: .downloading)]
        if ProcessInfo.processInfo.arguments.contains("--mixed-download-states-fixture") {
            let page = PageAsset(url: URL(string: "https://fixture.invalid/image")!, chapterID: "0", filename: "image", scrambleID: Int.max)
            jobs.append(DownloadJob(owner: account, comic: Comic(id: "10004", title: "正在生成 PDF 的漫画"),
                state: .exporting, pages: Array(repeating: page, count: 40), finished: Set(0..<40), renderedPages: 10))
            jobs.append(DownloadJob(owner: account, comic: Comic(id: "10005", title: "正在读取章节的漫画"), state: .preparing))
            jobs.append(DownloadJob(owner: account, comic: Comic(id: "10006", title: "新开始下载的漫画"), state: .downloading))
        }
        if ProcessInfo.processInfo.arguments.contains("--thumbnail-layout-fixture"), comics.count > 4 {
            let page = PageAsset(url: URL(string: "https://fixture.invalid/image")!, chapterID: "0", filename: "image", scrambleID: Int.max)
            jobs[2].pages = Array(repeating: page, count: 4)
            jobs[2].finished = [0]
            jobs.append(DownloadJob(owner: account, comic: comics[3], state: .exporting,
                                    pages: Array(repeating: page, count: 4), finished: Set(0..<4), renderedPages: 1))
        }
        loadRecommendations(silently: true)
        if ProcessInfo.processInfo.arguments.contains("--favorite-loading-fixture") { refreshFavorites(silently: true) }
        if ProcessInfo.processInfo.arguments.contains("--progress-stress-fixture"), let id = jobs.last?.id {
            let page = PageAsset(url: URL(string: "https://fixture.invalid/image")!, chapterID: "0", filename: "image", scrambleID: Int.max)
            change(id) { $0.state = .exporting; $0.pages = Array(repeating: page, count: 3000); $0.finished = Set(0..<3000) }
            log("正在生成 PDF，图片缓存已保留")
            Task { [weak self] in
                for count in 1...1200 {
                    try? await Task.sleep(for: .milliseconds(25))
                    guard let self, self.jobs.first(where: { $0.id == id })?.state == .exporting else { return }
                    self.change(id) { $0.renderedPages = count }
                }
            }
        }
        Task {
            for (index, comic) in comics.enumerated() {
                let data = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 120)).pngData { context in
                    [UIColor.systemBlue, .systemOrange, .systemGreen][index % 3].setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 90, height: 120))
                }
                try? await CoverCache.shared.insert(data, key: DownloadCatalog.key(comic))
            }
        }
    }
}
private actor FixtureAPI: ComicAPI {
    func login(username: String, password: String) async throws { }
    func favorites() async throws -> [Comic] { [] }
    func favorites(progress: @escaping LibraryProgressHandler) async throws -> [Comic] {
        if ProcessInfo.processInfo.arguments.contains("--favorite-loading-fixture") {
            await progress(.step("读取收藏分页", 4, 20))
            try await Task.sleep(for: .seconds(90))
        }
        return []
    }
    func search(_ query: String, page: Int) async throws -> [Comic] {
        guard page == 1 else { return [] }
        if ProcessInfo.processInfo.arguments.contains("--slow-search-fixture") {
            try await Task.sleep(for: .seconds(40))
            return [Comic(id: "30001", title: "slow 漫画", tagsVerified: true)]
        }
        let rows = [Comic(id: "20001", title: "主动搜索的 AI 漫画", tags: ["AI绘图", "剧情"], tagsVerified: true),
                    Comic(id: "20002", title: "仅含一个标签的漫画", tags: ["AI绘图扩展", "校园"], tagsVerified: true),
                    Comic(id: "10001", title: "已保存的漫画")]
        return rows.filter { ComicSearchQuery.matchesText($0, query) }
    }
    func recommendations(from favorites: [Comic]) async throws -> [Comic] {
        if ProcessInfo.processInfo.arguments.contains("--recommendation-loading-fixture") {
            try await Task.sleep(for: .seconds(30))
        }
        if ProcessInfo.processInfo.arguments.contains("--recommendation-failure-fixture") { throw JMError.authenticationExpired }
        if ProcessInfo.processInfo.arguments.contains("--recommendation-offline-fixture") { throw URLError(.timedOut) }
        return favorites
    }
    func recommendations(from favorites: [Comic], sort: RecommendationSort, preferredTags: [String], blacklist: [String], progress: @escaping LibraryProgressHandler, results: @escaping LibraryResultsHandler) async throws -> [Comic] {
        if ProcessInfo.processInfo.arguments.contains("--recommendation-stream-fixture") {
            await results(favorites)
            await progress(.step("核验推荐漫画", 2, 10, from: 0.55))
            try await Task.sleep(for: .seconds(90))
            return favorites
        }
        return try await recommendations(from: favorites)
    }
    func manifest(for comic: Comic) async throws -> [PageAsset] { [] }
}
#endif
