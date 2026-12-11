import Foundation
import Network

enum NetworkConfiguration {
    static func apply(_ preferences: Preferences, to config: URLSessionConfiguration) throws {
        let host = preferences.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty {
            guard !host.contains("://"), !host.contains("/"), !host.contains("@"),
                  let port = NWEndpoint.Port(rawValue: UInt16(clamping: preferences.proxyPort)),
                  (1...65535).contains(preferences.proxyPort) else {
                throw JMError.message(tr("代理请分别填写主机和 1–65535 端口；不支持带认证信息的地址。"))
            }
            if #available(iOS 17.0, *) {
                config.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: .init(host), port: port))]
            } else {
                config.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": host, "HTTPPort": preferences.proxyPort,
                    "HTTPSEnable": 1, "HTTPSProxy": host, "HTTPSPort": preferences.proxyPort]
            }
        }
        config.httpMaximumConnectionsPerHost = max(1, min(12, preferences.concurrency))
        config.timeoutIntervalForRequest = 35
        config.timeoutIntervalForResource = 60 * 60 * 24
    }
}

struct RouteHealth {
    private(set) var preferred: String?
    private var failures: [String: Date] = [:]

    init(preferred: String? = nil) { self.preferred = preferred }

    func ordered(_ hosts: [String]) -> [String] {
        let cutoff = Date().addingTimeInterval(-60)
        let priority = hosts.filter { $0 == preferred } + hosts.filter { $0 != preferred }
        return priority.filter { (failures[$0] ?? .distantPast) < cutoff }
            + priority.filter { (failures[$0] ?? .distantPast) >= cutoff }
    }

    mutating func succeeded(_ host: String) {
        preferred = host
        failures[host] = nil
    }

    mutating func failed(_ host: String) { failures[host] = Date() }

    static func retryableHTTP(_ status: Int) -> Bool {
        [301, 302, 303, 307, 308, 403, 404, 408, 421, 425, 429].contains(status) || (500...599).contains(status)
    }
}

final class APIRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let sameEndpoint = request.url?.scheme == "https" && request.url?.host == response.url?.host
            && (request.url?.port ?? 443) == (response.url?.port ?? 443)
        completionHandler(sameEndpoint ? request : nil)
    }
}

actor JMAPI: ComicAPI {
    private let tagCache: ComicTagCache
    private let session: URLSession
    private let hosts: [String]
    private var pinned: String?
    private var routes: RouteHealth
    private var cookies: [String: String] = [:]
    private var version = "2.1.7"
    private let imageHost: String

    init(preferences: Preferences, savedSession: ServiceSession? = nil, configuration: URLSessionConfiguration? = nil, tagCache: ComicTagCache = ComicTagCache(), preferredHost: String? = nil) throws {
        self.tagCache = tagCache
        hosts = try Validation.hosts(preferences.effectiveJMDomains)
        imageHost = try Validation.hosts(preferences.effectiveImageDomain)[0]
        let config = configuration ?? URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        try NetworkConfiguration.apply(preferences, to: config)
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 16
        session = URLSession(configuration: config, delegate: APIRedirectGuard(), delegateQueue: nil)
        routes = RouteHealth(preferred: preferredHost ?? savedSession?.host)
        if let savedSession, savedSession.platform == .jmcomic, hosts.contains(savedSession.host) {
            pinned = savedSession.host; cookies = savedSession.cookies; version = savedSession.version
        }
    }
    func savedSession() async -> ServiceSession? {
        guard let pinned, !(cookies["AVS"] ?? "").isEmpty else { return nil }
        return ServiceSession(platform: .jmcomic, host: pinned, cookies: cookies, version: version)
    }

    func preferredAPIHost() async -> String? { routes.preferred }

    private func text(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
    private func raw(_ path: String, query: [String: String] = [:], form: [String: String]? = nil) async throws -> (Data, String) {
        var lastError: Error = JMError.message(tr("无法连接 API。"))
        let requestCookies = cookies
        let cookieHost = pinned
        let authenticated = !(requestCookies["AVS"] ?? "").isEmpty
        for host in routes.ordered(hosts) {
            try Task.checkCancellation()
            do {
                var components = URLComponents()
                components.scheme = "https"; components.host = host; components.path = path
                components.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
                guard let url = components.url else { throw JMError.message(tr("API 地址无效。")) }
                let ts = String(Int(Date().timeIntervalSince1970))
                var request = URLRequest(url: url)
                request.timeoutInterval = 8
                request.setValue(JMCrypto.md5(ts + (path == "/chapter_view_template" ? "18comicAPPContent" : JMCrypto.secret)), forHTTPHeaderField: "token")
                request.setValue("\(ts),\(version)", forHTTPHeaderField: "tokenparam")
                request.setValue("Mozilla/5.0 (Linux; Android 9) AppleWebKit/537.36 Chrome/91.0.4472.114 Mobile Safari/537.36", forHTTPHeaderField: "User-Agent")
                if host == cookieHost && !requestCookies.isEmpty { request.setValue(requestCookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
                if let form {
                    request.httpMethod = "POST"
                    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    var encoded = URLComponents()
                    encoded.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
                    request.httpBody = Data((encoded.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
                }
                let (data, response) = try await session.data(for: request)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse else { throw JMError.message(tr("API 响应无效。")) }
                if http.statusCode == 200, path != "/chapter_view_template",
                   data.first(where: { ![9, 10, 13, 32].contains($0) }) != UInt8(ascii: "{") {
                    routes.failed(host)
                    lastError = JMError.message(tr("API 未返回有效 JSON。"))
                    continue
                }
                if (http.statusCode == 200 || http.statusCode == 401), host != cookieHost, authenticated {
                    routes.succeeded(host)
                    throw JMError.authenticationExpired
                }
                if http.statusCode == 401 { throw JMError.authenticationExpired }
                guard http.statusCode == 200 else {
                    let error = JMError.message(String(format: tr("连接失败（HTTP %ld），请检查线路或稍后重试。"), http.statusCode))
                    guard RouteHealth.retryableHTTP(http.statusCode) else { throw error }
                    routes.failed(host)
                    lastError = error
                    continue
                }
                if pinned != host { cookies = [:] }
                let headers = http.allHeaderFields.reduce(into: [String: String]()) { $0[String(describing: $1.key)] = String(describing: $1.value) }
                for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) { cookies[cookie.name] = cookie.value }
                // Prefer the healthy backend; transport failures still try the configured alternatives.
                pinned = host; routes.succeeded(host)
                return (data, ts)
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                routes.failed(host)
                lastError = JMTransportError(host: host, underlying: error)
            }
        }
        throw lastError
    }
    private func request(_ path: String, query: [String: String] = [:], form: [String: String]? = nil) async throws -> [String: Any] {
        let (data, ts) = try await raw(path, query: query, form: form)
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JMError.message(tr("API 未返回有效 JSON。"))
        }
        guard text(envelope["code"]) == "200" else {
            let code = text(envelope["code"])
            if code == "401" { throw JMError.authenticationExpired }
            throw JMError.message(String(format: tr("站点拒绝请求，请检查账号或线路（%@）。"), code))
        }
        if let object = envelope["data"] as? [String: Any] { return object }
        // Removed albums are reported by the service as code=200, data=[].
        // They are individual unavailable search candidates, not a changed API.
        if path == "/album", envelope["data"] is [Any] || envelope["data"] is NSNull {
            throw RecommendationDetailUnavailable()
        }
        guard let encoded = envelope["data"] as? String else {
            throw JMError.message(tr("API 数据结构已变化。"))
        }
        let decoded = try JSONSerialization.jsonObject(with: JMCrypto.decrypt(encoded, timestamp: ts))
        if let object = decoded as? [String: Any] { return object }
        if path == "/album", decoded is [Any] || decoded is NSNull { throw RecommendationDetailUnavailable() }
        throw JMError.message(tr("API 数据结构已变化。"))
    }
    func login(username: String, password: String) async throws {
        let setting = try await request("/setting")
        let remoteVersion = text(setting["jm3_version"])
        if remoteVersion.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil { version = remoteVersion }
        let data = try await request("/login", form: ["username": username, "password": password])
        guard !text(data["uid"]).isEmpty, !text(data["s"]).isEmpty else { throw JMError.message(tr("登录失败，请检查用户名和密码。")) }
        cookies["AVS"] = text(data["s"])
    }
    private func comics(_ rows: [[String: Any]], folder: String? = nil) throws -> [Comic] {
        try rows.map { row in
            Comic(id: try Validation.numericID(text(row["id"])), title: text(row["name"]),
                  folders: folder.map { [$0] } ?? [], tags: row["tags"] as? [String] ?? [])
        }
    }
    private struct FavoritePage: Sendable {
        let comics: [Comic]
        let pages: Int
        let folders: [(String, String)]
    }
    private func favoritePage(_ folder: String, name: String, page: Int) async throws -> FavoritePage {
        let data = try await request("/favorite", query: ["folder_id": folder, "page": "\(page)", "o": "mr"])
        guard let rows = data["list"] as? [[String: Any]], let total = Int(text(data["total"])), total >= 0 else { throw JMError.message(tr("收藏列表数据不完整，请重试。")) }
        let count = max(1, (total + 19) / 20)
        guard count <= 10000 else { throw JMError.message(tr("收藏分页异常。")) }
        let folders = try (data["folder_list"] as? [[String: Any]] ?? []).map { (try Validation.numericID(text($0["FID"])), text($0["name"])) }
        return FavoritePage(comics: try comics(rows, folder: name), pages: count, folders: folders)
    }
    func favorites() async throws -> [Comic] { try await favorites(progress: { _ in }) }
    func favorites(progress: @escaping LibraryProgressHandler) async throws -> [Comic] {
        var completedPages = 0, knownPages = 0
        var folders = [("0", "默认收藏")], visited = Set<String>(), result: [String: Comic] = [:]
        while !folders.isEmpty {
            let (id, name) = folders.removeFirst()
            guard visited.insert(id).inserted else { continue }
            let first = try await favoritePage(id, name: name, page: 1)
            knownPages += first.pages
            completedPages += 1
            await progress(.step(tr("读取收藏分页"), completedPages, knownPages))
            let countBefore = completedPages, total = knownPages
            let remaining = first.pages > 1 ? Array(2...first.pages) : []
            let rest = try await ConcurrentLoad.map(remaining, onValue: { _, _, count in
                await progress(.step(tr("读取收藏分页"), countBefore + count, total))
            }) { try await self.favoritePage(id, name: name, page: $0) }
            completedPages += rest.count
            var signatures = Set<String>()
            for page in [first] + rest {
                let entries = page.comics
                let signature = entries.map(\.id).joined(separator: ",")
                guard (entries.isEmpty && first.pages == 1) || (!entries.isEmpty && signatures.insert(signature).inserted) else { throw JMError.message(tr("收藏分页重复或缺失，请重新刷新。")) }
                for comic in entries {
                    if var existing = result[comic.id] {
                        if !existing.folders.contains(name) { existing.folders.append(name) }
                        result[comic.id] = existing
                    } else { result[comic.id] = comic }
                }
                for (fid, title) in page.folders where !visited.contains(fid) && !folders.contains(where: { $0.0 == fid }) { folders.append((fid, title)) }
            }
        }
        return result.values.sorted { (Int($0.id) ?? 0) > (Int($1.id) ?? 0) }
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
        let detail = try await request("/album", query: ["id": try Validation.numericID(comic.id)])
        let value = detail["author"]
        return value as? [String] ?? (value as? String).map { [$0] } ?? []
    }

    func works(by author: String, page: Int) async throws -> ComicSearchBatch {
        let result = try await sortedSearchPage(author, page: page, sort: .latest, mainTag: "2")
        return ComicSearchBatch(comics: result.comics, hasMore: result.hasMore)
    }

    func searchBatch(_ query: ComicSearchQuery, page: Int) async throws -> ComicSearchBatch {
        if case .text(let value) = query {
            let number = value.lowercased().hasPrefix("jm") ? String(value.dropFirst(2)).trimmingCharacters(in: .whitespaces) : value
            if let id = try? Validation.numericID(number) {
                guard page == 1 else { return ComicSearchBatch(comics: [], hasMore: false) }
                return ComicSearchBatch(comics: try comics([try await request("/album", query: ["id": id])]), hasMore: false)
            }
        }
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
                    try await self.sortedSearchPage(term, page: 1, sort: .latest, mainTag: "3")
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
                else { current = try await self.sortedSearchPage(term, page: index, sort: .latest, mainTag: tagMode ? "3" : "0") }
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
        let verified = try await ConcurrentLoad.map(rows, limit: 6) { comic -> Comic? in
            do { return try await self.searchDetail(comic) }
            catch is RecommendationDetailUnavailable { return nil }
        }.compactMap { $0 }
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
    private func searchDetail(_ comic: Comic) async throws -> Comic {
        let data = try await request("/album", query: ["id": try Validation.numericID(comic.id)])
        guard let tags = data["tags"] as? [String] else { throw RecommendationDetailUnavailable() }
        let returnedID = text(data["id"])
        guard returnedID.isEmpty || returnedID == comic.id else { throw RecommendationDetailUnavailable() }
        var full = comic
        let name = text(data["name"])
        if !name.isEmpty { full.title = name }
        full.tags = tags; full.tagsVerified = true
        await tagCache.store(tags, for: full)
        return full
    }
    private struct SearchPage: Sendable {
        let query: String
        let comics: [Comic]
        let total: Int
        let hasMore: Bool
    }
    private func sortedSearch(_ query: String, page: Int = 1, sort: RecommendationSort, mainTag: String = "0") async throws -> [Comic] {
        try await sortedSearchPage(query, page: page, sort: sort, mainTag: mainTag).comics
    }
    private func sortedSearchPage(_ query: String, page: Int, sort: RecommendationSort, mainTag: String) async throws -> SearchPage {
        let data = try await request("/search", query: ["search_query": query, "page": "\(page)", "main_tag": mainTag, "o": sort.jmOrder, "t": "a"])
        if !text(data["redirect_aid"]).isEmpty {
            let album = try await request("/album", query: ["id": try Validation.numericID(text(data["redirect_aid"]))])
            return SearchPage(query: query, comics: try comics([album]), total: 1, hasMore: false)
        }
        guard let rows = data["content"] as? [[String: Any]] else { throw JMError.message(tr("搜索列表数据不完整。")) }
        let total = Int(text(data["total"]))
        let hasMore = !rows.isEmpty && (total.map { page * rows.count < $0 } ?? true)
        return SearchPage(query: query, comics: try comics(rows), total: total ?? rows.count, hasMore: hasMore)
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
            search: { try await self.sortedSearch($0, sort: sort, mainTag: "3") }, progress: progress, results: results, detailConcurrency: 6)
    }
    private func recommendationDetail(_ comic: Comic) async throws -> Comic {
        var full = comic
        if let cached = await tagCache.tags(for: comic) { full.tags = cached; full.tagsVerified = true; return full }
        let data = try await request("/album", query: ["id": try Validation.numericID(comic.id)])
        guard let tags = data["tags"] as? [String] else { throw RecommendationDetailUnavailable() }
        full.tags = tags; full.tagsVerified = true
        await tagCache.store(tags, for: comic)
        return full
    }
    func downloadMetadata(for comic: Comic) async throws -> Comic {
        let data = try await request("/album", query: ["id": try Validation.numericID(comic.id)])
        guard let full = try comics([data]).first, full.id == comic.id else { throw JMError.message(tr("漫画信息不完整，请重试。")) }
        return full
    }
    func manifest(for comic: Comic) async throws -> [PageAsset] {
        let aid = try Validation.numericID(comic.id)
        let album = try await request("/album", query: ["id": aid])
        let series = (album["series"] as? [[String: Any]] ?? []).sorted { (Int(text($0["sort"])) ?? 0) < (Int(text($1["sort"])) ?? 0) }
        let ids = try series.isEmpty ? [aid] : series.map { try Validation.numericID(text($0["id"])) }
        var pages: [PageAsset] = []
        for id in ids {
            try Task.checkCancellation()
            let chapter = try await request("/chapter", query: ["id": id])
            let (html, _) = try await raw("/chapter_view_template", query: ["id": id, "mode": "vertical", "page": "0", "app_img_shunt": "1", "express": "off", "v": "\(Int(Date().timeIntervalSince1970))"])
            let content = String(data: html, encoding: .utf8) ?? ""
            // The service has emitted several equivalent JS forms over time:
            // var scramble_id = 123, scramble_id: "123", and scrambleId = '123'.
            let pattern = #"(?i)(?:scramble[_-]?id)\s*[\"']?\s*[:=]\s*[\"']?(\d+)"#
            let regex = try NSRegularExpression(pattern: pattern)
            let range = NSRange(content.startIndex..., in: content)
            let scramble = regex.firstMatch(in: content, range: range).flatMap { match -> Int? in
                guard let valueRange = Range(match.range(at: 1), in: content) else { return nil }
                return Int(content[valueRange])
            } ?? Int.max
            if scramble == Int.max { /* Some CDN responses omit the parameter; Int.max means no strip. */ }
            guard let images = chapter["images"] as? [String], !images.isEmpty else { throw JMError.message(tr("章节没有图片。")) }
            for filename in images {
                guard filename == (filename as NSString).lastPathComponent, !filename.contains(".."),
                      let url = URL(string: "https://\(imageHost)/media/photos/\(id)/\(filename)") else { throw JMError.message(tr("图片路径无效。")) }
                pages.append(PageAsset(url: url, chapterID: id, filename: filename, scrambleID: scramble))
            }
        }
        guard !pages.isEmpty else { throw JMError.message(tr("漫画没有可下载的图片。")) }
        return pages
    }
}
