import StoreKitTest
import UIKit
import XCTest

/// FB-206: on an iPad the root tabs are `.sidebarAdaptable`, and a reader pushed in a tab's
/// stack hid the tab bar while, on iOS 27, the tabs' sidebar still slid in over the page from
/// a swipe at the leading edge — where the reader's swipe back is. A reader now takes the
/// sidebar away for as long as it is on screen (`keepsRootTabSidebarAway()`), so that swipe
/// leaves it. On iOS 18 and 26 the swipe always went back; there the reader takes away a
/// sidebar that was open (FB-279, the second test).
///
/// The reader is pushed from 作品詳情, as every detail page pushes one; a book tapped on an
/// iPad's shelf opens in a cover over the tabs, where there is no sidebar to pull.
/// `-seed-shelf` books have no content file: the reader that opens has nothing to show, and
/// asks for the sidebar all the same (`BookReaderView`).
final class IPadReaderSidebarUITests: XCTestCase {
    private var storeKitSession: SKTestSession?

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLeadingEdgeSwipeLeavesAPushedReaderWithoutOpeningTheSidebar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the sidebar is an iPad's")
        if #unavailable(iOS 18.0) { throw XCTSkip("the root tabs have a sidebar from iOS 18") }

        storeKitSession = try StoreKitTestSessions.fresh(StoreKitTestSessions.yueduPro())
        addUIInterruptionMonitor(withDescription: "System permission prompt") { alert in
            alert.buttons.element(boundBy: 0).tap()
            return true
        }
        let app = XCUIApplication()
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES",
                               "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-yd_root_tab_visible_ids", "(bookshelf, settings)",
                               "-bookLayoutIsGrid", "NO", "-bookSortOrder", "manual",
                               "-seed-shelf", "ungrouped"]
        app.launch()

        // 書架 → the first book's ••• → 作品詳情 → its reading button.
        let list = app.descendants(matching: .any)["home_book_list"]
        XCTAssertTrue(list.waitForExistence(timeout: 30), app.debugDescription)
        let more = list.buttons.matching(NSPredicate(format: "label == %@", "更多")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), app.debugDescription)
        more.tap()
        let showWork = app.buttons["作品詳情"].firstMatch
        XCTAssertTrue(showWork.waitForExistence(timeout: 10), app.debugDescription)
        showWork.tap()

        let read = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["繼續閱讀", "立即閱讀", "開始閱讀"])
        ).firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 20), app.debugDescription)
        // The sidebar's own rows, which are in the tree only while it is open.
        let sidebarRow = app.cells.containing(NSPredicate(format: "label == %@", "設定")).firstMatch
        XCTAssertFalse(sidebarRow.exists, "the sidebar is closed on 作品詳情\n\(app.debugDescription)")
        read.tap()
        XCTAssertTrue(waitUntilGone(read), "the reader covers 作品詳情\n\(app.debugDescription)")
        // The seeded book has no file, which the reader says in an alert over the page.
        let noFile = app.alerts.buttons["確定"].firstMatch
        if noFile.waitForExistence(timeout: 10) { noFile.tap() }
        XCTAssertTrue(waitUntilGone(noFile), app.debugDescription)
        attachScreenshot(of: app, named: "reader pushed from 作品詳情")

        // From the leading edge to well past the middle of the page, so that where the finger
        // lifts decides the pop: UIKit finishes an interactive pop let go past half way, and
        // one let go short of it only if the finger is still moving fast enough. A drag to
        // 0.45 lifted at 41% and about 500 pt/s, the drag slowing as it ends, and UIKit
        // finished one such pop and cancelled the next: 1 run in 5 passed on an idle iPad
        // simulator (iOS 26.5, 2026-12-04), with the swipe recognised every time.
        let window = app.windows.firstMatch
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 1, dy: 0))
        edge.press(forDuration: 0.05,
                   thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)),
                   withVelocity: 900, thenHoldForDuration: 0)

        attachScreenshot(of: app, named: "after the leading-edge swipe")
        XCTAssertFalse(sidebarRow.waitForExistence(timeout: 3),
                       "the swipe opened the tabs' sidebar over the reader\n\(app.debugDescription)")
        XCTAssertTrue(read.waitForExistence(timeout: 10),
                      "the swipe left the reader for 作品詳情\n\(app.debugDescription)")
    }

    /// FB-279: with the tabs' sidebar open, a reader pushed in a tab's stack came up beside it
    /// and the sidebar stayed over the page (iPadOS 26). The text and comic readers of 作品詳情,
    /// a 線上 book's page, 青空文庫 and 公共圖書館 are pushed, which is how a book opened from
    /// 探索 or a search result is read; 書架, 自動接續閱讀, an imported book, 搜索's 最近閱讀,
    /// the browser, and the audiobook and video players open in a cover over the tabs.
    /// The sidebar closes for the reader and is open again after it.
    @MainActor
    func testAnOpenSidebarClosesForAPushedReaderAndOpensAgainAfterIt() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the sidebar is an iPad's")
        if #unavailable(iOS 18.0) { throw XCTSkip("the root tabs have a sidebar from iOS 18") }
        // Landscape, where an open sidebar stays beside the page: in portrait it floats over
        // the tab and the next tap outside it closes it (iPadOS 26.5).
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = try launchSeededShelf()

        let list = app.descendants(matching: .any)["home_book_list"]
        XCTAssertTrue(list.waitForExistence(timeout: 30), app.debugDescription)
        // The sidebar's own rows, which are in the tree only while it is open.
        let sidebarRow = app.cells.containing(NSPredicate(format: "label == %@", "設定")).firstMatch
        // A fresh install starts with it open in landscape on iPadOS 26.5; open it otherwise.
        if !sidebarRow.waitForExistence(timeout: 3) {
            let toggle = app.buttons["ToggleSideBar"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)
            toggle.tap()
        }
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 10), "the sidebar is open\n\(app.debugDescription)")

        let more = list.buttons.matching(NSPredicate(format: "label == %@", "更多")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), app.debugDescription)
        more.tap()
        let showWork = app.buttons["作品詳情"].firstMatch
        XCTAssertTrue(showWork.waitForExistence(timeout: 10), app.debugDescription)
        showWork.tap()
        let read = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["繼續閱讀", "立即閱讀", "開始閱讀"])
        ).firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(sidebarRow.exists, "作品詳情 keeps the sidebar\n\(app.debugDescription)")
        read.tap()
        // The seeded book has no file, which the reader says in an alert over the page.
        let noFile = app.alerts.buttons["確定"].firstMatch
        if noFile.waitForExistence(timeout: 10) { noFile.tap() }
        XCTAssertTrue(waitUntilGone(noFile), app.debugDescription)
        let back = app.buttons["reader_back_button"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 20), "the reader opens\n\(app.debugDescription)")
        attachScreenshot(of: app, named: "reader pushed with the sidebar open")
        XCTAssertTrue(waitUntilGone(sidebarRow),
                      "the sidebar stayed over the reader\n\(app.debugDescription)")
        // 深色 changes a setting the root tabs read: they are drawn again, and the sidebar
        // stays away.
        let dark = app.buttons["深色"].firstMatch
        XCTAssertTrue(dark.waitForExistence(timeout: 10), app.debugDescription)
        dark.tap()
        let light = app.buttons["白天"].firstMatch
        XCTAssertTrue(light.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(sidebarRow.exists, "the sidebar came back over the reader\n\(app.debugDescription)")
        attachScreenshot(of: app, named: "reader after 深色")
        light.tap()
        XCTAssertTrue(dark.waitForExistence(timeout: 10), app.debugDescription)

        back.tap()
        XCTAssertTrue(read.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 10),
                      "the sidebar is open again after the reader\n\(app.debugDescription)")
        attachScreenshot(of: app, named: "作品詳情 after the reader")
    }

    /// An iPhone has no sidebar, and its readers ask all the same: the tab bar is back, with
    /// its tabs, once the reader has closed.
    @MainActor
    func testTheTabBarIsBackAfterAReaderOnAnIPhone() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "the iPad has its own test")

        storeKitSession = try StoreKitTestSessions.fresh(StoreKitTestSessions.yueduPro())
        addUIInterruptionMonitor(withDescription: "System permission prompt") { alert in
            alert.buttons.element(boundBy: 0).tap()
            return true
        }
        let app = XCUIApplication()
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES",
                               "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-yd_root_tab_visible_ids", "(bookshelf, settings)",
                               "-bookLayoutIsGrid", "NO", "-bookSortOrder", "manual",
                               "-seed-shelf", "ungrouped"]
        app.launch()

        let list = app.descendants(matching: .any)["home_book_list"]
        XCTAssertTrue(list.waitForExistence(timeout: 30), app.debugDescription)
        let settingsTab = app.tabBars.buttons["設定"].firstMatch
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 10), app.debugDescription)
        let row = list.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "測試書1")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()

        let noFile = app.alerts.buttons["確定"].firstMatch
        if noFile.waitForExistence(timeout: 10) { noFile.tap() }
        let back = app.buttons["reader_back_button"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 20), "the reader opens\n\(app.debugDescription)")
        XCTAssertFalse(settingsTab.isHittable, "the reader hides the tab bar")
        back.tap()

        XCTAssertTrue(list.waitForExistence(timeout: 20), app.debugDescription)
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == YES"), object: settingsTab)
        XCTAssertEqual(XCTWaiter().wait(for: [hittable], timeout: 10), .completed,
                       "the tab bar is back after the reader\n\(app.debugDescription)")
        XCTAssertTrue(app.tabBars.buttons["書架"].firstMatch.isSelected, app.debugDescription)
        attachScreenshot(of: app, named: "tab bar after the reader")
    }

    /// A book tapped on an iPad's shelf opens in a full-screen cover, which had no back gesture:
    /// the swipe in from the leading edge did nothing there (FB-206). It closes the cover now,
    /// and a swipe that starts away from the edge still does not.
    @MainActor
    func testLeadingEdgeSwipeClosesTheShelfsCoverReaderOnAnIPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPhone's shelf pushes its reader")
        let app = try launchSeededShelf()

        let list = app.descendants(matching: .any)["home_book_list"]
        XCTAssertTrue(list.waitForExistence(timeout: 30), app.debugDescription)
        let row = list.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "測試書1")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()

        // The seeded book has no file, which the reader says in an alert over the page.
        let noFile = app.alerts.buttons["確定"].firstMatch
        if noFile.waitForExistence(timeout: 10) { noFile.tap() }
        XCTAssertTrue(waitUntilGone(noFile), app.debugDescription)
        // The shelf stays in the tree under a cover; its row is only out of reach.
        let back = app.buttons["reader_back_button"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 20), "the cover reader opens\n\(app.debugDescription)")
        XCTAssertFalse(row.isHittable, "the cover reader is over the shelf")
        attachScreenshot(of: app, named: "cover reader from 書架")

        let window = app.windows.firstMatch
        // Across the middle of the page: not the edge, so the reader stays.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.05,
                   thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)),
                   withVelocity: 900, thenHoldForDuration: 0)
        XCTAssertFalse(waitUntilHittable(row, timeout: 3),
                       "a swipe away from the edge closed the reader\n\(app.debugDescription)")
        XCTAssertTrue(back.exists, app.debugDescription)
        if noFile.waitForExistence(timeout: 2) { noFile.tap() }

        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 1, dy: 0))
        edge.press(forDuration: 0.05,
                   thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)),
                   withVelocity: 900, thenHoldForDuration: 0)
        XCTAssertTrue(waitUntilHittable(row, timeout: 10),
                      "the leading-edge swipe left the cover reader for 書架\n\(app.debugDescription)")
        XCTAssertTrue(waitUntilGone(back), app.debugDescription)
        attachScreenshot(of: app, named: "after the leading-edge swipe on the cover")
    }

    @MainActor
    private func launchSeededShelf() throws -> XCUIApplication {
        storeKitSession = try StoreKitTestSessions.fresh(StoreKitTestSessions.yueduPro())
        addUIInterruptionMonitor(withDescription: "System permission prompt") { alert in
            alert.buttons.element(boundBy: 0).tap()
            return true
        }
        let app = XCUIApplication()
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES",
                               "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-yd_root_tab_visible_ids", "(bookshelf, settings)",
                               "-bookLayoutIsGrid", "NO", "-bookSortOrder", "manual",
                               "-seed-shelf", "ungrouped"]
        app.launch()
        return app
    }

    @MainActor
    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == YES"), object: element)
        return XCTWaiter().wait(for: [hittable], timeout: timeout) == .completed
    }

    @MainActor
    private func waitUntilGone(_ element: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == NO"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: 20) == .completed
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
