import XCTest

final class PDFCategoryAnimationTests: XCTestCase {
    @MainActor func testCategoryExpansionStaysBelowHeaderInBothAppearances() {
        for dark in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-fixture-v120", "--pdf-category-fixture", "--progress-stress-fixture",
                                   dark ? "--dark-fixture" : "--light-fixture",
                                   "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            app.launch()
            let tabs = app.segmentedControls["libraryTabs"]
            XCTAssertTrue(tabs.waitForExistence(timeout: 20))
            tabs.buttons["PDF 预览"].tap()
            let header = app.buttons["pdfCategory-tag:展开检查"]
            let next = app.buttons["pdfCategory-other"]
            XCTAssertTrue(header.waitForExistence(timeout: 20))
            XCTAssertTrue(next.waitForExistence(timeout: 5))
            let closedHeader = header.frame
            let closedNext = next.frame
            let name = dark ? "pdf-category-dark" : "pdf-category-light"
            capture(app, name + "-closed")
            for cycle in 0..<3 {
                if cycle == 0 { print("CONTROL_CAPTURE \(name)-open \(Date().timeIntervalSince1970) 3") }
                header.tap()
                XCTAssertEqual(header.value as? String, "已展开")
                let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "localPDF-展开检查")).allElementsBoundByIndex
                    .filter { $0.isHittable }.min { $0.frame.minY < $1.frame.minY }
                XCTAssertNotNil(first)
                if let first { XCTAssertGreaterThanOrEqual(first.frame.minY, header.frame.maxY, "Cards must remain below the category header") }
                XCTAssertEqual(header.frame.minY, closedHeader.minY, accuracy: 1)
                if cycle == 0 { capture(app, name + "-expanded") }
                if cycle == 0 { print("CONTROL_CAPTURE \(name)-close \(Date().timeIntervalSince1970) 3") }
                header.tap()
                XCTAssertEqual(header.value as? String, "已收起")
                let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    abs(next.frame.minY - closedNext.minY) <= 1
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
                XCTAssertEqual(next.frame.minY, closedNext.minY, accuracy: 1)
            }
            header.doubleTap()
            XCTAssertEqual(header.value as? String, "已展开")
            let scroll = app.scrollViews["localPDFScroll"]
            for _ in 0..<3 { scroll.swipeUp() }
            let tail = app.buttons["localPDF-展开检查 01 [JMComic 94001].pdf"]
            XCTAssertTrue(tail.exists, "Items beyond the animated twelve must still be present")
            capture(app, name + "-all-items")
            app.terminate()
        }
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
