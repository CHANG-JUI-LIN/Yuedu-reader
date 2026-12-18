import XCTest

/// Phase 6e: 資源庫's 模組. A module is added from an address through the •••, its card
/// appears, its page lists its lists and sites, and 移除模組 takes it away.
///
/// The fixture is served over HTTP from outside the simulator before the run:
/// `python3 -m http.server 18766 --bind 127.0.0.1` in a folder holding
/// - `uitest-module.json`: id `uitest.module`, title 測試模組, hosts `["localhost"]`, one list
///   `new` (新書) requesting `http://localhost:18766/new.html` with rules `li` / `h3@text`;
///   Its `search` requests `http://localhost:18766/s.html?k={{keyword}}` with rules `li` /
///   `h3@text` / `span@text` (6g);
/// - `new.html`: `<ul><li><h3>模組第一本</h3></li><li><h3>模組第二本</h3></li></ul>`;
/// - `s.html`: `<ul><li><h3>模組搜尋結果</h3><span>測試作者</span></li></ul>`, whatever the query.
///
/// The app asks `localhost`: `safeURL` refuses the `127.0.0.1` literal.
final class ModuleLibraryUITests: XCTestCase {
    static let fixtureURL = "http://localhost:18766/uitest-module.json"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(disclaimerAccepted: Bool = true, extra: [String] = []) -> XCUIApplication {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ModuleLibraryUITests-\(UUID().uuidString)")
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-no-official-modules", "-onboarding.completed", "YES",
                               // 新增模組 is 閱讀Pro's (`PremiumFeature.moduleImport`).
                               "-debug-force-pro",
                               "-yd_source_disclaimer_accepted", disclaimerAccepted ? "YES" : "NO",
                               "-rule-module-store-dir", folder.path] + extra
        app.launch()
        let tab = app.tabBars.buttons["資源庫"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), app.debugDescription)
        tab.tap()
        XCTAssertTrue(app.buttons["library.more"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        return app
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func scrolledTo(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        var swipes = 0
        while !element.exists, swipes < 8 {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
            swipes += 1
        }
        return element
    }

    /// An item of the open •••: the iOS 17 chooser's row also reads its subtitle after the title.
    @MainActor
    private func item(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")).firstMatch
    }

    /// 設定 → 模組 → 新增模組 → 從網址 → the fixture → ✓, then back on 資源庫: adding a module is
    /// 設定's (maintainer, 2026-10-27).
    @MainActor
    private func addFixtureModule(_ app: XCUIApplication) {
        app.tabBars.buttons["設定"].firstMatch.tap()
        let manage = app.buttons["settings_modules"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<6 where !manage.isHittable { app.swipeUp(velocity: .slow) }
        manage.tap()
        XCTAssertTrue(app.navigationBars["模組"].waitForExistence(timeout: 5), app.debugDescription)
        // 新增模組 → 從網址; on iOS 17 a chooser row, opened once the chooser has gone.
        app.buttons["modules.add"].firstMatch.tap()
        let address = item(app, "從網址")
        XCTAssertTrue(address.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(item(app, "從檔案").exists && item(app, "從剪貼簿").exists, app.debugDescription)
        attach(app, "modules-add-routes")
        address.tap()

        let field = app.textFields["module.import.address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap()
        field.typeText(Self.fixtureURL)
        app.buttons["module.import.load"].firstMatch.tap()

        let commit = app.buttons["module.import.commit"].firstMatch
        XCTAssertTrue(commit.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["localhost"].exists, "the sites it connects to are shown first")
        attach(app, "modules-import-preview")
        commit.tap()
        XCTAssertFalse(commit.waitForExistence(timeout: 3), "the sheet closes once the module is added")

        // Back to 資源庫: 模組 hides the tab bar.
        app.navigationBars["模組"].buttons.element(boundBy: 0).tap()
        let library = app.tabBars.buttons["資源庫"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5), app.debugDescription)
        library.tap()
    }

    @MainActor
    func testAddFromAddressThenRemove() {
        let app = launch()
        // 模組 holds the official ones alone: no card to add one (設定 adds them).
        let official = scrolledTo(app.buttons["library.module.official.aiRecommendations"].firstMatch, in: app)
        XCTAssertTrue(official.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["library.module.uitest.module"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["library.modules.add"].exists, app.debugDescription)
        attach(app, "modules-empty")

        addFixtureModule(app)

        let card = scrolledTo(app.buttons["library.module.uitest.module"].firstMatch, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(card.label, "測試模組")
        attach(app, "modules-card")
        card.tap()

        XCTAssertTrue(app.navigationBars["測試模組"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["新書"].exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts[Self.fixtureURL].exists, app.debugDescription)
        attach(app, "modules-page")

        let remove = scrolledTo(app.buttons["module.remove"].firstMatch, in: app)
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        remove.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "移除模組", "module.remove")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()

        XCTAssertFalse(app.navigationBars["測試模組"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons["library.module.uitest.module"].waitForNonExistence(timeout: 10), app.debugDescription)
        attach(app, "modules-removed")
    }

    /// AI 推薦 8d: 模組 lists AI 推薦 even with no module imported. Its page names what is sent and
    /// offers 產生推薦.
    @MainActor
    func testOfficialModuleIsListed() {
        let app = launch(extra: ["-debug-force-pro"])
        let official = scrolledTo(app.buttons["library.module.official.aiRecommendations"].firstMatch, in: app)
        XCTAssertTrue(official.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(official.label, "AI 推薦")
        attach(app, "modules-official")
        official.tap()

        XCTAssertTrue(app.navigationBars["AI 推薦"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["aiModule.generate"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "modules-official-page")
    }

    /// 6e-2: a `yuedu://module?src=` link, opened from outside, shows the source disclaimer the
    /// first time, then the same import sheet as 從網址, already loading the module.
    @MainActor
    func testOpenLinkShowsDisclaimerThenImport() throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("XCUIDevice.system.open(_:) needs iOS 16.4") }
        let app = launch(disclaimerAccepted: false)
        let link = try XCTUnwrap(URL(string: "yuedu://module?src=" + Self.fixtureURL))
        XCTAssertTrue(app.tabBars.buttons["資源庫"].firstMatch.isSelected, app.debugDescription)
        // From the system, as a link tapped elsewhere arrives: `XCUIApplication.open(_:)`
        // relaunches the app instead (seen: a new pid, back on 書架, launch arguments gone).
        XCUIDevice.shared.system.open(link)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirm = springboard.buttons["Open"].firstMatch
        if confirm.waitForExistence(timeout: 5) { confirm.tap() }

        let proceed = app.buttons["繼續"].firstMatch
        XCTAssertTrue(proceed.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "module-link-disclaimer")
        proceed.tap()

        let commit = app.buttons["module.import.commit"].firstMatch
        XCTAssertTrue(commit.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.textFields["module.import.address"].exists, "the link is the address: no field to fill")
        XCTAssertTrue(app.staticTexts["localhost"].exists, "the sites it connects to are shown first")
        attach(app, "module-link-preview")
        commit.tap()
        XCTAssertFalse(commit.waitForExistence(timeout: 3), "the sheet closes once the module is added")
        // The link reaches the window already open, not a new one starting on 書架.
        XCTAssertTrue(app.tabBars.buttons["資源庫"].firstMatch.isSelected, app.debugDescription)

        let card = scrolledTo(app.buttons["library.module.uitest.module"].firstMatch, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "module-link-card")
    }

    /// 6f: a module's list is a source of 選擇內容來源. Its section's preview loads the list, and
    /// once added the home shows it as a row.
    @MainActor
    func testModuleListOnTheHome() {
        let app = launch(extra: ["-reset-explore-home"])
        addFixtureModule(app)

        app.tabBars.buttons["探索"].firstMatch.tap()
        // 編輯首頁 is the home's last button, built once scrolled to.
        XCTAssertTrue(app.navigationBars["探索"].waitForExistence(timeout: 20), app.debugDescription)
        let edit = app.buttons["home.edit"].firstMatch
        for _ in 0..<12 where !(edit.exists && edit.isHittable) { app.swipeUp() }
        XCTAssertTrue(edit.isHittable, app.debugDescription)
        edit.tap()
        let addSection = app.buttons["homeEditor.addSection"].firstMatch
        XCTAssertTrue(addSection.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 where !addSection.isHittable { app.swipeUp() }
        addSection.tap()
        let rowLayout = app.buttons["homeNewSection.layout.row"].firstMatch
        XCTAssertTrue(rowLayout.waitForExistence(timeout: 5), app.debugDescription)
        rowLayout.tap()
        let source = app.buttons["homeSection.source"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5), app.debugDescription)
        source.tap()

        let module = app.buttons["homePicker.module.uitest.module"].firstMatch
        XCTAssertTrue(module.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<8 where !module.isHittable { app.swipeUp() }
        attach(app, "module-picker")
        module.tap()
        let list = app.buttons["homePicker.item.新書"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
        list.tap()

        XCTAssertTrue(source.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(source.value as? String, "測試模組 › 新書")
        let book = NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "home.card.module.", "模組第一本")
        XCTAssertTrue(app.buttons.matching(book).firstMatch.waitForExistence(timeout: 15), "the preview loads the list")
        attach(app, "module-section-form")
        app.buttons["homeSection.add"].firstMatch.tap()

        XCTAssertTrue(addSection.waitForExistence(timeout: 5), app.debugDescription)
        let sectionCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                           "homeEditor.section.", "新書")).firstMatch
        XCTAssertTrue(sectionCard.exists, app.debugDescription)
        for _ in 0..<8 { app.swipeDown() }
        let done = app.buttons["home.editDoneBar"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        done.tap()

        let card = app.buttons.matching(book).firstMatch
        for _ in 0..<12 where !(card.exists && card.isHittable) { app.swipeUp() }
        XCTAssertTrue(card.isHittable, "the home shows the module's row")
        attach(app, "module-row-on-home")

        // 6f-2: its header leads to 查看全部, the whole list.
        let header = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                      "home.row.header.", "新書")).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 5), app.debugDescription)
        header.tap()
        XCTAssertTrue(app.navigationBars["新書"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(book).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["module.list.more"].exists, "a list with no paging has one page")
        attach(app, "module-list-page")
    }

    /// 6g: a module with a search answers 搜尋 on submit, its book a data-only row.
    @MainActor
    func testModuleAnswersSearch() {
        let sources = FileManager.default.temporaryDirectory.appendingPathComponent("ModuleSearchUITests-\(UUID().uuidString)")
        // No source and no official module: the fixture module is the only place a submit asks.
        let app = launch(extra: ["-book-source-store-dir", sources.path])
        addFixtureModule(app)

        app.tabBars.buttons["搜尋"].firstMatch.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        // Latin letters: typing Chinese through XCUITest submits early on the iOS 27 simulator.
        field.typeText("Module")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "模組搜尋結果")).firstMatch
        XCTAssertFalse(row.waitForExistence(timeout: 3), "nothing is asked as you type")
        field.typeText("\n")
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(row.label.contains("只有資料"), row.label)
        attach(app, "module-search-result")
    }

    /// 6h: an installed module with a search joins 資料來源 at the end, checked, and can be
    /// unchecked there (Emby's 中繼資料下載器, maintainer 2026-10-15).
    @MainActor
    func testModuleInMetadataFillSources() {
        // A clean order for this run: what an earlier run saved is not read.
        let app = launch(extra: ["-yd_metadata_fill_order", "()"])
        addFixtureModule(app)

        app.tabBars.buttons["設定"].firstMatch.tap()
        let network = app.buttons["網路設定"].firstMatch
        XCTAssertTrue(network.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<6 where !network.isHittable { app.swipeUp() }
        network.tap()
        let sources = app.buttons["network.metadataFillSources"].firstMatch
        // The row is in the page's last section and the list is lazy: it exists once scrolled to.
        for _ in 0..<8 where !sources.exists || !sources.isHittable { app.swipeUp() }
        XCTAssertTrue(sources.waitForExistence(timeout: 5), app.debugDescription)
        sources.tap()

        let bookSources = app.switches["metadataFill.place.bookSources"].firstMatch
        let module = app.switches["metadataFill.place.module:uitest.module"].firstMatch
        XCTAssertTrue(module.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(bookSources.exists, app.debugDescription)
        XCTAssertLessThan(bookSources.frame.minY, module.frame.minY, "a new module joins at the end")
        XCTAssertEqual(module.value as? String, "1", "checked by default")
        attach(app, "metadata-fill-sources")

        // The row's element spans its label, which does not toggle a SwiftUI Toggle: tap the switch.
        let knob = module.switches.firstMatch
        (knob.exists ? knob : module).coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(module.value as? String, "0", app.debugDescription)

        // FB-336: back to 網路設定 and in again shows what was saved, not what the page first showed.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(sources.waitForExistence(timeout: 5), app.debugDescription)
        sources.tap()
        XCTAssertTrue(module.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(module.value as? String, "0", "re-entering shows the saved check")
    }
}
