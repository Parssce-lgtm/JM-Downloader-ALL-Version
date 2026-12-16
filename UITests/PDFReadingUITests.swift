import XCTest

final class PDFReadingUITests: XCTestCase {
    private let filename = "连续阅读检查 [JMComic 90001].pdf"

    @MainActor private func openReader(resumeFixture: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture-v120", "--pdf-reader-fixture", "-pdfRememberPage", "NO",
                               "-interfaceLanguage", "zh-Hans", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if resumeFixture { app.launchArguments.append("--pdf-resume-fixture") }
        app.launch()
        let tabs = app.segmentedControls["libraryTabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 15))
        tabs.buttons["PDF 预览"].tap()
        let file = app.buttons["localPDF-" + filename]
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.tap()
        XCTAssertTrue(app.scrollViews["pdfContinuousReader"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor private func menuAction(_ label: String, in app: XCUIApplication, reader: Bool = true) {
        let menu = app.buttons[reader ? "pdfReaderMore" : "localPDFMore"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let action = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
    }

    @MainActor func testSingleTapEdgesAndScrollingDoNotEnterImmersion() {
        let app = openReader()
        let reader = app.scrollViews["pdfContinuousReader"]
        let menu = app.buttons["pdfReaderMore"]
        reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(menu.isHittable)
        reader.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).doubleTap()
        XCTAssertTrue(menu.isHittable)
        reader.swipeUp()
        XCTAssertTrue(menu.isHittable)
        reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        expectation(for: NSPredicate(format: "exists == false OR hittable == false"), evaluatedWith: menu)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(reader.exists)
        reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        expectation(for: NSPredicate(format: "exists == true AND hittable == true"), evaluatedWith: menu)
        waitForExpectations(timeout: 5)
    }

    @MainActor func testReadingEntryPointsAndBookmarkJumpWithAutomaticMemoryOff() {
        let app = openReader(resumeFixture: true)
        let reader = app.scrollViews["pdfContinuousReader"]
        menuAction("书签", in: app)
        let add = app.buttons["bookmarkCurrentPDFPage"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(app.buttons["jumpPDFBookmark-0"].waitForExistence(timeout: 5))
        app.buttons["closePDFBookmarks"].tap()
        menuAction("页数定位", in: app)
        let third = app.buttons["3"]
        XCTAssertTrue(third.waitForExistence(timeout: 5))
        third.tap()
        menuAction("关闭阅读", in: app)
        let section = app.buttons["pdfCategory-reading"]
        XCTAssertTrue(section.waitForExistence(timeout: 5))
        section.tap()
        let resume = app.buttons["resumePDF-" + filename]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(reader.waitForExistence(timeout: 10))
        menuAction("书签", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(add.label, "添加第 3 页书签")
        app.buttons["jumpPDFBookmark-0"].tap()
        let first = app.descendants(matching: .any)["pdfReaderPage-0"].firstMatch
        expectation(for: NSPredicate(format: "exists == true AND hittable == true"), evaluatedWith: first)
        waitForExpectations(timeout: 5)
        menuAction("关闭阅读", in: app)
        menuAction("阅读历史", in: app, reader: false)
        let row = app.buttons["historyPDF-" + filename]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.swipeLeft()
        let remove = app.buttons["删除"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(app.staticTexts["暂无阅读历史"].waitForExistence(timeout: 5))
        app.buttons["closePDFHistory"].tap()
        XCTAssertFalse(resume.exists)
        XCTAssertTrue(app.buttons["localPDF-" + filename].waitForExistence(timeout: 5))
    }
}
