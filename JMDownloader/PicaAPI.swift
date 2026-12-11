import Foundation
import CryptoKit

actor PicaAPI: ComicAPI {
    static let apiKey = "C69BAF41DA5ABD1FFEDC6D2FEA56B"
    // Public protocol signing constant; this is not a user's credential.
    static let signingKey = #"~d}$Q7$eIni=V)9\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn"#
    private let hosts: [String]
    private var routes: RouteHealth
    private var tokenHost: String?
    private let tagCache: ComicTagCache
    private let session: URLSession
    private var token = ""

    init(preferences: Preferences, savedSession: ServiceSession? = nil, tagCache: ComicTagCache = ComicTagCache(), configuration: URLSessionConfiguration? = nil, preferredHost: String? = nil) throws {
        self.tagCache = tagCache
        hosts = try Validation.hosts(preferences.effectivePicaDomain)
        routes = RouteHealth(preferred: preferredHost ?? savedSession?.host)
        let config = configuration ?? URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        try NetworkConfiguration.apply(preferences, to: config)
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 16
        session = URLSession(configuration: config, delegate: APIRedirectGuard(), delegateQueue: nil)
        if let savedSession, savedSession.platform == .picacg, hosts.contains(savedSession.host) {
            token = savedSession.token
            tokenHost = savedSession.host
        }
    }
    func savedSession() async -> ServiceSession? {
        guard let tokenHost, !token.isEmpty else { return nil }
        return ServiceSession(platform: .picacg, host: tokenHost, token: token)
    }
    func preferredAPIHost() async -> String? { routes.preferred }

    nonisolated static func signature(route: String, method: String, time: String, nonce: String) -> String {
        let input = (route + time + nonce + method + apiKey).lowercased()
        return HMAC<SHA256>.authenticationCode(for: Data(input.utf8), using: SymmetricKey(data: Data(signingKey.utf8)))
            .map { String(format: "%02x", $0) }.joined()
    }
    nonisolated static func comicID(_ value: String) throws -> String {
        guard value.range(of: "^[a-fA-F0-9]{24}$", options: .regularExpression) != nil else {
            throw JMError.message(tr("PicACG 返回了无效漫画 ID。"))
        }
        return value
    }
    nonisolated static func mediaURL(_ media: [String: Any]) throws -> URL {
        guard let server = media["fileServer"] as? String, let path = media["path"] as? String,
              !path.isEmpty, !path.split(separator: "/").contains(".."),
              let base = URLComponents(string: server), base.scheme == "https", base.host != nil,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil else {
            throw JMError.message(tr("PicACG 图片地址无效。"))
        }
        let root = server.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: root + (root.hasSuffix("/static") ? "/" : "/static/") + path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) else {
            throw JMError.message(tr("PicACG 图片路径无效。"))
        }
        return MediaRequest.picaURLs(url)[0]
    }
    private func request(_ route: String, method: String = "GET", body: [String: Any]? = nil) async throws -> [String: Any] {
        let originalToken = token
        let issuingHost = tokenHost
        var lastError: Error = JMError.message(tr("无法连接 PicACG API。"))
        for host in routes.ordered(hosts) {
            try Task.checkCancellation()
            do {
                let result = try await request(route, method: method, body: body, host: host,
                                               authorization: host == issuingHost ? originalToken : "")
                if host != issuingHost && !originalToken.isEmpty { throw JMError.authenticationExpired }
                routes.succeeded(host)
                return result
            } catch JMError.authenticationExpired {
                if host != issuingHost && !originalToken.isEmpty { routes.succeeded(host) }
                throw JMError.authenticationExpired
            } catch let failure as RouteResponseError {
                routes.failed(host)
                lastError = failure.error
            } catch let error as URLError {
                if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
                routes.failed(host)
                lastError = JMError.message("PicACG API \(host)：" + NetworkFailure.describe(error))
            }
        }
        throw lastError
    }

    private struct RouteResponseError: Error {
        let error: JMError
    }

    private func request(_ route: String, method: String, body: [String: Any]?, host: String,
                         authorization: String) async throws -> [String: Any] {
        guard let url = URL(string: "https://\(host)/\(route)") else { throw JMError.message(tr("PicACG API 地址无效。")) }
        let time = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 8
        let headers = ["api-key": Self.apiKey, "accept": "application/vnd.picacomic.com.v1+json",
                       "app-channel": "3", "time": time, "nonce": nonce,
                       "signature": Self.signature(route: route, method: method, time: time, nonce: nonce),
                       "app-version": "2.2.1.3.3.4", "app-build-version": "45", "app-uuid": "defaultUuid",
                       "app-platform": "android", "image-quality": "original", "User-Agent": "okhttp/3.8.1",
                       "Content-Type": "application/json; charset=UTF-8"]
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if !authorization.isEmpty { request.setValue(authorization, forHTTPHeaderField: "authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw JMError.message(tr("PicACG 响应无效。")) }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 { throw JMError.authenticationExpired }
            let problem = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if http.statusCode == 429 || String(describing: problem?["error"] ?? "") == "1023"
                || (problem?["message"] as? String ?? "").localizedCaseInsensitiveContains("too many requests") {
                throw RouteResponseError(error: .message(tr("PicACG 暂时限制了线路的请求，请稍后再试。")))
            }
            if RouteHealth.retryableHTTP(http.statusCode) {
                throw RouteResponseError(error: .message(String(format: tr("PicACG 连接失败（HTTP %ld），请稍后重试或检查网络。"), http.statusCode)))
            }
            throw JMError.message([400, 401, 422].contains(http.statusCode)
                ? tr("PicACG 登录或会话被拒绝，请核对账号密码并重新登录。")
                : String(format: tr("PicACG 连接失败（HTTP %ld），请稍后重试或检查网络。"), http.statusCode))
        }
        guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw RouteResponseError(error: .message(tr("PicACG 接口未返回有效 JSON。")))
        }
        if envelope["code"] as? Int == 401 { throw JMError.authenticationExpired }
        guard envelope["code"] as? Int == 200, let result = envelope["data"] as? [String: Any] else {
            throw JMError.message(tr("PicACG 接口数据无效。"))
        }
        return result
    }
    func login(username: String, password: String) async throws {
        let data = try await request("auth/sign-in", method: "POST", body: ["email": username, "password": password])
        guard let value = data["token"] as? String, !value.isEmpty else { throw JMError.message(tr("PicACG 登录失败。")) }
        token = value
        tokenHost = routes.preferred
    }
    private func paginated(_ route: String, key: String) async throws -> [[String: Any]] {
        var page = 1, total = 1, rows: [[String: Any]] = [], seen = Set<String>()
        repeat {
            let data = try await request(route.replacingOccurrences(of: "{page}", with: "\(page)"))
            guard let collection = data[key] as? [String: Any], let docs = collection["docs"] as? [[String: Any]],
                  let pages = collection["pages"] as? Int, (0...10000).contains(pages) else { throw JMError.message(tr("PicACG 分页数据不完整。")) }
            total = max(1, pages)
            let signature = docs.map { String(describing: $0["_id"] ?? $0["id"] ?? $0["order"] ?? "") }.joined(separator: ",")
            guard (docs.isEmpty && total == 1 && page == 1) || (!docs.isEmpty && seen.insert(signature).inserted) else {
                throw JMError.message(tr("PicACG 分页重复或缺失，请重试。"))
            }
            rows += docs; page += 1
        } while page <= total
        return rows
    }
    private func comic(_ row: [String: Any]) throws -> Comic {
        let cover = try (row["thumb"] as? [String: Any]).map { try Self.mediaURL($0) }
        return Comic(id: try Self.comicID(row["_id"] as? String ?? row["id"] as? String ?? ""),
                     title: row["title"] as? String ?? "未命名漫画", folders: ["PicACG 收藏"],
                     tags: row["tags"] as? [String] ?? [], platform: .picacg, coverURL: cover, tagsVerified: row["tags"] is [String])
    }
    private func favoritePage(_ page: Int) async throws -> (comics: [Comic], pages: Int) {
        let data = try await request("users/favourite?s=dd&page=\(page)")
        guard let collection = data["comics"] as? [String: Any], let docs = collection["docs"] as? [[String: Any]],
              let pages = collection["pages"] as? Int, (0...10000).contains(pages) else { throw JMError.message(tr("PicACG 分页数据不完整。")) }
        return (try docs.map { try comic($0) }, max(1, pages))
    }
    func favorites() async throws -> [Comic] { try await favorites(progress: { _ in }) }
    func favorites(progress: @escaping LibraryProgressHandler) async throws -> [Comic] {
        let first = try await favoritePage(1)
        await progress(.step(tr("读取收藏分页"), 1, first.pages))
        let remaining = first.pages > 1 ? Array(2...first.pages) : []
        let rest = try await ConcurrentLoad.map(remaining, onValue: { _, _, count in
            await progress(.step(tr("读取收藏分页"), count + 1, first.pages))
        }) { try await self.favoritePage($0).comics }
        var seen = Set<String>()
        for page in [first.comics] + rest {
            let signature = page.map(\.id).joined(separator: ",")
            guard (page.isEmpty && first.pages == 1) || (!page.isEmpty && seen.insert(signature).inserted) else { throw JMError.message(tr("PicACG 分页重复或缺失，请重试。")) }
        }
        return [first.comics] .flatMap { $0 } + rest.flatMap { $0 }
    }
    func search(_ query: String, page: Int = 1) async throws -> [Comic] {
        try await searchBatch(.text(query.trimmingCharacters(in: .whitespacesAndNewlines)), page: page).comics
    }
    func searchTag(_ tag: String, page: Int = 1) async throws -> [Comic] {
        try await searchBatch(.tag(tag), page: page).comics
    }
    func searchTags(_ tags: [String], page: Int) async throws -> [Comic] {
        try await searchBatch(.tags(tags), page: page).comics
    }

    func authors(for comic: Comic) async throws -> [String] {
        let data = try await request("comics/\(try Self.comicID(comic.id))")
        guard let row = data["comic"] as? [String: Any] else {
            throw JMError.message(tr("PicACG 漫画详情数据不完整。"))
        }
        return (row["author"] as? String).map { [$0] } ?? []
    }

    func works(by author: String, page: Int) async throws -> ComicSearchBatch {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let name = author.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw JMError.message(tr("作者名称无效。"))
        }
        let data = try await request("comics?a=\(name)&s=dd&page=\(page)")
        let result = try searchPage(data, query: author, page: page)
        return ComicSearchBatch(comics: result.comics, hasMore: result.hasMore)
    }

    func searchBatch(_ query: ComicSearchQuery, page: Int) async throws -> ComicSearchBatch {
        let terms: [String]
        let tagMode: Bool
        let indexes: [Int]
        var firstPages: [String: SearchPage] = [:]
        switch query {
        case .text(let text):
            terms = ComicSearchQuery.titleTerms(text)
            tagMode = false
            indexes = [page]
        case .tag(let tag):
            guard !tag.isEmpty else { throw JMError.message(tr("请输入 # 后面的标签。")) }
            terms = ComicSearchQuery.variants(tag)
            tagMode = true
            indexes = [page]
        case .tags(let tags):
            guard tags.count >= 2, tags.allSatisfy({ !$0.isEmpty }) else { throw JMError.message(tr("请输入完整标签。")) }
            let samples = try await ConcurrentLoad.map(tags, limit: 2) { tag in
                try await ConcurrentLoad.map(ComicSearchQuery.variants(tag), limit: 2) { term in
                    try await self.sortedSearchPage(term, page: 1, sort: .latest)
                }
            }
            let chosen = samples.min(by: { ($0.map(\.total).max() ?? 0) < ($1.map(\.total).max() ?? 0) }) ?? []
            terms = chosen.map(\.query)
            firstPages = Dictionary(uniqueKeysWithValues: chosen.map { ($0.query, $0) })
            tagMode = true
            let start = (max(1, page) - 1) * 3 + 1
            indexes = Array(start...start + 2)
        }
        let sampled = firstPages
        let batches = try await ConcurrentLoad.map(terms, limit: 2) { term -> [SearchPage] in
            var result: [SearchPage] = []
            for index in indexes {
                if let first = sampled[term], !first.hasMore && index > 1 { break }
                let current: SearchPage
                if index == 1, let first = sampled[term] { current = first }
                else { current = try await self.sortedSearchPage(term, page: index, sort: .latest) }
                result.append(current)
                if !current.hasMore { break }
            }
            return result
        }
        let candidates: [Comic]
        if case .text(let text) = query {
            let exact = Set(ComicSearchQuery.variants(text))
            candidates = batches.flatMap { pages in
                pages.flatMap { result in
                    exact.contains(result.query) ? result.comics : result.comics.filter { ComicSearchQuery.matchesTitle($0.title, text) }
                }
            }
        } else { candidates = batches.flatMap { $0.flatMap(\.comics) } }
        let rows = uniqueComics(candidates)
        let verified = try await verifiedSearchComics(rows)
        let matches = verified.filter { comic in
            switch query {
            case .text(let text): ComicSearchQuery.matchesText(comic, text)
            case .tag(let tag): ComicSearchQuery.hasTag(comic, tag)
            case .tags(let tags): tags.allSatisfy { ComicSearchQuery.hasTag(comic, $0) }
            }
        }
        return ComicSearchBatch(comics: matches, hasMore: batches.contains { $0.last?.hasMore == true })
    }
    private func uniqueComics(_ comics: [Comic]) -> [Comic] {
        var seen = Set<String>()
        return comics.filter { seen.insert($0.id).inserted }
    }
    private func verifiedSearchComics(_ comics: [Comic]) async throws -> [Comic] {
        try await ConcurrentLoad.map(comics, limit: 3) { comic -> Comic? in
            do { return try await self.searchDetail(comic) }
            catch is RecommendationDetailUnavailable { return nil }
        }.compactMap { $0 }
    }
    private func searchDetail(_ candidate: Comic) async throws -> Comic {
        let data = try await request("comics/\(try Self.comicID(candidate.id))")
        guard let row = data["comic"] as? [String: Any], row["tags"] is [String] else { throw RecommendationDetailUnavailable() }
        var full = try comic(row)
        guard full.id == candidate.id else { throw RecommendationDetailUnavailable() }
        full.folders = candidate.folders
        full.coverURL = full.coverURL ?? candidate.coverURL
        await tagCache.store(full.tags, for: full)
        return full
    }
    private struct SearchPage: Sendable {
        let query: String
        let comics: [Comic]
        let total: Int
        let hasMore: Bool
    }
    private func sortedSearch(_ query: String, page: Int = 1, sort: RecommendationSort) async throws -> [Comic] {
        try await sortedSearchPage(query, page: page, sort: sort).comics
    }
    private func sortedSearchPage(_ query: String, page: Int, sort: RecommendationSort) async throws -> SearchPage {
        let data = try await request("comics/advanced-search?page=\(page)", method: "POST",
                                     body: ["categories": [], "keyword": query, "sort": sort.picaOrder])
        return try searchPage(data, query: query, page: page)
    }
    private func searchPage(_ data: [String: Any], query: String, page: Int) throws -> SearchPage {
        guard let collection = data["comics"] as? [String: Any], let docs = collection["docs"] as? [[String: Any]] else {
            throw JMError.message(tr("PicACG 搜索数据无效。"))
        }
        let pageCount = collection["pages"] as? Int
        let total = collection["total"] as? Int
        let hasMore = !docs.isEmpty && (pageCount.map { page < $0 } ?? total.map { page * docs.count < $0 } ?? true)
        return SearchPage(query: query, comics: try docs.map { try comic($0) },
                          total: total ?? docs.count, hasMore: hasMore)
    }
    func recommendations(from favorites: [Comic]) async throws -> [Comic] {
        try await recommendations(from: favorites, sort: .latest, preferredTags: [], blacklist: [])
    }
    func recommendations(from favorites: [Comic], sort: RecommendationSort) async throws -> [Comic] {
        try await recommendations(from: favorites, sort: sort, preferredTags: [], blacklist: [])
    }
    func recommendations(from favorites: [Comic], sort: RecommendationSort, preferredTags: [String], blacklist: [String]) async throws -> [Comic] {
        try await recommendations(from: favorites, sort: sort, preferredTags: preferredTags, blacklist: blacklist, progress: { _ in }, results: { _ in })
    }
    func recommendations(from favorites: [Comic], sort: RecommendationSort, preferredTags: [String], blacklist: [String], progress: @escaping LibraryProgressHandler, results: @escaping LibraryResultsHandler) async throws -> [Comic] {
        let seed = await tagCache.restoring(favorites)
        return try await RecommendationRanking.recommendations(from: seed, blacklist: blacklist,
            detail: { try await self.recommendationDetail($0) },
            search: { try await self.sortedSearch($0, sort: sort) }, progress: progress, results: results)
    }
    private func recommendationDetail(_ comic: Comic) async throws -> Comic {
        var full = comic
        if comic.tagsVerified == true { await tagCache.store(comic.tags, for: comic); return comic }
        if let cached = await tagCache.tags(for: comic) { full.tags = cached; full.tagsVerified = true; return full }
        let data = try await request("comics/\(try Self.comicID(comic.id))")
        guard let tags = (data["comic"] as? [String: Any])?["tags"] as? [String] else {
            throw RecommendationDetailUnavailable()
        }
        full.tags = tags; full.tagsVerified = true
        await tagCache.store(tags, for: comic)
        return full
    }
    func downloadMetadata(for item: Comic) async throws -> Comic {
        let data = try await request("comics/\(try Self.comicID(item.id))")
        guard let row = data["comic"] as? [String: Any] else { throw JMError.message(tr("漫画信息不完整，请重试。")) }
        let full = try comic(row)
        guard full.id == item.id else { throw JMError.message(tr("漫画信息不匹配，请重试。")) }
        return full
    }
    func manifest(for comic: Comic) async throws -> [PageAsset] {
        let id = try Self.comicID(comic.id)
        let chapters = try await paginated("comics/\(id)/eps?page={page}", key: "eps")
            .sorted { ($0["order"] as? Int ?? 0) < ($1["order"] as? Int ?? 0) }
        var result: [PageAsset] = []
        for chapter in chapters {
            guard let order = chapter["order"] as? Int, order >= 0 else { throw JMError.message(tr("PicACG 章节数据无效。")) }
            let pages = try await paginated("comics/\(id)/order/\(order)/pages?page={page}", key: "pages")
            guard !pages.isEmpty else { throw JMError.message(tr("PicACG 章节没有图片。")) }
            for (index, page) in pages.enumerated() {
                guard let media = page["media"] as? [String: Any] else { throw JMError.message(tr("PicACG 图片数据缺失。")) }
                result.append(PageAsset(url: try Self.mediaURL(media), chapterID: "0", filename: "\(order)-\(index).jpg", scrambleID: Int.max))
            }
        }
        guard !result.isEmpty else { throw JMError.message(tr("PicACG 漫画没有可下载章节。")) }
        return result
    }
}
