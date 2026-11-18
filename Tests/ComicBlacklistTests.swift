import XCTest
@testable import JMDownloader

final class ComicBlacklistTests: XCTestCase {
    @MainActor func testLegacyRestrictionsMergeAndRestoreWithoutCrossingAccounts() throws {
        let a = Comic(id: "1", title: "one"), b = Comic(id: "2", title: "two")
        let library = Library(favorites: [a, b], excluded: [a], hiddenComicKeys: [DownloadCatalog.key(a), DownloadCatalog.key(b)],
            hiddenComics: [a, b], dislikedComicKeys: [DownloadCatalog.key(a)], cachedRecommendations: [a, b])
        let store = AppStore(inMemory: true); store.account = "first"
        store.libraries["first"] = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(store.blacklistEntries.count, 2)
        XCTAssertTrue(store.isAutomaticExcluded(a)); XCTAssertTrue(store.isAutomaticExcluded(b))
        store.account = "second"
        XCTAssertTrue(store.blacklistEntries.isEmpty); XCTAssertFalse(store.isAutomaticExcluded(a))
        store.account = "first"
        try store.removeFromBlacklist(try XCTUnwrap(store.blacklistEntries.first { $0.comic?.id == a.id }))
        XCTAssertFalse(store.isComicBlacklisted(a)); XCTAssertFalse(store.isHiddenFavorite(a)); XCTAssertFalse(store.isDisliked(a))
        XCTAssertTrue(store.isComicBlacklisted(b)); XCTAssertEqual(store.recommendations.map(\.id), [a.id])
    }

    @MainActor func testOnlineAndLocalCopiesMergeAndRestoreTogether() throws {
        let store = AppStore(inMemory: true); store.account = "fixture"
        let comic = Comic(id: "987654", title: "same comic", platform: .jmcomic)
        let otherPlatform = Comic(id: comic.id, title: "different source", platform: .picacg)
        let first = DiskStore.documents.appendingPathComponent("blacklist-test-\(UUID().uuidString).pdf")
        let second = DiskStore.documents.appendingPathComponent("blacklist-test-\(UUID().uuidString).pdf")
        try FileManager.default.createDirectory(at: DiskStore.documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
        for url in [first, second] { try Data("pdf fixture".utf8).write(to: url) }
        let files = [first, second].map { LocalPDF(url: $0, title: comic.title, comicID: comic.id, platform: .jmcomic,
            tags: [], pages: 1, bytes: 11, date: .now) }
        store.pdfLibrary.updateFiles(files)
        store.libraries[store.account] = Library(favorites: [comic, otherPlatform], cachedRecommendations: [comic, otherPlatform])
        store.addToBlacklist([comic, otherPlatform])
        XCTAssertEqual(store.blacklistEntries.count, 2, "Platform must be part of identity")
        let entry = try XCTUnwrap(store.blacklistEntries.first { $0.id == DownloadCatalog.key(comic) })
        XCTAssertEqual(entry.localRecords.count, 2)
        XCTAssertFalse(store.pdfLibrary.isVisible(files[0].id))
        try FileManager.default.removeItem(at: first)
        try store.removeFromBlacklist(entry)
        XCTAssertFalse(store.isComicBlacklisted(comic)); XCTAssertTrue(store.isComicBlacklisted(otherPlatform))
        XCTAssertTrue(store.pdfLibrary.isVisible(files[1].id)); XCTAssertTrue(store.pdfLibrary.exclusions.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testEstimatedSearchProgressIsMonotonicCappedAndRestarts() {
        let start = Date(timeIntervalSince1970: 1000)
        let values = (0...300).map { SearchDisplayProgress.percent(startedAt: start, now: start.addingTimeInterval(Double($0))) }
        XCTAssertEqual(values.first, 3)
        XCTAssertEqual(values, values.sorted())
        XCTAssertTrue(values.allSatisfy { $0 >= 3 && $0 <= 95 })
        XCTAssertGreaterThan(values[20], values[5])
        XCTAssertEqual(SearchDisplayProgress.percent(startedAt: start.addingTimeInterval(50), now: start.addingTimeInterval(50)), 3)
        XCTAssertEqual(SearchDisplayProgress.percent(startedAt: start, now: start.addingTimeInterval(-1)), 3)
    }
}
