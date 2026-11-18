import XCTest
import UIKit

final class AppearanceLibraryTests: XCTestCase {
    @MainActor func testAppearanceDragsKeepNativeGlassAndHideIconSelector() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture-v120", "--light-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 15))
        app.buttons["settings"].tap()
        app.buttons["themeSettings"].tap()
        let picker = app.segmentedControls["appearanceControl"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["App 图标"].exists)
        let original = picker.frame
        for (startTitle, endTitle) in [("跟随系统", "深色"), ("深色", "浅色"), ("浅色", "深色"), ("深色", "浅色")] {
            let from = picker.buttons[startTitle].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let to = picker.buttons[endTitle].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            print("CONTROL_CAPTURE appearance-\(endTitle) \(Date().timeIntervalSince1970) 7")
            from.press(forDuration: 0.15, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1)
            XCTAssertTrue(picker.buttons[endTitle].isSelected)
            let bar = app.navigationBars["主题设置"]
            let dark = endTitle == "深色"
            let appearance = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let value = self.brightness(bar.screenshot().image)
                return dark ? value < 0.4 : value > 0.6
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [appearance], timeout: 5), .completed)
            XCTAssertEqual(picker.frame, original)
            capture(app, "appearance-" + endTitle)
        }
        app.navigationBars["主题设置"].buttons.firstMatch.tap()
        app.buttons["完成"].tap()
        let tabs = app.segmentedControls["libraryTabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        print("CONTROL_CAPTURE appearance-return-tabs \(Date().timeIntervalSince1970) 7")
        tabs.buttons["漫画推荐"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.15, thenDragTo: tabs.buttons["下载任务"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 1)
        XCTAssertTrue(tabs.buttons["下载任务"].isSelected)
        XCTAssertTrue(app.buttons["startAll"].waitForExistence(timeout: 5))
    }

    @MainActor func testFeedMenusOmitDetailsWhileCoverTapStillWorks() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture-v120", "--dark-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let tabs = app.segmentedControls["libraryTabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 15))
        for title in ["漫画收藏", "漫画推荐"] {
            tabs.buttons[title].tap()
            let card = app.descendants(matching: .any)["comicCard-10002"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            card.press(forDuration: 0.7)
            XCTAssertTrue(app.buttons["查看作者信息"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["详细信息"].exists)
            capture(app, "menu-" + title)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap()
            app.buttons["cover-10002"].tap()
            XCTAssertTrue(app.navigationBars["封面详情"].waitForExistence(timeout: 5))
            let cover = app.images["detailCoverImage"]
            XCTAssertTrue(cover.waitForExistence(timeout: 10))
            XCTAssertEqual(cover.frame.width / cover.frame.height, 0.75, accuracy: 0.015)
            capture(app, "cover-" + title)
            app.buttons["完成"].tap()
        }
    }

    private func brightness(_ image: UIImage) -> Double {
        guard let image = image.cgImage else { return -1 }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / 765
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
