import StoreKitTest
import XCTest

/// 搜尋 → 搜尋範圍 (FB-329): while the sheet's own source search is active, its ✓ stays on screen
/// and saves the scope; the reader no longer has to end the search with its ✕ first.
///
/// Two local book sources, never asked anything: the test only picks among them.
final class SearchSourceScopeSheetUITests: XCTestCase {
    private var directory: URL!
    /// iOS 17.5 asks for an Apple ID as the app reads StoreKit, over every page, unless a test
    /// session answers it (`StoreKitTestSessions`).
    private var storeKitSession: SKTestSession?

    override func setUpWithError() throws {
        continueAfterFailure = false
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchSourceScopeSheet-\(UUID().uuidString)")
        let sources = directory.appendingPathComponent("sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        func source(_ name: String, host: String, group: String) -> [String: Any] {
            [
                "bookSourceName": name,
                "bookSourceUrl": "http://\(host).localhost:18799",
                "bookSourceGroup": group,
                "bookSourceType": 0,
                "searchUrl": "http://\(host).localhost:18799/search?q={{key}}",
                "ruleSearch": ["bookList": "class.book", "name": "tag.h3@text"],
                "enabled": true,
            ]
        }
        try JSONSerialization.data(withJSONObject: [source("Alpha Scope", host: "alpha", group: "Group One"),
                                                    source("Beta Scope", host: "beta", group: "Group One")])
            .write(to: sources.appendingPathComponent("book_sources.json"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// A group is picked with one tap and searches both its sources (FB-402).
    @MainActor
    func testPicksAGroup() throws {
        let scope = try openScopeSheet()
        let app = XCUIApplication()
        let group = app.buttons["Group One"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5), app.debugDescription)
        group.tap()
        XCTAssertTrue(group.isSelected, app.debugDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "scope-sheet-group"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["完成"].firstMatch.tap()

        XCTAssertTrue(scope.waitForExistence(timeout: 5), app.debugDescription)
        expectation(for: NSPredicate(format: "value CONTAINS %@", "2"), evaluatedWith: scope)
        waitForExpectations(timeout: 5)
    }

    /// Opens 搜尋範圍 on 自選來源配置; returns the chip that opened it.
    @MainActor
    private func openScopeSheet() throws -> XCUIElement {
        storeKitSession = try StoreKitTestSessions.fresh(StoreKitTestSessions.yueduPro())
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-no-official-modules",
                               "-onboarding.completed", "YES", "-yd_source_disclaimer_accepted", "YES",
                               // Not the scope the other test here saved.
                               "-yd_search_source_scope_mode", "all", "-yd_search_source_scope_selected_urls", "()",
                               "-yd_search_source_scope_selected_groups", "()",
                               "-book-source-store-dir", directory.appendingPathComponent("sources").path]
        app.launch()

        let tab = app.tabBars.buttons["搜尋"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), app.debugDescription)
        tab.tap()
        let scope = app.buttons["搜尋範圍"].firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(scope.value as? String, "全部來源配置")
        scope.tap()

        let custom = app.buttons["自選來源配置"].firstMatch
        XCTAssertTrue(custom.waitForExistence(timeout: 5), app.debugDescription)
        custom.tap()
        return scope
    }

    @MainActor
    func testConfirmStaysWhileSearchingSources() throws {
        let scope = try openScopeSheet()
        let app = XCUIApplication()

        let field = app.searchFields["搜尋來源配置"].firstMatch
        if !field.waitForExistence(timeout: 3) {
            // iOS 17 keeps the field in the bar's drawer, hidden until the list is pulled down.
            let list = app.buttons["全選"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            list.press(forDuration: 0.05, thenDragTo: list.withOffset(CGVector(dx: 0, dy: 200)))
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap()
        // Latin letters: typing Chinese through XCUITest submits early on the iOS 27 simulator.
        field.typeText("Alpha")

        let row = app.buttons["Alpha Scope"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Beta Scope"].exists, "the search narrows the list")
        row.tap()

        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 3), "✓ is on screen while searching\n\(app.debugDescription)")
        XCTAssertTrue(done.isHittable, app.debugDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "scope-sheet-searching"
        attachment.lifetime = .keepAlways
        add(attachment)
        done.tap()

        XCTAssertTrue(scope.waitForExistence(timeout: 5), app.debugDescription)
        let saved = NSPredicate(format: "value CONTAINS %@", "1")
        expectation(for: saved, evaluatedWith: scope)
        waitForExpectations(timeout: 5)
    }
}
