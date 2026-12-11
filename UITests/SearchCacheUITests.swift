import XCTest

final class SearchCacheUITests: XCTestCase {
    @MainActor func testCachedSearchBlacklistAndCacheDeletion() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture-v120", "--dark-fixture", "--slow-search-fixture", "--long-library-fixture",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let tabs = app.segmentedControls["libraryTabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 20))
        tabs.buttons["漫画推荐"].tap()
        let more = app.buttons["libraryMore-漫画推荐"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap(); app.buttons["switchPreviewMode"].tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        print("CONTROL_CAPTURE searching-notice-drag \(Date().timeIntervalSince1970) 6")
        start.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 2)
        let notice = app.descendants(matching: .any)["sharedNoticeCapsule"].firstMatch
        XCTAssertTrue(notice.exists)
        let query = "slow-cache-" + UUID().uuidString.lowercased()
        app.buttons["openComicSearch"].tap()
        let field = app.textFields["comicSearchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText(query)
        app.buttons["submitComicSearch"].tap()
        let card = app.descendants(matching: .any)["comicCard-30001"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 65))
        card.press(forDuration: 0.8)
        app.buttons["拉入黑名单"].tap()
        XCTAssertTrue(card.waitForDisappearance(timeout: 5))
        app.buttons["openComicSearch"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.buttons["submitComicSearch"].tap()
        let cached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            notice.label.contains("搜索完成") && !notice.label.contains("正在搜索")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [cached], timeout: 5), .completed)
        XCTAssertFalse(card.exists)
        more.tap(); app.buttons["分类"].tap()
        XCTAssertFalse(card.exists)
        XCTAssertFalse(app.buttons["pdfCategory-漫画推荐:other"].exists)
        app.buttons["settings"].tap()
        app.buttons["cacheSettings"].tap()
        let cacheLink = app.buttons["searchCacheUsage"]
        for _ in 0..<4 where !cacheLink.isHittable { app.swipeUp() }
        cacheLink.tap()
        let cacheRow = app.buttons[query]
        for _ in 0..<4 where !cacheRow.isHittable { app.swipeUp() }
        XCTAssertTrue(cacheRow.waitForExistence(timeout: 5))
        XCTAssertFalse((cacheRow.value as? String ?? "").isEmpty)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "search-cache-settings"; screenshot.lifetime = .keepAlways; add(screenshot)
        cacheRow.tap()
        XCTAssertTrue(app.buttons["删除"].waitForExistence(timeout: 5))
        app.buttons["删除"].tap()
        XCTAssertTrue(cacheRow.waitForDisappearance(timeout: 5))
    }
}
