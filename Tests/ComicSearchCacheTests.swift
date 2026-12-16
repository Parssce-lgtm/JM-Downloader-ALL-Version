import XCTest
@testable import JMDownloader

final class ComicSearchCacheTests: XCTestCase {
    func testSizeOrderAndIndividualRemoval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ComicSearchCache(directory: root)
        for name in ["a", "zzz"] {
            let comics = [Comic(id: "1", title: String(repeating: name, count: 100))]
            let record = ComicSearchCache.Record(label: name, comics: comics, page: 1, hasMore: false, emptyBatches: 0)
            try await cache.save(owner: "one", query: .text(name), record: record, expectedRevision: 0)
        }
        let rows = await cache.entries()
        XCTAssertEqual(rows.map(\.label), ["zzz", "a"])
        let first = try XCTUnwrap(rows.first)
        try await cache.remove(first.id)
        let remaining = await cache.entries()
        XCTAssertEqual(remaining.map(\.label), ["a"])
        XCTAssertEqual(remaining.first?.bytes, rows.last?.bytes)
    }

    func testPersistencePaginationAndAccountIsolation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ComicSearchCache(directory: root)
        let record = ComicSearchCache.Record(label: "#原神", comics: [Comic(id: "123", title: "漫画")], page: 3, hasMore: true, emptyBatches: 0)
        try await cache.save(owner: "one", query: .tag("原神"), record: record, expectedRevision: 0)
        let restarted = ComicSearchCache(directory: root)
        let loaded = await restarted.load(owner: "one", query: .tag("原神"))
        XCTAssertEqual(loaded?.page, 3)
        XCTAssertEqual(loaded?.comics.first?.id, "123")
        XCTAssertEqual(loaded?.hasMore, true)
        let other = await restarted.load(owner: "two", query: .tag("原神"))
        XCTAssertNil(other)
        let rows = await restarted.entries()
        XCTAssertEqual(rows.count, 1)
        XCTAssertGreaterThan(rows.first?.bytes ?? 0, 0)
    }

    func testDeletionPreventsStaleWriteAndNormalizesQuery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ComicSearchCache(directory: root)
        let record = ComicSearchCache.Record(label: "#蘿莉", comics: [], page: 1, hasMore: false, emptyBatches: 1)
        let key = ComicSearchCache.key(owner: "one", query: .tag("蘿莉"))
        XCTAssertEqual(key, ComicSearchCache.key(owner: "one", query: .tag("萝莉")))
        XCTAssertNotEqual(key, ComicSearchCache.key(owner: "one", query: .text("萝莉")))
        try await cache.save(owner: "one", query: .tag("蘿莉"), record: record, expectedRevision: 0)
        try await cache.remove(key)
        try await cache.save(owner: "one", query: .tag("蘿莉"), record: record, expectedRevision: 0)
        let removed = await cache.load(owner: "one", query: .tag("萝莉"))
        XCTAssertNil(removed)
        let rows = await cache.entries()
        XCTAssertTrue(rows.isEmpty)
    }
}
