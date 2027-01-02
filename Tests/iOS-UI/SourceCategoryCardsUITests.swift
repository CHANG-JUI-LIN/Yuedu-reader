import XCTest

/// 分類卡片 of a 來源配置's section (maintainer, 2026-10-26): a card per category the section keeps,
/// each read by VoiceOver as its category's name, opening that category's whole list; the section
/// is switched to it from its long press, and its form's 加入清單 adds more (2026-10-27).
///
/// Needs `python3 -I scripts/source_category_cards_fixture.py` (port 18773).
final class SourceCategoryCardsUITests: XCTestCase {
    // `localhost`, not 127.0.0.1: a request to a reserved address is refused (`safeURL`).
    private static let fixture = "http://localhost:18773"
    private static let sourceName = "分類卡片測試來源"
    private var directory: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SourceCategoryCards-\(UUID().uuidString)")
        let sources = directory.appendingPathComponent("sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let categories = [("玄幻", 1), ("都市", 2), ("仙俠", 3), ("歷史", 4)]
            .map { "\($0.0)::\(Self.fixture)/cat/\($0.1)" }.joined(separator: "\n")
        let source: [String: Any] = [
            "bookSourceName": Self.sourceName,
            "bookSourceUrl": Self.fixture,
            "exploreUrl": categories,
            "ruleExplore": ["bookList": "class.book", "name": "class.name@text", "author": "class.author@text",
                            "coverUrl": "tag.img@src", "bookUrl": "tag.a@href"],
            "enabled": true,
            "enabledExplore": true,
        ]
        try JSONSerialization.data(withJSONObject: [source]).write(to: sources.appendingPathComponent("book_sources.json"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func category(_ title: String, _ number: Int) -> [String: Any] {
        ["sourceURL": Self.fixture, "title": title, "url": "\(Self.fixture)/cat/\(number)"]
    }

    /// A home of one section, the source's `categories` in `layout`.
    private func home(_ categories: [[String: Any]], layout: String) throws -> URL {
        let section: [String: Any] = ["binding": ["type": "sourceCategories", "categories": categories],
                                      "id": UUID().uuidString, "isEnabled": true, "layout": layout,
                                      "parameters": [String: Any](), "title": ""]
        let url = directory.appendingPathComponent("explore_home.json")
        try JSONSerialization.data(withJSONObject: ["configurations": [Any](), "schemaVersion": 3, "sections": [section]])
            .write(to: url)
        return url
    }

    @MainActor
    private func launchExplore(home: URL) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES",
                               "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-yd_source_disclaimer_accepted", "YES",
                               "-book-source-store-dir", directory.appendingPathComponent("sources").path,
                               "-reset-public-library-explore", "-reset-explore-home", "-explore-home-file", home.path]
        app.launch()
        let tab = app.tabBars.buttons["探索"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        tab.tap()
        return app
    }

    @MainActor
    private func card(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons["home.collection.sourceCategory.\(title)"].firstMatch
    }

    @MainActor
    private func header(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home.row.header.' AND label CONTAINS %@",
                                         Self.sourceName)).firstMatch
    }

    /// The paths asked of the fixture since it started.
    private func fixtureLog() throws -> [String] {
        try String(contentsOf: URL(string: "\(Self.fixture)/log")!, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The section's long press offers 設定 in a menu; not the 設定 tab, which iOS 17 lists first.
    @MainActor
    private func openSettings(_ app: XCUIApplication) throws {
        header(app).press(forDuration: 1.0)
        let tabBar = app.tabBars.firstMatch
        func menuSettings() -> XCUIElement? {
            app.buttons.matching(NSPredicate(format: "label == %@", "設定")).allElementsBoundByIndex
                .first { !tabBar.exists || !tabBar.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        }
        let shown = expectation(for: NSPredicate { _, _ in menuSettings() != nil }, evaluatedWith: nil)
        wait(for: [shown], timeout: 5)
        try XCTUnwrap(menuSettings(), app.debugDescription).tap()
    }

    /// Each category is a card read as its name, titled by the source, one request each; a card
    /// opens its category's whole list.
    @MainActor
    func testCardsReadTheirCategoriesAndOpenThem() throws {
        let before = try fixtureLog().count
        let app = launchExplore(home: try home([category("玄幻", 1), category("都市", 2), category("仙俠", 3)],
                                               layout: "categoryCards"))
        let first = card(app, "玄幻")
        XCTAssertTrue(first.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(header(app).exists, "the section is titled by its source: \(app.debugDescription)")
        for title in ["玄幻", "都市", "仙俠"] {
            let element = card(app, title)
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(element.label, title, "VoiceOver reads the category's name alone")
        }
        XCTAssertLessThan(first.frame.maxY, card(app, "都市").frame.minY, "the cards go down the page")
        attach(app, "source-category-cards")

        let pages = try fixtureLog().dropFirst(before).filter { $0.hasPrefix("/cat/") }
        XCTAssertEqual(pages.sorted(), ["/cat/1", "/cat/2", "/cat/3"], "one first page per category")

        first.tap()
        func book(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        }
        XCTAssertTrue(book("玄幻之書1").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(book("都市之書1").exists, "the card opens its own category")
        attach(app, "source-category-opened")
    }

    /// A category row switched to 分類卡片 from its long press is one card; its form's 加入清單 opens
    /// 選擇內容來源, where the source's 全部清單 adds every category it lists, a card each.
    @MainActor
    func testLongPressChoosesCardsAndTheFormAddsAllCategories() throws {
        let app = launchExplore(home: try home([category("玄幻", 1)], layout: "row"))
        let sectionHeader = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home.row.header.' AND label CONTAINS %@",
                                                             "玄幻")).firstMatch
        XCTAssertTrue(sectionHeader.waitForExistence(timeout: 20), app.debugDescription)
        sectionHeader.press(forDuration: 1.0)
        let layouts = app.buttons["呈現方式"].firstMatch
        XCTAssertTrue(layouts.waitForExistence(timeout: 5), app.debugDescription)
        layouts.tap()
        let cards = app.buttons["分類卡片"].firstMatch
        XCTAssertTrue(cards.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["拼貼卡片"].exists, "every layout of lists: \(app.debugDescription)")
        cards.tap()
        XCTAssertTrue(card(app, "玄幻").waitForExistence(timeout: 20), app.debugDescription)

        try openSettings(app)
        // The form edits the preview's picked card: its 資料來源 reads the source and the list.
        let cardSource = app.buttons["homeSection.listCard.source"].firstMatch
        XCTAssertTrue(cardSource.waitForExistence(timeout: 10), app.debugDescription)
        let sourceValue = cardSource.value as? String ?? ""
        XCTAssertTrue(sourceValue.contains("玄幻") && sourceValue.contains(Self.sourceName),
                      "the card's 資料來源 reads its list and where it is from: \(sourceValue)")
        // 加入清單, the preview's last card.
        let add = app.buttons["homeSection.lists.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20), app.debugDescription)
        for _ in 0..<4 where !add.isHittable { app.swipeDown() }
        add.tap()

        let sources = app.buttons["homePicker.bookSources"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 10), app.debugDescription)
        sources.tap()
        let source = app.buttons["homePicker.source.\(Self.sourceName)"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10), app.debugDescription)
        source.tap()
        let all = app.buttons["homePicker.allLists"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(all.label, "全部清單")
        attach(app, "source-category-all-lists")
        all.tap()

        // Every card in the preview, then 加入清單: the other three categories, added once.
        for title in ["玄幻", "都市", "仙俠", "歷史"] {
            XCTAssertTrue(app.buttons["home.collection.sourceCategory.\(title)"].firstMatch.waitForExistence(timeout: 20),
                          "\(title): \(app.debugDescription)")
        }
        let previewCards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.collection.sourceCategory."))
        XCTAssertEqual(previewCards.count, 4, "玄幻 is not added twice: \(app.debugDescription)")
        attach(app, "source-category-form")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        for title in ["都市", "仙俠", "歷史"] {
            XCTAssertTrue(card(app, title).waitForExistence(timeout: 20), app.debugDescription)
        }
        XCTAssertTrue(card(app, "玄幻").exists)
        attach(app, "source-category-four-cards")
    }

    /// A source's page hides the tab bar for its search button (iOS 26 and later, `PageSearch`); a
    /// category's list opened from it shows the bar, and still does after another tab: coming back
    /// to 資源庫 the page under the list hid it again, and nothing brought it back (FB-396).
    @MainActor
    func testCategoryListKeepsTheTabBarAfterAnotherTab() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("the page keeps its tab bar below iOS 26") }
        // In a group, and with a search: the page then has its search button.
        let library = directory.appendingPathComponent("sources/book_sources.json")
        var sources = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: library)) as? [[String: Any]])
        sources[0]["bookSourceGroup"] = "測試"
        sources[0]["searchUrl"] = "\(Self.fixture)/search?q={{key}}"
        sources[0]["ruleSearch"] = ["bookList": "li", "name": "h3@text", "bookUrl": "a@href"]
        try JSONSerialization.data(withJSONObject: sources).write(to: library)

        let app = XCUIApplication()
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES",
                               "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-yd_source_disclaimer_accepted", "YES", "-library.tabNoticeDismissed", "YES",
                               "-book-source-store-dir", directory.appendingPathComponent("sources").path]
        app.launch()
        let settings = app.tabBars.buttons["設定"].firstMatch
        let libraryTab = app.tabBars.buttons["資源庫"].firstMatch
        let sourcePage = app.navigationBars[Self.sourceName].firstMatch
        let list = app.navigationBars["玄幻"].firstMatch
        let heading = app.buttons.matching(NSPredicate(format: "label == %@", "玄幻")).firstMatch
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 20), app.debugDescription)
            element.tap()
        }
        func expectTabBar(shown: Bool, _ page: XCUIElement, _ message: String) {
            XCTAssertTrue(page.waitForExistence(timeout: 10), "\(message): \(app.debugDescription)")
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (settings.exists && settings.isHittable) == shown },
                                                    object: nil)
            let result = XCTWaiter().wait(for: [settled], timeout: 5)
            attach(app, message)
            XCTAssertEqual(result, .completed, "\(message): \(app.debugDescription)")
        }

        tap(libraryTab)
        tap(app.buttons["library.group.測試"].firstMatch)
        tap(app.buttons["library.source.\(Self.sourceName)"].firstMatch)
        expectTabBar(shown: false, sourcePage, "the source's page has its search there")
        tap(heading)
        expectTabBar(shown: true, list, "the list shows the tab bar")

        tap(settings)
        tap(libraryTab)
        expectTabBar(shown: true, list, "the list shows it after another tab")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        expectTabBar(shown: false, sourcePage, "back on the source's page it is hidden")
        tap(heading)
        expectTabBar(shown: true, list, "the list shows it again")
    }
}
