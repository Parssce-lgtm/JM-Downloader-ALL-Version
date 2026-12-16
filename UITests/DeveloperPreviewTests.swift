import XCTest

final class DeveloperPreviewTests: XCTestCase {
    @MainActor func testDeveloperPreviewsAndQueueLayout() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture-v120", "--long-library-fixture", "--thumbnail-layout-fixture", "--pdf-reader-fixture", "--dark-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let tabs = app.segmentedControls["libraryTabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 15))
        tabs.buttons["下载任务"].tap()
        let start = app.buttons["startAll"]
        let status = app.staticTexts["漫画下载状态"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(status.frame.minY, start.frame.maxY)
        app.buttons["settings"].tap()
        let developer = app.buttons["developerSettings"]
        if !developer.isHittable { app.swipeUp() }
        XCTAssertTrue(developer.waitForExistence(timeout: 5)); developer.tap()
        XCTAssertFalse(app.switches["enableThumbnailPreview"].exists)
        do {
            let toggle = app.switches["enableOnlinePreview"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            if toggle.value as? String != "1" {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            }
            XCTAssertEqual(toggle.value as? String, "1", "Online preview did not turn on")
        }
        let brightness = app.sliders["comicBrightnessSlider"]
        XCTAssertTrue(brightness.waitForExistence(timeout: 5))
        XCTAssertTrue(brightness.isEnabled)
        XCTAssertTrue(app.staticTexts["3 档 · 100% 亮度"].exists)
        brightness.adjust(toNormalizedSliderPosition: 0)
        XCTAssertTrue(app.staticTexts["1 档 · 50% 亮度"].waitForExistence(timeout: 3))
        brightness.adjust(toNormalizedSliderPosition: 1)
        XCTAssertTrue(app.staticTexts["3 档 · 100% 亮度"].waitForExistence(timeout: 3))
        brightness.adjust(toNormalizedSliderPosition: 0.5)
        XCTAssertTrue(app.staticTexts["2 档 · 70% 亮度"].waitForExistence(timeout: 3))
        let onlinePreview = app.switches["enableOnlinePreview"]
        let thumb = onlinePreview.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
        thumb.tap()
        XCTAssertEqual(onlinePreview.value as? String, "0")
        let settings = XCTAttachment(screenshot: app.screenshot())
        settings.name = "developer-settings-dark-switches"
        settings.lifetime = .keepAlways
        add(settings)
        thumb.tap()
        XCTAssertEqual(onlinePreview.value as? String, "1")
        app.buttons["BackButton"].tap()
        let settingsAfterReturn = XCTAttachment(screenshot: app.screenshot())
        settingsAfterReturn.name = "settings-after-back"
        settingsAfterReturn.lifetime = .keepAlways
        add(settingsAfterReturn)
        app.buttons["完成"].tap()
        let switchMode = app.buttons["switchPreviewMode"]
        for (tab, menu) in [("下载任务", "任务操作"), ("漫画收藏", "libraryMore-漫画收藏"),
                            ("PDF 预览", "localPDFMore")] {
            tabs.buttons[tab].tap()
            app.buttons[menu].tap()
            XCTAssertTrue(switchMode.waitForExistence(timeout: 5))
            switchMode.tap()
        }
        tabs.buttons["漫画推荐"].tap()
        let more = app.buttons["libraryMore-漫画推荐"]
        more.tap()
        XCTAssertTrue(switchMode.waitForExistence(timeout: 5))
        switchMode.tap()
        XCTAssertTrue(app.buttons["cover-10002"].waitForExistence(timeout: 5))
        more.tap()
        switchMode.tap()
        let a = app.descendants(matching: .any)["comicCard-10002"].firstMatch
        let b = app.descendants(matching: .any)["comicCard-10003"].firstMatch
        let c = app.descendants(matching: .any)["comicCard-10004"].firstMatch
        XCTAssertTrue(c.waitForExistence(timeout: 10))
        XCTAssertEqual(a.frame.minY, b.frame.minY, accuracy: 2)
        XCTAssertEqual(b.frame.minY, c.frame.minY, accuracy: 2)
        XCTAssertLessThan(a.frame.maxX, b.frame.minX)
        XCTAssertLessThan(b.frame.maxX, c.frame.minX)
        XCTAssertFalse(app.staticTexts["列表漫画 4"].exists)
        let downloading = app.buttons["thumbnailProgress-10002"]
        let exporting = app.buttons["thumbnailProgress-10004"]
        XCTAssertEqual(downloading.value as? String, "下载中 25%")
        XCTAssertEqual(exporting.value as? String, "生成 PDF 25%")
        XCTAssertLessThan(downloading.frame.midY, a.frame.midY)
        XCTAssertGreaterThan(downloading.frame.midX, a.frame.midX)
        let scroll = app.scrollViews["libraryScroll-漫画推荐"]
        XCTAssertGreaterThanOrEqual(scroll.frame.maxY, app.frame.maxY - 2)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "three-column-dark"; attachment.lifetime = .keepAlways; add(attachment)
        b.press(forDuration: 1)
        XCTAssertTrue(app.buttons["下载漫画"].waitForExistence(timeout: 5))
        let online = app.buttons["在线预览"]
        XCTAssertTrue(online.waitForExistence(timeout: 5)); online.tap()
        XCTAssertTrue(app.staticTexts["没有可预览的图片。"].waitForExistence(timeout: 10))
        app.buttons["完成"].tap()
        let newCard = app.descendants(matching: .any)["comicCard-10005"].firstMatch
        XCTAssertTrue(newCard.waitForExistence(timeout: 5))
        newCard.press(forDuration: 1)
        app.buttons["下载漫画"].tap()
        XCTAssertTrue(app.buttons["thumbnailProgress-10005"].waitForExistence(timeout: 3))
        let searchButton = app.buttons["openComicSearch"]
        let recommendationSearch = searchButton.frame
        searchButton.tap()
        XCTAssertTrue(app.textFields["comicSearchField"].waitForExistence(timeout: 5))
        let searchShot = XCTAttachment(screenshot: app.screenshot())
        searchShot.name = "dark-search-outline"
        searchShot.lifetime = .keepAlways
        add(searchShot)
        tabs.buttons["PDF 预览"].tap()
        let pdfSearch = app.buttons["openLocalPDFSearch"]
        XCTAssertTrue(pdfSearch.waitForExistence(timeout: 5))
        XCTAssertEqual(pdfSearch.frame.minX, recommendationSearch.minX, accuracy: 2)
        XCTAssertEqual(pdfSearch.frame.midY, recommendationSearch.midY, accuracy: 2)
        XCTAssertTrue(app.buttons["localPDF-连续阅读检查 [JMComic 90001].pdf"].waitForExistence(timeout: 10))
    }
}
