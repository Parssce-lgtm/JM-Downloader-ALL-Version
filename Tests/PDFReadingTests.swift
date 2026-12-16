import XCTest
@testable import JMDownloader

final class PDFReadingTests: XCTestCase {
    private func file(_ name: String, pages: Int = 10) -> LocalPDF {
        LocalPDF(url: URL(fileURLWithPath: "/sandbox/" + name), title: name, comicID: "1", platform: .jmcomic,
                 tags: [], pages: pages, bytes: 10, date: .distantPast)
    }

    private func sandbox() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    @MainActor func testLegacyPageAndExplicitReadingIntent() throws {
        let root = sandbox()
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }
        let item = file("legacy.pdf")
        let url = root.appendingPathComponent("library.json")
        defaults.set(5, forKey: "pdfPage:legacy.pdf")
        defaults.set(true, forKey: "pdfRememberPage")
        let library = LocalPDFLibraryState(documents: root, persistenceURL: url, legacyDefaults: defaults)
        let store = library.reading
        let legacy = try XCTUnwrap(store.history(in: [item]).first)
        XCTAssertEqual(legacy.page, 5)
        XCTAssertEqual(legacy.date, Date.distantPast)
        XCTAssertEqual(store.initialPage(for: item.id, count: 10, requested: nil, remember: false), 0)
        XCTAssertEqual(store.initialPage(for: item.id, count: 10, requested: nil, remember: true), 5)
        XCTAssertEqual(store.initialPage(for: item.id, count: 10, requested: 4, remember: false), 4)
        XCTAssertEqual(store.initialPage(for: item.id, count: 3, requested: 99, remember: true), 2)
        XCTAssertEqual(store.initialPage(for: item.id, count: 3, requested: -1, remember: true), 0)
        try store.record(item.id, page: 7, count: 10)
        let reopened = LocalPDFLibraryState(documents: root, persistenceURL: url, legacyDefaults: defaults)
        XCTAssertEqual(reopened.reading.history(in: [item]).first?.page, 7)
        try reopened.reading.clearHistory()
        XCTAssertNil(defaults.object(forKey: "pdfPage:legacy.pdf"))
        XCTAssertTrue(defaults.bool(forKey: "pdfRememberPage"))
        XCTAssertTrue(LocalPDFLibraryState(documents: root, persistenceURL: url, legacyDefaults: defaults)
            .reading.history(in: [item]).isEmpty)
    }

    @MainActor func testHistoryKeepsOneVisitAndOnlyOffersVisibleUnfinishedFiles() throws {
        let store = PDFReadingStore(url: nil)
        let first = file("a.pdf"), second = file("b.pdf"), other = file("hidden.pdf")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try store.record(first.id, page: 0, count: 10, date: now.addingTimeInterval(-60))
        XCTAssertTrue(store.history(in: [first]).isEmpty)
        try store.record(first.id, page: 1, count: 10)
        XCTAssertTrue(store.history(in: [first]).isEmpty)
        try store.record(second.id, page: 9, count: 10, date: now.addingTimeInterval(-40))
        try store.record(first.id, page: 3, count: 10, date: now)
        try store.record(other.id, page: 7, count: 10, date: now)
        try store.record(first.id, page: 10, count: 10)
        try store.record(first.id, page: -1, count: 10)
        let history = store.history(in: [second, first])
        XCTAssertEqual(history.map(\.id), [first.id, second.id])
        XCTAssertEqual(history.filter { !$0.finished }.map(\.page), [3])
        XCTAssertEqual(history.first?.progress, 0.4)
        XCTAssertTrue(store.history(in: [file(first.id, pages: 0)]).isEmpty)
        XCTAssertEqual(store.history(in: [file(first.id, pages: 2)]).first?.page, 1)
        try store.removeHistory([first.id])
        XCTAssertEqual(store.history(in: [first, second]).map(\.id), [second.id])
    }

    func testContinueReadingThresholdsKeepExactPosition() {
        func item(_ pageNumber: Int, total: Int = 12) -> PDFReadingItem {
            PDFReadingItem(file: file("one.pdf", pages: total), page: pageNumber - 1, date: .now)
        }
        XCTAssertFalse(item(1).canContinue)
        XCTAssertFalse(item(2).canContinue)
        XCTAssertTrue(item(3).canContinue)
        XCTAssertTrue(item(6).canContinue)
        for page in 7...12 {
            XCTAssertTrue(item(page).finished)
            XCTAssertFalse(item(page).canContinue)
            XCTAssertEqual(item(page).page, page - 1)
        }
        XCTAssertFalse(item(1, total: 2).canContinue)
        XCTAssertFalse(item(3, total: 8).canContinue)
    }

    func testIndependentDeveloperSwitchesDoNotLeaveInvisibleFilters() throws {
        let old = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(Preferences()))
        var preferences = old
        let filter = ShelfFilter(collection: "test", reading: .reading, author: "A")
        XCTAssertFalse(ShelfFeatures(old).permitted(filter).active)
        preferences.pdfCollectionsEnabled = true
        XCTAssertEqual(ShelfFeatures(preferences).permitted(filter), ShelfFilter(collection: "test"))
        preferences.advancedFilterEnabled = true
        XCTAssertEqual(ShelfFeatures(preferences).permitted(filter), filter)
        preferences.pdfCollectionsEnabled = false
        XCTAssertEqual(ShelfFeatures(preferences).permitted(filter), ShelfFilter(reading: .reading, author: "A"))
    }

    func testCalendarGroupsByLocalDayNotElapsedHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 0, minute: 5)))
        let groups = [0, -600, -90_000].map { seconds in
            PDFReadingItem(file: file("one.pdf"), page: 0, date: now.addingTimeInterval(Double(seconds)))
                .period(now: now, calendar: calendar)
        }
        XCTAssertEqual(groups, [.today, .yesterday, .earlier])
    }

    @MainActor func testBookmarksRoundTripAndSurviveClearingHistory() throws {
        let root = sandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("reading.json")
        let a = file("a.pdf"), b = file("b.pdf")
        let store = PDFReadingStore(url: url)
        try store.record(a.id, page: 4, count: a.pages)
        try store.setBookmark(a.id, page: 7, count: a.pages, note: "note")
        try store.setBookmark(a.id, page: 0, count: a.pages, note: "")
        try store.setBookmark(a.id, page: 7, count: a.pages, note: "  备注📚\n")
        try store.setBookmark(a.id, page: 10, count: a.pages, note: "out of bounds")
        try store.setBookmark(b.id, page: 7, count: b.pages, note: "copy")
        try store.clearHistory()
        let restored = PDFReadingStore(url: url)
        XCTAssertTrue(restored.history(in: [a, b]).isEmpty)
        XCTAssertEqual(restored.bookmarks(for: a.id, count: 20), [
            PDFBookmark(page: 0, note: ""), PDFBookmark(page: 7, note: "备注📚")
        ])
        XCTAssertEqual(restored.bookmarks(for: a.id, count: 3).map(\.page), [0])
        try restored.setBookmark(a.id, page: 7, count: a.pages, note: nil)
        let reopened = PDFReadingStore(url: url)
        XCTAssertFalse(reopened.hasHistory)
        XCTAssertEqual(reopened.bookmarks(for: a.id, count: a.pages).map(\.page), [0])
        XCTAssertEqual(reopened.bookmarks(for: b.id, count: b.pages).first?.note, "copy")
    }

    @MainActor func testUnreadableDataIsNeverOverwritten() throws {
        let root = sandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("reading.json")
        let broken = Data("invalid".utf8)
        try broken.write(to: url)
        let store = PDFReadingStore(url: url)
        XCTAssertThrowsError(try store.record("bad.pdf", page: 2, count: 3))
        XCTAssertThrowsError(try store.setBookmark("bad.pdf", page: 0, count: 1, note: ""))
        XCTAssertThrowsError(try store.clearHistory())
        XCTAssertEqual(try Data(contentsOf: url), broken)
    }

    func testReaderUsesVisibleAreaAndShortLastPage() {
        let viewport = CGRect(x: 0, y: 0, width: 300, height: 600)
        let frames = [0: CGRect(x: 0, y: -300, width: 300, height: 800),
                      1: CGRect(x: 0, y: 500, width: 300, height: 100)]
        XCTAssertEqual(PDFReaderViewport.page(in: frames, viewport: viewport, count: 3), 0)
        XCTAssertEqual(PDFReaderViewport.page(in: frames, viewport: viewport, count: 2), 1)
        XCTAssertNil(PDFReaderViewport.page(in: [:], viewport: viewport, count: 2))
    }

    func testImmersionExcludesEdgesInBothOrientations() {
        for size in [CGSize(width: 390, height: 800), CGSize(width: 800, height: 390)] {
            XCTAssertTrue(PDFReaderViewport.isCenter(CGPoint(x: size.width / 2, y: size.height / 2), size: size))
            for fraction in [0.1, 0.9] as [CGFloat] {
                XCTAssertFalse(PDFReaderViewport.isCenter(CGPoint(x: size.width * fraction, y: size.height / 2), size: size))
                XCTAssertFalse(PDFReaderViewport.isCenter(CGPoint(x: size.width / 2, y: size.height * fraction), size: size))
            }
        }
    }
}
