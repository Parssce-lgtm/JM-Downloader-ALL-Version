import XCTest
@testable import JMDownloader

private final class RouteProtocol: URLProtocol {
    static let lock = NSLock()
    static var requests: [URLRequest] = []
    static func record(_ request: URLRequest) { lock.lock(); defer { lock.unlock() }; requests.append(request) }
    static func recorded() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    static func reset() { lock.lock(); defer { lock.unlock() }; requests = [] }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.record(request)
        if request.url?.host == "timeout.invalid" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return
        }
        let path = request.url?.path
        let status: Int
        let payload: String
        switch (request.url?.host, path) {
        case ("retired.invalid", _):
            status = 404
            payload = ""
        case ("unavailable.invalid", _), ("img.picacomic.com", _):
            status = 503
            payload = ""
        case (_, "/users/favourite") where request.value(forHTTPHeaderField: "Authorization") == nil:
            status = 401
            payload = ""
        case (_, "/users/favourite"):
            status = 200
            payload = #"{"code":200,"data":{"comics":{"docs":[],"pages":1}}}"#
        case (_, "/auth/sign-in"):
            status = 200
            payload = #"{"code":200,"data":{"token":"backup-token"}}"#
        case (_, "/login"):
            status = 200
            payload = #"{"code":200,"data":{"uid":"fixture","s":"test-session"}}"#
        case (_, let path) where path?.hasPrefix("/media/") == true || path?.hasSuffix(".jpg") == true:
            status = 200
            payload = "image fixture"
        default:
            status = 200
            payload = #"{"code":200,"data":{"jm3_version":"2.1.7","list":[],"total":0}}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

private actor RecommendationProbe: ComicAPI {
    var calls: [RecommendationSort] = []
    func orders() -> [RecommendationSort] { calls }
    func login(username: String, password: String) async throws { }
    func favorites() async throws -> [Comic] { [] }
    func search(_ query: String, page: Int) async throws -> [Comic] { [] }
    func manifest(for comic: Comic) async throws -> [PageAsset] { [] }
    func recommendations(from favorites: [Comic]) async throws -> [Comic] { [] }
    func recommendations(from favorites: [Comic], sort: RecommendationSort) async throws -> [Comic] {
        calls.append(sort)
        // Deliberately ignore cancellation to verify old responses cannot overwrite a new sort.
        try? await Task.sleep(for: .milliseconds(sort == .latest ? 150 : 10))
        return [Comic(id: sort == .latest ? "1" : "2", title: sort.rawValue)]
    }
}

final class NetworkRoutingTests: XCTestCase {
    func testPicaModernAndLegacyMediaRoutes() throws {
        let transformed = try PicaAPI.mediaURL(["fileServer": "https://storage1.picacomic.com", "path": "tobeimg/rs:fill:300:400/a.jpg"])
        XCTAssertEqual(transformed.absoluteString, "https://img.picacomic.com/rs:fill:300:400/a.jpg")
        let legacy = MediaRequest.picaURLs(URL(string: "https://storage-b.picacomic.com/static/static/tobs/a.jpg")!)
        XCTAssertEqual(legacy.first?.absoluteString, "https://storage-b.picacomic.com/static/a.jpg")
        XCTAssertEqual(legacy.count, 4)
        XCTAssertEqual(Set(legacy.map(\.path)), ["/static/a.jpg"])
        let custom = URL(string: "https://custom.invalid/static/a.jpg")!
        XCTAssertEqual(MediaRequest.picaURLs(custom), [custom])
    }
    func testPicaMediaRequestsNeverIncludeAccountHeaders() {
        let request = MediaRequest.make(url: URL(string: "https://img.picacomic.com/a.jpg")!, platform: .picacg, preferences: Preferences())
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "api-key"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "okhttp/3.8.1")
        XCTAssertTrue(MediaRequest.canRetry(ImageHTTPError(status: 403)))
        XCTAssertFalse(MediaRequest.canRetry(ImageHTTPError(status: 401)))
        XCTAssertFalse(MediaRequest.canRetry(CancellationError()))
    }
    func testFavorites404UsesHealthyMirrorOnRefresh() async throws {
        RouteProtocol.reset()
        var preferences = Preferences()
        preferences.domains = "retired.invalid,healthy.invalid"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteProtocol.self]
        let api = try JMAPI(preferences: preferences, configuration: config)
        _ = try await api.favorites()
        _ = try await api.favorites()
        XCTAssertEqual(RouteProtocol.recorded().compactMap { $0.url?.host }, ["retired.invalid", "healthy.invalid", "healthy.invalid"])
    }

    func testJMPinnedTimeoutFallsBackWithoutLeakingCookie() async throws {
        RouteProtocol.reset()
        var preferences = Preferences(); preferences.domains = "timeout.invalid,healthy.invalid"
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouteProtocol.self]
        let api = try JMAPI(preferences: preferences, savedSession: ServiceSession(platform: .jmcomic, host: "timeout.invalid", cookies: ["AVS": "test-old-cookie"]), configuration: config)
        do { _ = try await api.favorites(); XCTFail("Changed backend must renew its session") }
        catch JMError.authenticationExpired { }
        let requests = RouteProtocol.recorded()
        XCTAssertEqual(requests.map { $0.url!.host! }, ["timeout.invalid", "healthy.invalid"])
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Cookie"), "AVS=test-old-cookie")
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Cookie"))
        let preferred = await api.preferredAPIHost()
        XCTAssertEqual(preferred, "healthy.invalid")
    }
    func testJMLoginUsesHealthyBackupAfterTimeout() async throws {
        RouteProtocol.reset()
        var preferences = Preferences(); preferences.domains = "timeout.invalid,healthy.invalid"
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RouteProtocol.self]
        let api = try JMAPI(preferences: preferences, configuration: config)
        try await api.login(username: "fixture", password: "fixture")
        let saved = await api.savedSession()
        XCTAssertEqual(saved?.host, "healthy.invalid")
        XCTAssertEqual(saved?.cookies["AVS"], "test-session")
    }

    func testPicaSwitchesAPIAndRenewsOnTheWorkingHost() async throws {
        RouteProtocol.reset()
        var preferences = Preferences()
        preferences.picaDomain = "timeout.invalid,unavailable.invalid,healthy.invalid"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteProtocol.self]
        let api = try PicaAPI(preferences: preferences,
                              savedSession: ServiceSession(platform: .picacg, host: "timeout.invalid", token: "old-token"),
                              configuration: config)
        do { _ = try await api.favorites(); XCTFail("The backup must receive its own credentials") }
        catch JMError.authenticationExpired { }
        let requests = RouteProtocol.recorded()
        XCTAssertEqual(requests.compactMap { $0.url?.host }, ["timeout.invalid", "unavailable.invalid", "healthy.invalid"])
        XCTAssertEqual(requests.compactMap { $0.value(forHTTPHeaderField: "Authorization") }, ["old-token"])

        let next = await api.preferredAPIHost()
        let renewed = try PicaAPI(preferences: preferences, configuration: config, preferredHost: next)
        RouteProtocol.reset()
        try await renewed.login(username: "fixture", password: "fixture")
        _ = try await renewed.favorites()
        XCTAssertEqual(RouteProtocol.recorded().compactMap { $0.url?.host }, ["healthy.invalid", "healthy.invalid"])
        let session = await renewed.savedSession()
        XCTAssertEqual(session?.host, "healthy.invalid")
        XCTAssertEqual(session?.token, "backup-token")
    }

    func testJMCoverAndPagesFailOverAndReuseHealthyHost() async throws {
        RouteProtocol.reset()
        var preferences = Preferences()
        preferences.imageDomain = "timeout.invalid,unavailable.invalid,healthy.invalid"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteProtocol.self]
        let loader = MediaLoader(session: URLSession(configuration: config))
        let cover = try XCTUnwrap(URL(string: "https://timeout.invalid/media/albums/1_3x4.jpg"))
        let page = try XCTUnwrap(URL(string: "https://timeout.invalid/media/photos/1/00001.jpg?size=large"))
        let data = try await loader.load(cover, platform: .jmcomic, preferences: preferences) { $0 }
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "image fixture")
        _ = try await loader.load(page, platform: .jmcomic, preferences: preferences) { $0 }
        let requests = RouteProtocol.recorded()
        XCTAssertEqual(requests.compactMap { $0.url?.host }, ["timeout.invalid", "unavailable.invalid", "healthy.invalid", "healthy.invalid"])
        XCTAssertEqual(requests.last?.url?.path, "/media/photos/1/00001.jpg")
        XCTAssertEqual(requests.last?.url?.query, "size=large")
        XCTAssertFalse(requests.contains { $0.value(forHTTPHeaderField: "Cookie") != nil })
    }

    func testPicaImageFailoverPreservesTransformedPath() async throws {
        RouteProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteProtocol.self]
        let loader = MediaLoader(session: URLSession(configuration: config))
        let image = try XCTUnwrap(URL(string: "https://img.picacomic.com/rs:fill:300:400/a.jpg"))
        _ = try await loader.load(image, platform: .picacg, preferences: Preferences()) { $0 }
        let requests = RouteProtocol.recorded()
        XCTAssertEqual(requests.compactMap { $0.url?.host }, ["img.picacomic.com", "img.diwodiwo.xyz"])
        XCTAssertEqual(Set(requests.compactMap { $0.url?.path }), ["/rs:fill:300:400/a.jpg"])
        XCTAssertFalse(requests.contains { $0.value(forHTTPHeaderField: "Authorization") != nil })
    }

    @MainActor func testBlacklistIsFuzzyAndDoesNotCrossPlatforms() {
        let store = AppStore(inMemory: true)
        var prefs = store.preferences; prefs.tagBlacklist = "AI绘"; store.preferences = prefs
        let blocked = Comic(id: "1", title: "blocked", tags: ["AI绘图"], platform: .jmcomic)
        let allowed = Comic(id: "2", title: "allowed", tags: ["真人", "剧情"], platform: .jmcomic)
        XCTAssertTrue(store.isBlocked(blocked)); XCTAssertFalse(store.isBlocked(allowed))
    }

    @MainActor func testStartupPreloadsRecommendationsAndNewSortWins() async throws {
        let store = AppStore(inMemory: true), api = RecommendationProbe()
        store.account = "fixture"; store.clients[store.account] = api
        store.preferences.recommendationOrder = .latest // Exercise replacement of an older in-flight order.
        store.start()
        for _ in 0..<100 {
            if !(await api.orders()).isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let initial = await api.orders()
        XCTAssertEqual(initial, [.latest])
        store.setRecommendationSort(.likes)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(store.recommendations.map(\.title), ["最多爱心"])
        XCTAssertFalse(store.recommending)
        XCTAssertEqual(store.preferences.recommendationOrder, .likes)
    }
}

