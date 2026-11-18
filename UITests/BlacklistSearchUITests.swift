import XCTest

final class BlacklistSearchUITests: XCTestCase {
    @MainActor func testUnifiedBlacklistMenuLegacyRowsAndRemoval() {
        let app = launch(["--legacy-blacklist-fixture"])
        let tabs = app.segmentedControls["libraryTabs"]
        let card = app.descendants(matching: .any)["comicCard-10002"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.press(forDuration: 0.7)
        XCTAssertTrue(app.buttons["拉入黑名单"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["隐藏漫画"].exists); XCTAssertFalse(app.buttons["不喜欢该漫画"].exists)
        app.buttons["拉入黑名单"].tap()
        XCTAssertTrue(card.waitForDisappearance(timeout: 5))
        tabs.buttons["下载任务"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["sharedNoticeCapsule"].firstMatch.waitForDisappearance(timeout: 5))
        let task = app.descendants(matching: .any)["jobCard-10002"].firstMatch
        task.press(forDuration: 0.7)
        XCTAssertTrue(app.buttons["拉入黑名单"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["排除该漫画"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.91)).tap()
        app.buttons["settings"].tap()
        XCTAssertFalse(app.buttons["comicSettings"].exists)
        app.buttons["tagBlacklist"].tap()
        XCTAssertTrue(app.navigationBars["黑名单"].waitForExistence(timeout: 5))
        let toggle = app.descendants(matching: .any)["blacklistToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5)); toggle.tap()
        let restore = app.buttons["removeBlacklist-jmcomic:10002"]
        for _ in 0..<3 where !restore.isHittable { app.swipeUp() }
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        capture(app, "blacklist-classic-cards")
        restore.tap()
        XCTAssertTrue(restore.waitForDisappearance(timeout: 5))
        let legacy = app.buttons["removeBlacklist-jmcomic:10003"]
        XCTAssertTrue(legacy.exists); legacy.tap()
        for _ in 0..<3 where !toggle.isHittable { app.swipeDown() }
        toggle.tap()
        XCTAssertFalse(app.buttons["removeBlacklist-jmcomic:10001"].exists)
        capture(app, "blacklist-collapsed")
        app.navigationBars["黑名单"].buttons.firstMatch.tap(); app.buttons["完成"].tap()
        tabs.buttons["漫画收藏"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
    }

    @MainActor func testPDFBlacklistRestoresSourceThroughUnifiedPage() {
        let app = launch(["--pdf-menu-fixture", "--reset-pdf-menu-fixture"])
        let tabs = app.segmentedControls["libraryTabs"]
        tabs.buttons["PDF 预览"].tap()
        let file = app.buttons["localPDF-本地保留检查 [JMComic 91001].pdf"]
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.press(forDuration: 0.7)
        XCTAssertTrue(app.buttons["拉入黑名单"].waitForExistence(timeout: 5))
        app.buttons["拉入黑名单"].tap()
        XCTAssertTrue(file.waitForDisappearance(timeout: 5))
        app.buttons["settings"].tap(); app.buttons["tagBlacklist"].tap()
        app.descendants(matching: .any)["blacklistToggle"].firstMatch.tap()
        let restore = app.buttons["removeBlacklist-jmcomic:91001"]
        for _ in 0..<2 where !restore.isHittable { app.swipeUp() }
        XCTAssertTrue(restore.waitForExistence(timeout: 5)); restore.tap()
        app.navigationBars["黑名单"].buttons.firstMatch.tap(); app.buttons["完成"].tap()
        XCTAssertTrue(file.waitForExistence(timeout: 5))
    }

    @MainActor func testSearchAnimationAndEstimatedProgressCompleteNormally() {
        let app = launch(["--slow-search-fixture"])
        app.segmentedControls["libraryTabs"].buttons["漫画推荐"].tap()
        app.buttons["openComicSearch"].tap()
        let field = app.textFields["comicSearchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText("slow")
        app.buttons["submitComicSearch"].tap()
        XCTAssertTrue(app.staticTexts["librarySearching"].waitForExistence(timeout: 5))
        let progress = app.descendants(matching: .any)["sharedNoticeCapsule"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let before = progress.label
        XCTAssertTrue(before.contains("正在搜索"), before)
        print("SEARCH_PROGRESS_BEFORE \(before)")
        print("CONTROL_CAPTURE searching-artwork \(Date().timeIntervalSince1970) 6")
        let advancing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let current = app.descendants(matching: .any)["sharedNoticeCapsule"].firstMatch.label
            print("SEARCH_PROGRESS_CURRENT \(current)")
            return current.contains("正在搜索") && current != before
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [advancing], timeout: 12), .completed)
        XCTAssertFalse(progress.label.contains("100%"))
        capture(app, "search-new-animation")
        let result = app.descendants(matching: .any)["comicCard-30001"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 65))
        XCTAssertFalse(progress.label.contains("正在搜索"))
        XCTAssertTrue(progress.label.contains("搜索完成"))
    }

    @MainActor func testSettingsDetailTitlesUseInlineStyle() {
        let app = launch([])
        app.buttons["settings"].tap()
        for (identifier, title) in [("themeSettings", "主题设置"), ("cacheSettings", "缓存与下载目录"), ("developerSettings", "开发者功能"), ("tagBlacklist", "黑名单"), ("accountSettings", "账号设置")] {
            let link = app.buttons[identifier]
            for _ in 0..<2 where !link.isHittable { app.swipeDown() }
            link.tap()
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            XCTAssertLessThanOrEqual(bar.staticTexts[title].frame.height, 27)
            capture(app, "inline-" + identifier)
            bar.buttons.firstMatch.tap()
        }
    }

    @MainActor private func launch(_ extras: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture-v120", "--dark-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + extras
        app.launch(); XCTAssertTrue(app.segmentedControls["libraryTabs"].waitForExistence(timeout: 15))
        return app
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
