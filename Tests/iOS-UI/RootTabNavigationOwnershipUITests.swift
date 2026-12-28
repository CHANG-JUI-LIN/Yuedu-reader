import XCTest

/// A tab keeps its one navigation controller when a tab before it is shown or hidden.
///
/// iOS 17's TabView rebuilt the selected tab whenever a tab before it came or went, and the
/// rebuilt NavigationStack got a second navigation controller while the first still held
/// its root (traced on iOS 17.5 with lldb: the old controller stayed in the hierarchy,
/// popped to its root, and the new one in the window had no view controllers). iOS 17.5
/// left the tab blank; iOS 17.0 crashed with "Layout requested for visible navigation bar …
/// top item belongs to a different navigation bar" (Crashlytics
/// fe741015e1cc320abea6275cd5f79a02, on 书架). 设置 is the tab on screen while 探索 is hidden
/// from 底部标签栏, so it is the one checked here; 书架, after 探索 too, must still draw.
final class RootTabNavigationOwnershipUITests: XCTestCase {
    /// Every tab shown. Passed at each launch, so a run starts from the full bar whatever an
    /// earlier run left saved.
    private static let allTabs = "(explore, bookshelf, library, settings, search)"
    /// 书架, 资源库, 设置 and 搜索.
    private static let tabsWithoutExplore = "(bookshelf, library, settings, search)"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // XCTest runs a UI test's teardown on the main thread.
    override func tearDownWithError() throws {
        try MainActor.assumeIsolated { try Self.restoreSavedTabs() }
    }

    @MainActor
    func testTabsStillDrawAfterATabBeforeThemIsHidden() throws {
        let app = try Self.launch()
        // Visit 书架 first: a tab's stack is only built when the tab is first shown.
        Self.open("书架", in: app)
        XCTAssertTrue(Self.shelfOptions(in: app).waitForExistence(timeout: 10), "书架 never showed")

        Self.openTabCustomization(in: app)
        Self.flip("探索", in: app)
        XCTAssertFalse(Self.tab("探索", in: app).exists, "探索 is still on the tab bar")

        // 设置 was rebuilt with the tab set: its root or the page left open, not a blank bar.
        let settingsRoot = app.buttons["settings_account_row"].firstMatch
        let tabsPage = app.switches["搜索"].firstMatch
        let drawn = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in settingsRoot.exists || tabsPage.exists }, object: nil
        )
        XCTAssertEqual(XCTWaiter().wait(for: [drawn], timeout: 10), .completed,
                       "设置 is blank after 探索 was hidden: \(app.debugDescription)")

        Self.open("书架", in: app)
        XCTAssertTrue(
            Self.shelfOptions(in: app).waitForExistence(timeout: 10),
            "书架 is blank after 探索 was hidden: \(app.debugDescription)"
        )
    }

    /// Crashlytics fe741015 on iOS 26.4.2 (3.0.3 build 161), as its breadcrumbs tell it: 搜索
    /// moved before 设置, 探索 hidden, 资源库 looked at and then hidden too, and the same
    /// exception on 搜索 a few seconds later. These steps alone never brought it back on iOS
    /// 26.4.1: `.tabItem` tabs threw only when the tabs changed within a moment of a tab switch,
    /// about once in 50 random changes, too soon after a tap for a UI test to reach.
    @MainActor
    func testSearchMovedBeforeSettingsStillDrawsAfterTabsBeforeItAreHidden() throws {
        let app = try Self.launch(order: "(explore, bookshelf, library, search, settings)")
        Self.open("搜索", in: app)
        XCTAssertTrue(Self.searchField(in: app).waitForExistence(timeout: 10), "搜索 never showed")

        Self.openTabCustomization(in: app)
        Self.flip("探索", in: app)
        Self.open("资源库", in: app)
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 10), "资源库 never showed")
        Self.hideLibrary(in: app)
        Self.assertTabsDraw(in: app)
    }

    /// The default order, where 搜索 is last and takes the search role.
    @MainActor
    func testSearchStillDrawsAfterLibraryBeforeItIsHidden() throws {
        let app = try Self.launch(tabs: Self.tabsWithoutExplore)
        Self.open("搜索", in: app)
        XCTAssertTrue(Self.searchField(in: app).waitForExistence(timeout: 10), "搜索 never showed")

        Self.hideLibrary(in: app)
        Self.assertTabsDraw(in: app)
    }

    // MARK: - Helpers

    @MainActor
    private static func searchField(in app: XCUIApplication) -> XCUIElement {
        app.searchFields.firstMatch
    }

    @MainActor
    private static func hideLibrary(in app: XCUIApplication) {
        openTabCustomization(in: app)
        flip("资源库", in: app)
        XCTAssertFalse(tab("资源库", in: app).exists, "资源库 is still on the tab bar")
    }

    /// Twice round the tabs: the exception is thrown by a layout pass, which can come with a
    /// later switch than the first.
    @MainActor
    private static func assertTabsDraw(in app: XCUIApplication) {
        for round in 1...2 {
            open("搜索", in: app)
            XCTAssertTrue(searchField(in: app).waitForExistence(timeout: 10),
                          "搜索 is blank after 资源库 was hidden (round \(round)): \(app.debugDescription)")
            open("书架", in: app)
            XCTAssertTrue(shelfOptions(in: app).waitForExistence(timeout: 10),
                          "书架 is blank after 资源库 was hidden (round \(round)): \(app.debugDescription)")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Under a StoreKit test session: without one, iOS 17.5 puts a system Apple ID sign-in over
    /// the app on every launch.
    @MainActor
    private static func launch(tabs: String = allTabs, order: String = "()") throws -> XCUIApplication {
        _ = try StoreKitTestSessions.fresh(StoreKitTestSessions.yueduPro())
        let app = XCUIApplication()
        // Pro: 底部标签栏 is a Pro setting.
        app.launchArguments = ["-onboarding.completed", "YES", "-debug-force-pro",
                               "-yd_root_tab_visible_ids", tabs, "-yd_root_tab_order_ids", order,
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(tab("书架", in: app).waitForExistence(timeout: 20), "no tab bar")
        return app
    }

    @MainActor
    private static func tab(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.tabBars.buttons[title].firstMatch
    }

    /// Shows a tab. On iOS 26 the 搜索 tab, last in the bar, folds the others into one button that
    /// goes back to the tab before it. A tap in the first seconds after a fresh install can be
    /// lost, so it counts once the tab says it is selected.
    @MainActor
    private static func open(_ title: String, in app: XCUIApplication) {
        let button = tab(title, in: app)
        if !button.waitForExistence(timeout: 2) {
            let folded = app.descendants(matching: .any)
                .matching(NSPredicate(format: "value == %@", "已折叠")).firstMatch
            XCTAssertTrue(folded.waitForExistence(timeout: 5), "no \(title) tab: \(app.debugDescription)")
            folded.tap()
            XCTAssertTrue(button.waitForExistence(timeout: 10), "no \(title) tab: \(app.debugDescription)")
        }
        // The 搜索 button folds away with the others once its tab is open.
        let opened = NSPredicate { _, _ in !button.exists || button.isSelected }
        for _ in 0..<3 where !opened.evaluate(with: nil) {
            button.tap()
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: opened, object: nil)], timeout: 5)
        }
        XCTAssertTrue(opened.evaluate(with: nil), "\(title) did not open: \(app.debugDescription)")
    }

    /// In 書架's own navigation bar, so it exists only while the shelf is drawn.
    @MainActor
    private static func shelfOptions(in app: XCUIApplication) -> XCUIElement {
        app.buttons["home_options_menu"].firstMatch
    }

    /// 设置 → 外观主题 → 底部标签栏, unless it is already open.
    @MainActor
    private static func openTabCustomization(in app: XCUIApplication) {
        let toggle = app.switches["搜索"].firstMatch
        guard !toggle.exists else { return }
        open("设置", in: app)
        let appearance = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "外观主题")).firstMatch
        // The tab comes back to the page it was left on, which may be 底部标签栏 itself.
        let shown = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in toggle.exists || appearance.exists }, object: nil
        )
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed,
                       "neither 外观主题 nor the 显示页面 switches: \(app.debugDescription)")
        guard !toggle.exists else { return }
        appearance.tap()
        let tabsRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "底部标签栏")).firstMatch
        XCTAssertTrue(tabsRow.waitForExistence(timeout: 10), "no 底部标签栏 row")
        for _ in 0..<8 where !tabsRow.isHittable { app.swipeUp() }
        tabsRow.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "no 显示页面 switches")
    }

    /// A Form toggle's row is the switch element; the knob sits at its trailing edge. On
    /// iOS 17 a new tab set rebuilds every tab, so the row may be gone once it has flipped.
    @MainActor
    private static func flip(_ title: String, in app: XCUIApplication) {
        let row = app.switches[title].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no \(title) switch")
        let before = row.value as? String
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !row.exists || row.value as? String != before }, object: nil
        )
        XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 10), .completed, "\(title) did not flip")
    }

    /// Hiding 探索 is saved on the simulator; every later test would start without it.
    /// Relaunched with every tab shown, then 搜索 is switched off and on, which saves the
    /// whole list again.
    @MainActor
    private static func restoreSavedTabs() throws {
        let app = try launch()
        openTabCustomization(in: app)
        flip("搜索", in: app)
        openTabCustomization(in: app)
        flip("搜索", in: app)
        app.terminate()
    }
}
