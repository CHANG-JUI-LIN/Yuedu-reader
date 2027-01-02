import XCTest

/// Serve Tests/iOS/yuedu appTests/Fixtures/VideoStill on localhost:18795.
final class VideoPictureSeekUITests: XCTestCase {
    @MainActor
    func testPictureDragAndTenSecondButtonsSeekTheSourceVideo() throws {
        continueAfterFailure = false
        let app = try openFixtureVideo()

        let pause = app.buttons["暫停"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 30), app.debugDescription)
        pause.tap()
        let slider = app.sliders["播放進度"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        func seconds() throws -> Int {
            let value = try XCTUnwrap(slider.value as? String)
            let components = try XCTUnwrap(value.components(separatedBy: "，").first).split(separator: ":")
            return try XCTUnwrap(Int(try XCTUnwrap(components.last)))
        }
        func capture(_ name: String) throws {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name + "-\(try seconds())s"
            shot.lifetime = .keepAlways
            add(shot)
        }
        let start = try seconds()
        try capture("276-起點")
        app.buttons["快轉 10 秒"].tap()
        XCTAssertEqual(try seconds(), start + 10)
        try capture("276-快轉")
        app.buttons["倒退 10 秒"].tap()
        XCTAssertEqual(try seconds(), start)
        try capture("276-倒退")

        // Start on the picture, well above the timeline.
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.38))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.38))
        from.press(forDuration: 0, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertGreaterThan(try seconds(), start + 3)
        try capture("273-畫面拖曳")

        for (label, landscape) in [("轉為直向", false), ("轉為橫向", true)] {
            let rotate = app.buttons[label]
            XCTAssertTrue(rotate.waitForExistence(timeout: 5))
            rotate.tap()
            let window = app.windows.firstMatch
            let rotated = NSPredicate { _, _ in
                landscape ? window.frame.width > window.frame.height : window.frame.height > window.frame.width
            }
            expectation(for: rotated, evaluatedWith: nil)
            waitForExpectations(timeout: 8)
        }
    }

    /// FB-372: the controls hid only after a touch, so a video left to play kept them over the
    /// picture. The fixture is 20 s long; they come back when it ends.
    @MainActor
    func testControlsHideOnceTheVideoPlaysAndReturnWhenItEnds() throws {
        continueAfterFailure = false
        let app = try openFixtureVideo()

        // Nothing touches the screen from here on.
        let pause = app.buttons["暫停"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(pause.waitForNonExistence(timeout: 10), app.debugDescription)
        let timeline = app.sliders["播放進度"].firstMatch
        XCTAssertFalse(timeline.exists)
        XCTAssertTrue(timeline.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.buttons["播放"].firstMatch.exists, app.debugDescription)
    }

    /// Opens the fixture through a source whose search script calls `java.openVideoPlayer`.
    /// The player keeps its position per link, so each test plays a link of its own, from the start.
    @MainActor
    private func openFixtureVideo() throws -> XCUIApplication {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let base = "http://localhost:18795"
        let source: [String: Any] = [
            "bookSourceName": "Video gesture fixture", "bookSourceUrl": base, "enabled": true,
            "searchUrl": base + "/?q={{key}}",
            "ruleSearch": ["bookList": "@js:java.openVideoPlayer('" + base + "/video-rate-hls.m3u8?" + UUID().uuidString + "','Gesture fixture'); []"]
        ]
        try JSONSerialization.data(withJSONObject: [source]).write(to: folder.appendingPathComponent("book_sources.json"))
        let app = XCUIApplication()
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES", "-AppleLanguages", "(zh-Hant)",
                               "-AppleLocale", "zh_TW", "-yd_source_disclaimer_accepted", "YES", "-book-source-store-dir", folder.path]
        app.launch()
        let search = app.tabBars.buttons["搜尋"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        // A tap while the page is still coming in can leave the field without the keyboard, and
        // typing then fails the test. Not `expectation(for:evaluatedWith:)`: it is the test's own,
        // and `waitForExpectations` would wait for it a second time.
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        field.tap()
        if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 5) != .completed {
            field.tap()
            XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 10), .completed,
                           app.debugDescription)
        }
        field.typeText("gesture\n")
        return app
    }
}
