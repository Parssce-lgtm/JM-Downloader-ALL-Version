import XCTest
@testable import JMDownloader

private actor StartupProbe: ComicAPI {
    private var favoriteCalls = 0
    private var recommendationCalls = 0
    func counts() -> [Int] { [favoriteCalls, recommendationCalls] }
    func login(username: String, password: String) async throws { }
    func favorites() async throws -> [Comic] { favoriteCalls += 1; return [Comic(id: "new", title: "updated")] }
    func recommendations(from favorites: [Comic]) async throws -> [Comic] {
        recommendationCalls += 1; return [Comic(id: "result", title: "result")]
    }
    func search(_ query: String, page: Int) async throws -> [Comic] { [] }
    func manifest(for comic: Comic) async throws -> [PageAsset] { [] }
}

final class StartupLibraryTests: XCTestCase {
    @MainActor func testAuthorDownloadAppearsOnceAndUsesSourceAccount() throws {
        let store = AppStore(inMemory: true)
        store.account = "reader"
        store.clients["reader"] = StartupProbe()
        store.clients["picacg:reader"] = StartupProbe()
        let local = Comic(id: "123", title: "第一部")
        let other = Comic(id: "0123456789abcdef01234567", title: "第二部", platform: .picacg)
        store.enqueueAuthorWork(local, owner: "reader", confirmed: false)
        store.enqueueAuthorWork(other, owner: "picacg:reader", confirmed: false)
        store.enqueueAuthorWork(other, owner: "picacg:reader", confirmed: false)
        XCTAssertEqual(store.visibleJobs.count, 2)
        let focused = try XCTUnwrap(store.visibleJobs.first { $0.id == store.pendingAuthorJob })
        XCTAssertEqual(focused.owner, "picacg:reader")
        store.deleteTasks(ids: [focused.id])
        XCTAssertEqual(store.visibleJobs.map(\.comic.id), [local.id])
        store.enqueueAuthorWork(other, owner: "picacg:reader", confirmed: false)
        XCTAssertEqual(store.visibleJobs.count, 2)
        store.account = "another"
        XCTAssertEqual(Set(store.visibleJobs.map(\.id)), Set(store.jobs.map(\.id)))
    }

    @MainActor func testActiveBatchFollowsAccountAndPlatformSwitch() {
        let store = AppStore(inMemory: true)
        store.account = "first"
        store.clients["first"] = StartupProbe()
        let comic = Comic(id: "123", title: "测试")
        let tasks = [JobState.queued, .preparing, .downloading, .exporting, .paused].map {
            DownloadJob(owner: "first", comic: comic, state: $0, resumeAutomatically: $0 == .paused)
        }
        let history = DownloadJob(owner: "first", comic: comic, state: .completed)
        store.jobs = tasks + [history]
        store.account = "second"
        let expected = Set(tasks.map(\.id))
        XCTAssertEqual(Set(store.visibleJobs.map(\.id)), expected)
        store.switchPlatform(.picacg)
        store.account = "picacg:reader"
        XCTAssertEqual(Set(store.visibleJobs.map(\.id)), expected)
        store.pauseAll()
        XCTAssertEqual(Set(store.visibleJobs.map(\.id)), expected)
        XCTAssertTrue(store.visibleJobs.allSatisfy { $0.state == .paused })
        store.startAll()
        XCTAssertTrue(store.visibleJobs.allSatisfy { $0.state.isRunning && $0.owner == "first" })
        store.change(tasks[0].id) { $0.state = .completed }
        XCTAssertTrue(store.visibleJobs.contains { $0.id == tasks[0].id })
        store.preferences.hideCompleted = true
        XCTAssertFalse(store.visibleJobs.contains { $0.id == tasks[0].id })
        XCTAssertFalse(store.visibleJobs.contains { $0.id == history.id })
    }

    @MainActor func testFreshAndEmptySnapshotsSurviveRestartWithoutNetworkScan() async throws {
        let now = Date()
        for comics in [[Comic(id: "saved", title: "saved")], []] {
            let snapshot = Library(favorites: comics, cachedRecommendations: comics,
                cachedRecommendationOrder: .likes, favoritesLoadedAt: now, recommendationsLoadedAt: now)
            // Exercise the persisted schema, rather than carrying the same in-memory object.
            let restored = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(snapshot))
            let store = AppStore(inMemory: true), api = StartupProbe()
            store.account = "fixture"; store.clients[store.account] = api
            store.libraries[store.account] = restored
            store.jobs = comics.map { DownloadJob(owner: store.account, comic: $0, state: .completed) }
            store.resumeLibrary(now: now.addingTimeInterval(3600))
            XCTAssertFalse(store.refreshing); XCTAssertFalse(store.recommending)
            XCTAssertEqual(store.favorites.map(\.id), comics.map(\.id))
            XCTAssertEqual(store.recommendations.map(\.id), comics.map(\.id))
            let counts = await api.counts(); XCTAssertEqual(counts, [0, 0])
        }
    }

    @MainActor func testLegacyCacheMigratesAndManualRefreshStillFetches() async throws {
        let store = AppStore(inMemory: true), api = StartupProbe()
        store.account = "fixture"; store.clients[store.account] = api
        let json = Data(#"{"favorites":[{"id":"saved","title":"saved","folders":[],"tags":[],"reason":""}],"excluded":[],"cachedRecommendations":[]}"#.utf8)
        // The sort raw value is assigned below so this test focuses on old snapshot fields.
        var cached = try JSONDecoder().decode(Library.self, from: json)
        cached.cachedRecommendationOrder = store.recommendationSort
        store.libraries[store.account] = cached
        store.resumeLibrary()
        XCTAssertNotNil(store.libraries[store.account]?.favoritesLoadedAt)
        XCTAssertFalse(store.refreshing); XCTAssertFalse(store.recommending)
        store.refreshFavorites(silently: true)
        try await settle(store)
        XCTAssertEqual(store.favorites.map(\.id), ["new"])
        let counts = await api.counts(); XCTAssertEqual(counts, [1, 1])
    }

    @MainActor func testExpiredSnapshotRefreshesOnceAndDoesNotBorrowAnotherAccount() async throws {
        let store = AppStore(inMemory: true), api = StartupProbe(), now = Date()
        store.account = "fixture"; store.clients[store.account] = api
        store.libraries["another-account"] = Library(favoritesLoadedAt: now, recommendationsLoadedAt: now)
        store.libraries[store.account] = Library(favoritesLoadedAt: now.addingTimeInterval(-21601),
            recommendationsLoadedAt: now.addingTimeInterval(-21601))
        store.resumeLibrary(now: now)
        try await settle(store)
        XCTAssertEqual(store.favorites.map(\.id), ["new"])
        XCTAssertEqual(store.recommendations.map(\.id), ["result"])
        store.resumeLibrary()
        let counts = await api.counts(); XCTAssertEqual(counts, [1, 1])
    }

    @MainActor private func settle(_ store: AppStore) async throws {
        for _ in 0..<200 {
            if !store.refreshing && !store.recommending { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(store.refreshing); XCTAssertFalse(store.recommending)
        XCTAssertNil(store.favoriteFailure); XCTAssertNil(store.recommendationFailure)
    }
}
