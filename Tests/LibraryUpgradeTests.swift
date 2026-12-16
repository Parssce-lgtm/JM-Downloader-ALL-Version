import XCTest
import UIKit
@testable import JMDownloader

final class LibraryUpgradeTests: XCTestCase {
    private func comic(_ id: String) -> Comic { Comic(id: id, title: "Test " + id) }

    @MainActor func testQueueOrderControlsSchedulerWithoutChangingTaskIdentity() {
        let store = AppStore(inMemory: true)
        let a = DownloadJob(owner: "a", comic: comic("1"), state: .downloading)
        let b = DownloadJob(owner: "a", comic: comic("2"), state: .paused)
        let c = DownloadJob(owner: "b", comic: comic("3"))
        store.jobs = [a,b,c]
        store.prioritize(c.id)
        XCTAssertEqual(store.jobs.map(\.id), [c.id,b.id,a.id])
        XCTAssertEqual(store.schedulable.map(\.owner), ["b","a"])
        XCTAssertEqual(store.visibleJobs.first?.id, c.id)
        store.applyQueueOrder([a.id,c.id])
        XCTAssertEqual(store.jobs.map(\.id), [a.id,b.id,c.id])
        XCTAssertEqual(store.jobs[1].state, .paused)
        var meter = TransferMeter()
        meter.receive(1000, now: 1)
        XCTAssertNil(meter.label(remaining: 6))
        meter.receive(5000, now: 3)
        XCTAssertTrue(meter.label(remaining: 6)?.hasSuffix("0:12") == true)
    }

    func testQRAndSelectionPlan() throws {
        let code = try ComicDownloadCode.share(comics: [comic("1"),comic("2"),comic("3")]).code
        let image = try XCTUnwrap(DownloadQR.image(code))
        let png = try XCTUnwrap(image.pngData())
        XCTAssertEqual(try DownloadQR.scan(png), code)
        XCTAssertNil(DownloadQR.image(String(repeating: "x", count: 3000)))
        let plan = try ComicDownloadCode.planImport(code, enabled: true, scanning: false, downloadedKeys: [], jobs: [],
            account: { _ in "mock" }, blacklist: { _ in [] }, known: { _ in [] }, blocked: { _ in false },
            selection: ["jmcomic:2"])
        XCTAssertEqual(plan.queued["mock"]?.map(\.id), ["2"])
    }

    func testSubscriptionsDoNotRedownloadBackCatalog() {
        var rule = AuthorSubscription()
        XCTAssertTrue(rule.ingest([comic("1"),comic("2")]).isEmpty)
        XCTAssertEqual(rule.ingest([comic("3"),comic("2"),comic("3")]).map(\.id), ["3"])
        XCTAssertEqual(rule.unread, ["3"])
        XCTAssertTrue(rule.ingest([comic("3")]).isEmpty)
    }

    func testTrashRestoresWithoutReplacingConflictsAndExpires() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = root.appendingPathComponent(".PDFTrash")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("test.pdf")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try Data([1]).write(to: file)
        try PDFTrash.put(file, root: bin, now: now)
        let row = try XCTUnwrap(PDFTrash.entries(in: bin, now: now).first)
        try Data([2]).write(to: file)
        XCTAssertThrowsError(try PDFTrash.restore(row, to: root))
        XCTAssertEqual(try Data(contentsOf: file), Data([2]))
        try FileManager.default.removeItem(at: file)
        try PDFTrash.restore(row, to: root)
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        try PDFTrash.put(file, root: bin, now: now)
        XCTAssertTrue(try PDFTrash.entries(in: bin, now: now.addingTimeInterval(31*86400)).isEmpty)
    }

    func testDuplicateHashAndShelfFilters() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try [1,2,3].map { index -> LocalPDF in
            let url = root.appendingPathComponent("\(index).pdf")
            try Data([index == 3 ? 2 : 1]).write(to: url)
            return LocalPDF(url: url, title: "Title", comicID: String(index), platform: .jmcomic,
                            tags: ["abc","xyz"], pages: 12, bytes: 1, date: .now)
        }
        let matches = try await PDFTrash.duplicates(files)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(Set(matches[0].map(\.id)), ["1.pdf","2.pdf"])
        let groups: [String: Set<String>] = ["C": [files[0].comicKey]]
        var filter = ShelfFilter(collection: "C", reading: .new, included: "abc,xyz", minPages: "10")
        XCTAssertTrue(filter.accepts(files[0], collections: groups, progress: nil))
        XCTAssertFalse(filter.accepts(files[1], collections: groups, progress: nil))
        filter.excluded = "xyz"
        XCTAssertFalse(filter.accepts(files[0], collections: groups, progress: nil))
    }

    @MainActor func testTransferExcludesCredentialsAndMergesWithoutLosingBookmarks() throws {
        let source = AppStore(inMemory: true)
        source.account = "fixture-account"
        source.preferences.proxyHost = "private-host"
        source.libraries[source.account] = Library(savedAuthors: ["Writer"])
        source.libraries[source.account]?.dislikedComicKeys = ["jmcomic:12"]
        try source.pdfLibrary.updateArrangement { $0.collections = ["Test": ["jmcomic:1"]] }
        try source.pdfLibrary.reading.record("one.pdf", page: 3, count: 10)
        try source.pdfLibrary.reading.setBookmark("one.pdf", page: 3, count: 10, note: "incoming")
        let data = try source.transferSnapshot().encoded()
        let json = String(decoding: data, as: UTF8.self)
        for text in ["fixture-account","private-host","directoryBookmark","password","cookies","token"] {
            XCTAssertFalse(json.contains(text))
        }
        let target = AppStore(inMemory: true)
        target.account = "target"
        try target.pdfLibrary.reading.setBookmark("one.pdf", page: 3, count: 10, note: "local")
        let backup = try LibraryTransfer.decode(data)
        try target.mergeTransfer(backup, applyOptions: false)
        try target.mergeTransfer(backup, applyOptions: false)
        XCTAssertEqual(target.libraries["target"]?.savedAuthors, ["Writer"])
        XCTAssertTrue(target.blacklistedComicKeys.contains("jmcomic:12"))
        XCTAssertEqual(target.pdfLibrary.arrangement.collections?["Test"], ["jmcomic:1"])
        XCTAssertEqual(target.pdfLibrary.reading.initialPage(for: "one.pdf", count: 10, requested: nil, remember: true), 3)
        XCTAssertEqual(target.pdfLibrary.reading.bookmarks(for: "one.pdf", count: 10).first?.note, "local")
        XCTAssertThrowsError(try LibraryTransfer.decode(Data("{}".utf8)))
    }
}
