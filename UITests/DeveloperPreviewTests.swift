import XCTest

final class DeveloperPreviewTests: XCTestCase {
    @MainActor func testDeveloperPreviewsAndQueueLayout() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture-v120", "--long-library-fixture", "--pdf-reader-fixture", "--dark-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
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
        for id in ["enableOnlinePreview", "enableThumbnailPreview"] {
            let toggle = app.switches[id]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            if toggle.value as? String != "1" {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            }
            XCTAssertEqual(toggle.value as? String, "1", "Switch did not turn on: \(id)")
        }
        app.buttons["BackButton"].tap()
        app.buttons["完成"].tap()
        tabs.buttons["漫画推荐"].tap()
        let a = app.buttons["comicCard-10002"]
        let b = app.buttons["comicCard-10003"]
        let c = app.buttons["comicCard-10004"]
        XCTAssertTrue(c.waitForExistence(timeout: 10))
        XCTAssertEqual(a.frame.minY, b.frame.minY, accuracy: 2)
        XCTAssertEqual(b.frame.minY, c.frame.minY, accuracy: 2)
        XCTAssertLessThan(a.frame.maxX, b.frame.minX)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "three-column-dark"; attachment.lifetime = .keepAlways; add(attachment)
        a.press(forDuration: 1)
        let online = app.buttons["在线预览"]
        XCTAssertTrue(online.waitForExistence(timeout: 5)); online.tap()
        XCTAssertTrue(app.staticTexts["没有可预览的图片。"].waitForExistence(timeout: 10))
        app.buttons["完成"].tap()
        tabs.buttons["PDF 预览"].tap()
        XCTAssertTrue(app.buttons["localPDF-连续阅读检查 [JMComic 90001].pdf"].waitForExistence(timeout: 10))
    }
}
