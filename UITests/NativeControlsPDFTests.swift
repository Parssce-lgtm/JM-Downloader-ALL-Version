import XCTest
import UIKit

final class NativeControlsPDFTests: XCTestCase {
    @MainActor func testTabScrubbingSurvivesProgressUpdatesAndPageSwipes() {
        for dark in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-fixture-v120", "--long-library-fixture", "--progress-stress-fixture",
                                   dark ? "--dark-fixture" : "--light-fixture",
                                   "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            app.launch()
            let tabs = app.segmentedControls["libraryTabs"]
            XCTAssertTrue(tabs.waitForExistence(timeout: 15))
            let originalFrame = tabs.frame
            XCTAssertTrue(tabs.buttons["漫画收藏"].isSelected)
            let name = dark ? "scrub-dark" : "scrub-light"
            capture(app, name + "-start")
            let selected = tabs.buttons["漫画收藏"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let downloads = tabs.buttons["下载任务"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            print("CONTROL_CAPTURE \(name)-selected \(Date().timeIntervalSince1970) 7")
            selected.press(forDuration: 0.3, thenDragTo: downloads, withVelocity: .slow, thenHoldForDuration: 2)
            XCTAssertTrue(tabs.buttons["下载任务"].isSelected)
            XCTAssertTrue(app.buttons["startAll"].waitForExistence(timeout: 5))

            let unselected = tabs.buttons["PDF 预览"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let recommendations = tabs.buttons["漫画推荐"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            print("CONTROL_CAPTURE \(name)-full-width \(Date().timeIntervalSince1970) 8")
            unselected.press(forDuration: 0.3, thenDragTo: recommendations, withVelocity: .slow, thenHoldForDuration: 2)
            XCTAssertTrue(tabs.buttons["漫画推荐"].isSelected)
            XCTAssertTrue(app.scrollViews["libraryScroll-漫画推荐"].waitForExistence(timeout: 5))

            let pager = app.descendants(matching: .any)["libraryPager"].firstMatch
            pager.swipeRight()
            XCTAssertTrue(tabs.buttons["漫画收藏"].isSelected)
            XCTAssertTrue(app.scrollViews["libraryScroll-漫画收藏"].waitForExistence(timeout: 5))
            print("CONTROL_CAPTURE \(name)-after-swipe \(Date().timeIntervalSince1970) 7")
            selected.press(forDuration: 0.2, thenDragTo: recommendations, withVelocity: .slow, thenHoldForDuration: 1)
            XCTAssertTrue(tabs.buttons["漫画推荐"].isSelected)
            // Repeated direction changes must not let an earlier page selection
            // overwrite the last gesture, or recreate/resize the control.
            for title in ["下载任务", "漫画推荐", "漫画收藏"] {
                tabs.buttons[title].tap()
                XCTAssertTrue(tabs.buttons[title].isSelected)
            }
            XCTAssertEqual(tabs.frame, originalFrame)
            XCTAssertEqual(app.segmentedControls.matching(identifier: "libraryTabs").count, 1)
            capture(app, name + "-finished")
            app.terminate()
        }
    }

    @MainActor func testPDFSheetAppearanceAndNativePullToDismiss() {
        for dark in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-fixture-v120", "--pdf-reader-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            app.launchArguments += [dark ? "--dark-fixture" : "--light-fixture"]
            app.launch()
            let tabs = app.segmentedControls["libraryTabs"]
            XCTAssertTrue(tabs.waitForExistence(timeout: 15))
            tabs.buttons["PDF 预览"].tap()
            let file = app.buttons["localPDF-连续阅读检查 [JMComic 90001].pdf"]
            XCTAssertTrue(file.waitForExistence(timeout: 10)); file.tap()
            let scroll = app.scrollViews["pdfContinuousReader"]
            XCTAssertTrue(scroll.waitForExistence(timeout: 10))
            let bar = app.navigationBars.containing(.button, identifier: "pdfReaderMore").firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            capture(app, dark ? "pdf-dark-native-header" : "pdf-light-native-header")
            // Average the navigation bar, rather than reading an app-provided
            // flag: this catches a white sheet over an otherwise dark app.
            let brightness = averageBrightness(bar.screenshot().image)
            if dark { XCTAssertLessThan(brightness, 0.4) }
            else { XCTAssertGreaterThan(brightness, 0.6) }
            scroll.swipeUp()
            XCTAssertTrue(scroll.exists)
            capture(app, dark ? "pdf-dark-scrolled-edge" : "pdf-light-scrolled-edge")
            // Dismiss from the native top bar, even while the PDF is scrolled.
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            start.press(forDuration: 0.05, thenDragTo: end)
            expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: scroll)
            waitForExpectations(timeout: 5)
            XCTAssertTrue(file.isHittable)
            file.tap()
            XCTAssertTrue(scroll.waitForExistence(timeout: 10))
            app.buttons["pdfReaderMore"].tap()
            app.buttons["关闭阅读"].tap()
            XCTAssertTrue(file.waitForExistence(timeout: 5))
            let openSearch = app.buttons["openLocalPDFSearch"]
            openSearch.tap()
            let searchField = app.textFields["localPDFSearch"]
            XCTAssertTrue(searchField.waitForExistence(timeout: 5))
            searchField.tap()
            searchField.typeText("90001")
            app.buttons["submitLocalPDFSearch"].tap()
            XCTAssertTrue(file.exists)
            capture(app, dark ? "pdf-search-dark" : "pdf-search-light")
            openSearch.tap()
            app.buttons["settings"].tap()
            let account = app.buttons["accountSettings"]
            XCTAssertTrue(account.waitForExistence(timeout: 5))
            capture(app, dark ? "settings-dark-monochrome" : "settings-light-monochrome")
            account.tap()
            XCTAssertTrue(app.switches["记住账号"].waitForExistence(timeout: 5))
            capture(app, dark ? "account-dark-monochrome" : "account-light-monochrome")
            app.terminate()
        }
    }
    @MainActor func testReaderControlsIgnorePageBrightness() {
        for dark in [true, false] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-fixture-v120", "--pdf-reader-fixture", "--pdf-contrast-fixture",
                                   dark ? "--dark-fixture" : "--light-fixture", "-interfaceLanguage", "zh-Hans",
                                   "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-pdfRememberPage", "NO"]
            app.launch()
            let tabs = app.segmentedControls["libraryTabs"]
            XCTAssertTrue(tabs.waitForExistence(timeout: 15))
            tabs.buttons["PDF 预览"].tap()
            let file = app.buttons["localPDF-连续阅读检查 [JMComic 90001].pdf"]
            XCTAssertTrue(file.waitForExistence(timeout: 10))
            file.tap()
            let more = app.buttons["pdfReaderMore"]
            let bar = app.navigationBars.containing(.button, identifier: "pdfReaderMore").firstMatch
            XCTAssertTrue(app.scrollViews["pdfContinuousReader"].waitForExistence(timeout: 10))
            var previous: [Double]?
            for index in 0...1 {
                let page = app.descendants(matching: .any)["pdfReaderPage-\(index)"].firstMatch
                XCTAssertTrue(page.waitForExistence(timeout: 6))
                XCTAssertTrue(more.waitForExistence(timeout: 5))
                let header = averageBrightness(bar.screenshot().image)
                let button = averageBrightness(more.screenshot().image)
                more.tap()
                // The native menu has no app-owned container. Sample the actual menu
                // rows, including the part of the glass furthest from the toolbar.
                let memory = app.buttons["页数记忆"].firstMatch
                let close = app.buttons["关闭阅读"].firstMatch
                XCTAssertTrue(memory.waitForExistence(timeout: 5))
                XCTAssertTrue(close.waitForExistence(timeout: 5))
                let values = [header, button, averageBrightness(memory.screenshot().image),
                              averageBrightness(close.screenshot().image)]
                for (offset, value) in values.enumerated() {
                    if dark { XCTAssertLessThan(value, 0.42) }
                    else { XCTAssertGreaterThan(value, 0.6) }
                    if let previous { XCTAssertEqual(value, previous[offset], accuracy: 0.06) }
                }
                previous = values
                capture(app, "reader-controls-\(dark ? "dark" : "light")-\(index)")
                if index == 0 {
                    app.buttons["页数定位"].tap()
                    app.buttons["2"].tap()
                }
            }
            app.terminate()
        }
    }

    private func averageBrightness(_ image: UIImage) -> Double {
        guard let image = image.cgImage else { XCTFail("Missing header image"); return -1 }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / 765
    }
    @MainActor func testMoreMenusStayOpenAndKeepTextFramesDuringProgress() {
        for (moduleIndex, module) in ["下载任务", "漫画收藏", "漫画推荐"].enumerated() {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-fixture-v120", "--menu-progress-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            app.launch()
            let tabs = app.segmentedControls["libraryTabs"]
            XCTAssertTrue(tabs.waitForExistence(timeout: 15))
            tabs.buttons[module].tap()
            let more = module == "下载任务" ? app.buttons["任务操作"] : app.buttons["libraryMore-" + module]
            more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let item = app.buttons[module == "下载任务" ? "选择任务" : "选择漫画"]
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            let original = item.frame
            capture(app, "menu-before-" + module)
            print("CONTROL_CAPTURE menu-\(moduleIndex) \(Date().timeIntervalSince1970) 12")
            // The fixture publishes progress bursts while the native menu is open.
            Thread.sleep(forTimeInterval: 11)
            XCTAssertTrue(item.exists)
            XCTAssertTrue(item.isHittable)
            XCTAssertEqual(item.frame.minY, original.minY, accuracy: 1)
            XCTAssertEqual(item.frame.height, original.height, accuracy: 1)
            capture(app, "menu-after-" + module)
            item.tap()
            XCTAssertTrue(app.staticTexts["已选 0"].waitForExistence(timeout: 5))
            app.terminate()
        }
    }
    @MainActor func testPDFPagesAreSeamlessAndKeepHeightAfterReverseScrolling() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture-v120", "--pdf-reader-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let tabs = app.segmentedControls["libraryTabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 15))
        tabs.buttons["PDF 预览"].tap()
        let file = app.buttons["localPDF-连续阅读检查 [JMComic 90001].pdf"]
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.tap()
        let scroll = app.scrollViews["pdfContinuousReader"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        let first = app.descendants(matching: .any)["pdfReaderPage-0"].firstMatch
        let next = app.descendants(matching: .any)["pdfReaderPage-1"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(next.exists)
        XCTAssertEqual(first.frame.maxY, next.frame.minY, accuracy: 1)
        XCTAssertFalse(app.staticTexts["1 / 4"].exists)
        capture(app, "pdf-joined-pages-top")
        print("CONTROL_CAPTURE pdf-scroll \(Date().timeIntervalSince1970) 15")
        for _ in 0..<3 { scroll.swipeUp() }
        capture(app, "pdf-joined-pages-bottom")
        for _ in 0..<4 { scroll.swipeDown() }
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.frame.height / first.frame.width, 1.5, accuracy: 0.02)
        XCTAssertEqual(first.frame.maxY, next.frame.minY, accuracy: 1)
        capture(app, "pdf-joined-pages-returned")
    }
    @MainActor func testDarkNativePickerDragMatchesStandaloneSystemControl() {
        for reference in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-fixture-v120", "--dark-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            if reference { app.launchArguments += ["--native-picker-reference"] }
            app.launch()
            let tabs = app.segmentedControls["libraryTabs"]
            XCTAssertTrue(tabs.waitForExistence(timeout: 15))
            XCTAssertTrue(tabs.buttons["漫画收藏"].isSelected)
            capture(app, reference ? "reference-dark-picker-start" : "app-dark-picker-start")
            let left = tabs.buttons["下载任务"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let right = tabs.buttons["漫画推荐"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            print("CONTROL_CAPTURE \(reference ? "picker-reference" : "picker-app") \(Date().timeIntervalSince1970) 6")
            left.press(forDuration: 0.3, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 2)
            XCTAssertTrue(tabs.buttons["漫画推荐"].isSelected)
            capture(app, reference ? "reference-dark-picker-drag-end" : "app-dark-picker-drag-end")
            let selected = tabs.buttons["漫画推荐"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            print("CONTROL_CAPTURE \(reference ? "selected-reference" : "selected-app") \(Date().timeIntervalSince1970) 6")
            selected.press(forDuration: 0.3, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 2)
            XCTAssertTrue(tabs.buttons["下载任务"].isSelected)
            capture(app, reference ? "reference-selected-drag-end" : "app-selected-drag-end")
            app.terminate()
        }
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
