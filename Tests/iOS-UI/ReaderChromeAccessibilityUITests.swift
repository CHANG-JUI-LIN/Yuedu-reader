import XCTest

/// Feedback #15 (iOS 27.2): a VoiceOver user opened an online book from 資源庫, tapped 立即閱讀,
/// and could not reach anything on the reader's bottom bar — 目錄, 書籤, 深色, 設置 and the
/// progress slider — while the top bar worked. The bar those tests check now holds 目錄, 主題,
/// 聽書, 深色 and 更多 (書籤 is inside 更多), over the same 閱讀進度 slider.
///
/// The same book is opened from 資源庫 (pushed onto that tab's stack, reached by its list or its
/// search), from 搜尋 (also a push onto the tab's stack) and from 書架 (the shelf's own reader), and on
/// each the bottom bar's controls must be in the accessibility tree, hittable, and clean in an
/// accessibility audit scoped to the bar.
///
/// 探索 was added from the maintainer's recording (2026-10-20), where VoiceOver's cursor took the
/// whole screen over the bottom bar and read the chapter.
///
/// These passed on every route while the bug was live, and could not have failed: `isHittable`
/// is no occlusion test, and XCUITest's tree has an order of its own, not the order VoiceOver's
/// touch tries elements in. The cause was the back-swipe reservation behind every reader pushed
/// from a detail page, which put the full-screen page ahead of the bottom bar in that order
/// (`reservingNavigationBackSwipe`); `NavigationBackSwipeReservationTests` checks that the way
/// VoiceOver does. What these still check is that each route's bar is in the tree, named, and
/// clean in an audit. The 書架 route leaves each run's book on the simulator's shelf.
///
/// The book is served from outside the simulator, from the repo root:
/// `python3 -I scripts/reader_chrome_fixture.py` (port 18771). Its source lives in a scratch
/// `-book-source-store-dir`, so the simulator's own sources are never touched.
final class ReaderChromeAccessibilityUITests: XCTestCase {
    // `localhost`, not 127.0.0.1: a request to a reserved address is refused (`safeURL`).
    private static let fixture = "http://localhost:18771"
    private static let sourceName = "Chrome Source"
    private static let toolIDs = ["reader_tool_tableOfContents", "reader_tool_nightMode", "reader_tool_listen",
                                  "reader_tool_settings", "reader_tool_more"]
    private var directory: URL!
    /// This run's book: one no earlier run read, so its page offers 立即閱讀, not 繼續閱讀.
    private let token = String(Int.random(in: 1000...9999))
    private var title: String { "Chrome Fixture \(token)" }

    override func setUpWithError() throws {
        continueAfterFailure = false
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderChromeAccessibility-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source: [String: Any] = [
            "bookSourceName": Self.sourceName,
            "bookSourceUrl": Self.fixture,
            "bookSourceType": 0,
            "enabled": true,
            "enabledExplore": true,
            "exploreUrl": "熱門::\(Self.fixture)/explore?page={{page}}",
            "searchUrl": "\(Self.fixture)/search?q={{key}}&page={{page}}",
            "ruleExplore": ["bookList": "class.book", "name": "tag.h3@text", "author": "class.author@text",
                            "bookUrl": "tag.a@href"],
            "ruleSearch": ["bookList": "class.book", "name": "tag.h3@text", "author": "class.author@text",
                           "bookUrl": "tag.a@href"],
            "ruleToc": ["chapterList": "class.chapter", "chapterName": "tag.a@text", "chapterUrl": "tag.a@href"],
            "ruleContent": ["content": "id.content@html"],
            // A new search cache key each run (it includes this): no earlier run's results.
            "lastUpdateTime": Int(Date().timeIntervalSince1970 * 1000),
        ]
        try JSONSerialization.data(withJSONObject: [source])
            .write(to: directory.appendingPathComponent("book_sources.json"))
        _ = try Data(contentsOf: URL(string: "\(Self.fixture)/reset?token=\(token)")!)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// Under a StoreKit test session: without one, iOS 17.5 puts a system Apple ID sign-in over
    /// the app on every launch (it reads the Pro entitlement at launch), and the reader is
    /// never reached.
    @MainActor
    private func launch(extra: [String] = []) throws -> XCUIApplication {
        _ = try StoreKitTestSessions.fresh(StoreKitTestSessions.yueduPro())
        let app = XCUIApplication()
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-yd_source_disclaimer_accepted", "YES",
                               "-book-source-store-dir", directory.path] + extra
        app.launch()
        return app
    }

    // MARK: Routes

    /// The reported route: 資源庫 › 所有來源配置 › the source › the book › 立即閱讀.
    @MainActor
    func testLibraryReaderBottomBarReachesVoiceOver() throws {
        let app = try launch()
        try openFromLibrary(app)
        let problems = try bottomBarProblems(app, route: "資源庫")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n") + "\n" + app.debugDescription)
    }

    @MainActor
    func testCurlTapsChangeTheVisibleChapterBody() throws {
        let app = try launch(extra: ["-reset-reading-settings", "-yd_page_turn_style", "仿真翻書", "-yd_scroll_mode", "NO"])
        try openFromLibrary(app)
        let body = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "測試閱讀器工具列")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 30), app.debugDescription)
        func visibleBody() throws -> Data {
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let width = CGFloat(image.width), height = CGFloat(image.height)
            let rect = CGRect(x: width * 0.1, y: height * 0.2, width: width * 0.8, height: height * 0.6)
            let crop = try XCTUnwrap(image.cropping(to: rect.integral))
            return try XCTUnwrap(UIImage(cgImage: crop).pngData())
        }
        let first = try visibleBody()
        var previous = first
        let next = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.55))
        for page in 2...12 {
            if page == 5 {
                XCUIDevice.shared.press(.home)
                XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.springboard").wait(for: .runningForeground, timeout: 5))
                app.activate()
                // activate() can return while SpringBoard is still scaling the window.
                // Wait for the actual page pixels to be back before delivering a tap.
                let restoredImage = previous
                let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    (try? visibleBody()) == restoredImage
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed)
            }
            let priorText = body.label
            next.tap()
            let landed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                body.exists && body.label != priorText
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [landed], timeout: 5), .completed)

            let current = try visibleBody()
            XCTAssertNotEqual(current, first, "Page \(page) still displays the opening page")
            XCTAssertNotEqual(current, previous, "Page \(page) still displays the previous page")
            previous = current
        }
    }

    /// 探索 › a section of the home › the book's page › 立即閱讀: the reader pushed onto 探索's stack
    /// (the maintainer's recording, 2026-10-20).
    @MainActor
    func testExploreReaderBottomBarReachesVoiceOver() throws {
        let app = try launch(extra: ["-explore.mode", "sources", "-reset-explore-home"])
        openFromExplore(app)
        tapRead(app)
        let problems = try bottomBarProblems(app, route: "探索")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n") + "\n" + app.debugDescription)
    }

    /// The book's page from 搜尋: also a reader pushed onto the tab's own stack.
    @MainActor
    func testSearchReaderBottomBarReachesVoiceOver() throws {
        let app = try launch()
        rootTab(app, "搜尋").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        // The run's own title, not just "Chrome": every earlier run's book on the shelf starts
        // with "Chrome" too, and at an equal score the list puts shelf works ahead of a
        // source's, so this run's row fell below the screen, where the lazy list has no cell.
        // Latin letters and digits only: typing CJK submits the field (XCUITest).
        field.typeText("\(title)\n")
        let work = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 30), app.debugDescription)
        work.tap()
        tapRead(app)
        let problems = try bottomBarProblems(app, route: "搜尋")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n") + "\n" + app.debugDescription)
    }

    /// The control: the same book, added to 書架 on leaving, opened from the shelf.
    @MainActor
    func testShelfReaderBottomBarReachesVoiceOver() throws {
        let app = try launch()
        try openFromLibrary(app)
        try showChrome(app)
        app.buttons["reader_back_button"].tap()
        // A book read from its page is on the shelf already (已在書架); one that is not yet
        // asks on leaving (加入書架).
        let add = app.buttons["加入書架"].firstMatch
        let onShelf = app.buttons["已在書架"].firstMatch
        let left = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in add.exists || onShelf.exists },
                                             object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [left], timeout: 15), .completed, app.debugDescription)
        if add.exists { add.tap() }

        // Back to 資源庫's root, where the tab bar is, then 書架.
        let tabButton = app.tabBars.buttons["書架"].firstMatch
        let railButton = app.buttons["書架"].firstMatch
        for _ in 0..<6 where !(tabButton.exists || railButton.exists) {
            // In the navigation bar on an iPhone; in the toolbar's side rail on the Duo.
            // iOS 17.5's bar gives it no `BackButton` identifier, only the previous page's
            // title (「Chrome Source」), so there it is the bar's first button.
            let back = app.buttons["BackButton"].firstMatch
            let barBack = app.navigationBars.buttons.firstMatch
            let found = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in back.exists || barBack.exists },
                                                  object: nil)
            guard XCTWaiter.wait(for: [found], timeout: 5) == .completed else { break }
            (back.exists ? back : barBack).tap()
        }
        rootTab(app, "書架").tap()
        let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 20), app.debugDescription)
        book.tap()
        let problems = try bottomBarProblems(app, route: "書架")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n") + "\n" + app.debugDescription)
    }

    /// 書名's long press is 換源 and nothing else, and its tap is still the book card. Holding it
    /// opened the card (maintainer, 2026-10-24): the capsule's tap recogniser outranked the long
    /// press and fired on release.
    @MainActor
    func testTitleCapsuleLongPressOpensChangeSourceOnly() throws {
        let app = try launch()
        try openFromLibrary(app)
        try showChrome(app)
        let capsule = app.buttons["reader_title_capsule"].firstMatch
        XCTAssertTrue(capsule.waitForExistence(timeout: 5), app.debugDescription)
        capsule.press(forDuration: 1.2)
        let changeSource = app.staticTexts["目前來源"].firstMatch
        XCTAssertTrue(changeSource.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["reader_book_card_details"].exists, app.debugDescription)
        app.buttons["關閉"].firstMatch.tap()
        XCTAssertTrue(changeSource.waitForNonExistence(timeout: 10), app.debugDescription)

        try showChrome(app)
        capsule.tap()
        XCTAssertTrue(app.buttons["reader_book_card_details"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(changeSource.exists, app.debugDescription)
    }

    @MainActor
    func testExpiredChapterShowsSourceReasonAndCanRefreshAfterLogin() throws {
        let file = directory.appendingPathComponent("book_sources.json")
        var sources = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        sources[0]["ruleContent"] = ["content": "<js>if (src.startsWith('{')) throw new Error(JSON.parse(src).detail); java.getString('id.content@html')</js>"]
        sources[0]["loginUrl"] = Self.fixture + "/login"
        try JSONSerialization.data(withJSONObject: sources).write(to: file)
        let reset = Self.fixture + "/reset?token=" + token
        _ = try Data(contentsOf: XCTUnwrap(URL(string: reset + "&expired=1")))
        let app = try launch()
        try openFromLibrary(app)
        let reason = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "登录已失效")).firstMatch
        XCTAssertTrue(reason.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.buttons["來源配置登入"].isHittable)
        attachScreenshot(app, named: "章節登入失效")
        _ = try Data(contentsOf: XCTUnwrap(URL(string: reset)))
        app.buttons["重試"].tap()
        let body = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試閱讀器工具列")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 30), app.debugDescription)
    }

    /// AI 助手 and AI 翻譯 are in the bottom bar's 更多 — a native menu from iOS 18, a sheet of
    /// choices on iOS 17 — and no longer on the book card.
    @MainActor
    func testMoreHoldsAIActionsAndBookCardDoesNot() throws {
        let app = try launch()
        try openFromLibrary(app)
        let text = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試閱讀器工具列")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 60), app.debugDescription)
        try showChrome(app)
        let more = app.buttons["reader_tool_more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        let assistant = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "AI 助手")).firstMatch
        let translation = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "AI 翻譯")).firstMatch
        XCTAssertTrue(assistant.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(translation.exists, app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "更多"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let cancel = app.buttons["取消"].firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        }
        XCTAssertTrue(assistant.waitForNonExistence(timeout: 5), app.debugDescription)
        try showChrome(app)
        app.buttons["reader_title_capsule"].firstMatch.tap()
        XCTAssertTrue(app.buttons["reader_book_card_details"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(assistant.exists, app.debugDescription)
        XCTAssertFalse(translation.exists, app.debugDescription)
    }

    /// Feedback #43: the book card hung off-centre — 22pt from the left edge, 10pt from the right
    /// on a 414pt phone — because it was narrower than the popover's room and slid against the
    /// trailing margin. Its two margins must match, and 搜尋書籍 keeps its name whatever icon a
    /// theme gives it.
    @MainActor
    func testBookCardHangsCentredWithSearchFirst() throws {
        let app = try launch()
        try openFromLibrary(app)
        let text = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試閱讀器工具列")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 60), app.debugDescription)
        try showChrome(app)
        app.buttons["書本選單"].firstMatch.tap()

        let details = app.buttons["reader_book_card_details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["搜尋書籍"].firstMatch.exists, app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "書卡"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "書卡 accessibility tree"
        tree.lifetime = .keepAlways
        add(tree)

        let window = app.windows.firstMatch.frame
        let leading = details.frame.minX - window.minX
        let trailing = window.maxX - details.frame.maxX
        XCTAssertEqual(leading, trailing, accuracy: 1, "leading \(leading), trailing \(trailing)")

        // Equal margins are not enough: on iOS 17.5 the card was wider than the popover and lost
        // the same 9.5pt off each side, so its 12pt padding (`DSSpacing.md`) showed as 3pt. The
        // identity block has to keep that padding to the popover's edges.
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.exists, app.debugDescription)
        let inside = (details.frame.minX - popover.frame.minX, popover.frame.maxX - details.frame.maxX)
        XCTAssertGreaterThanOrEqual(inside.0, 11.5, "details \(details.frame), popover \(popover.frame)")
        XCTAssertGreaterThanOrEqual(inside.1, 11.5, "details \(details.frame), popover \(popover.frame)")
    }

    /// #84, #102, #104, #105: this fixture's source does not listen for events, and its book
    /// page's 更多 still offers 開啟網頁 and both copies; the page it opens copies its URL; the
    /// reader's 更多 offers 複製正文網址 and 調試正文, which opens 調試規則 on 正文 with the
    /// chapter's URL filled in.
    @MainActor
    func testSourceDebugEntriesOnBookPageAndInReader() throws {
        let app = try launch()
        try openFromLibrary(app, read: false)

        let detailMore = app.buttons["更多"].firstMatch
        XCTAssertTrue(detailMore.waitForExistence(timeout: 30), app.debugDescription)
        detailMore.tap()
        for label in ["開啟網頁", "複製書籍網址", "複製目錄網址"] {
            XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 5), "\(label)\n\(app.debugDescription)")
        }
        attachScreenshot(app, named: "詳情頁更多")
        app.buttons["開啟網頁"].firstMatch.tap()

        let copyURL = app.buttons["複製網址"].firstMatch
        XCTAssertTrue(copyURL.waitForExistence(timeout: 15), app.debugDescription)
        attachScreenshot(app, named: "網頁")
        copyURL.tap()
        let copied = app.alerts.staticTexts["已複製"].firstMatch
        XCTAssertTrue(copied.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(copied.waitForNonExistence(timeout: 10), app.debugDescription)
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(copyURL.waitForNonExistence(timeout: 10), app.debugDescription)

        tapRead(app)
        let text = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試閱讀器工具列")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 60), app.debugDescription)
        try showChrome(app)
        let readerMore = app.buttons["reader_tool_more"].firstMatch
        XCTAssertTrue(readerMore.waitForExistence(timeout: 5), app.debugDescription)
        readerMore.tap()
        let copyChapter = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "複製正文網址")).firstMatch
        let debug = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "調試正文")).firstMatch
        XCTAssertTrue(copyChapter.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(debug.exists, app.debugDescription)
        attachScreenshot(app, named: "閱讀器更多")
        debug.tap()

        let url = app.textFields.firstMatch
        XCTAssertTrue(url.waitForExistence(timeout: 10), app.debugDescription)
        let value = url.value as? String ?? ""
        XCTAssertTrue(value.contains("/book/\(token)/"), "\(value)\n\(app.debugDescription)")
        attachScreenshot(app, named: "調試正文")
    }

    @MainActor
    private func attachScreenshot(_ app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    /// 全書搜尋 from the book card: a hit opens on its page with the bar that steps through
    /// hits, and ✕ asks whether to go back to where the search began.
    @MainActor
    func testBookSearchOpensHitAndAsksOnExit() throws {
        let app = try launch()
        try openFromLibrary(app)
        let text = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試閱讀器工具列")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 60), app.debugDescription)
        try showChrome(app)
        app.buttons["reader_title_capsule"].firstMatch.tap()
        let search = app.buttons["搜尋書籍"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
        search.tap()

        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        // ASCII: typing CJK into the field submits on its own. Each chapter ends its
        // paragraphs with （chapter-paragraph）, so this is one paragraph of chapter 1.
        field.typeText("1-12\n")
        let hit = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "1-12")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 30), app.debugDescription)
        hit.tap()

        let end = app.buttons["結束搜尋"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["上一個結果"].firstMatch.isEnabled, app.debugDescription)
        XCTAssertFalse(app.buttons["下一個結果"].firstMatch.isEnabled, app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "search hit on its page"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        end.tap()
        let goBack = app.buttons["回到原位置"].firstMatch
        XCTAssertTrue(goBack.waitForExistence(timeout: 5), app.debugDescription)
        goBack.tap()
        XCTAssertTrue(end.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    /// FB-394: 搜尋書籍 from a selection, the first time the sheet opens in a reader, showed the
    /// recent searches instead of searching the selected words. Only the first time: run on a
    /// reader that has not opened the sheet yet.
    @MainActor
    func testFirstSearchFromASelectionSearchesItsWords() throws {
        let app = try launch(extra: ["-reset-reading-settings", "-yd_scroll_mode", "NO"])
        try openFromLibrary(app)
        let text = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試閱讀器工具列")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 60), app.debugDescription)
        // Selects the paragraph under the finger; the menu comes up when it lifts.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1)
        try chooseFromSelectionMenu("搜尋書籍", in: app)

        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        attachScreenshot(app, named: "選字搜尋")
        // An empty field's value is its placeholder.
        let words = field.value as? String ?? ""
        XCTAssertTrue(words.contains("測試閱讀器工具列"), "the sheet opened on 「\(words)」\n\(app.debugDescription)")
        let count = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "共 ")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 30), app.debugDescription)
    }

    /// Taps `title` in the selection's edit menu, paging the menu to it: a phone shows the first
    /// few actions and a button, last in the row, for the rest.
    @MainActor
    private func chooseFromSelectionMenu(_ title: String, in app: XCUIApplication) throws {
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "複製")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
        let action = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        for _ in 0..<4 where !(action.exists && action.isHittable) {
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "複製")).firstMatch
            guard row.exists else { break }
            let frame = row.frame
            let last = (app.buttons.allElementsBoundByIndex + app.menuItems.allElementsBoundByIndex)
                .filter { $0.isHittable && abs($0.frame.midY - frame.midY) < 4 }
                .max { $0.frame.maxX < $1.frame.maxX }
            try XCTUnwrap(last, app.debugDescription).tap()
            _ = action.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(action.exists && action.isHittable, app.debugDescription)
        action.tap()
    }

    /// 資源庫's own search finds the source by name, as a VoiceOver user is likely to reach it.
    @MainActor
    func testLibrarySearchReaderBottomBarReachesVoiceOver() throws {
        let app = try launch()
        rootTab(app, "資源庫").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("Chrome")
        let source = app.buttons["library.source.\(Self.sourceName)"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10), app.debugDescription)
        source.tap()
        openBook(app)
        let problems = try bottomBarProblems(app, route: "資源庫搜尋")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n") + "\n" + app.debugDescription)
    }

    /// A root tab's button: in the tab bar on an iPhone, in the side rail on wider windows.
    @MainActor
    private func rootTab(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let inBar = app.tabBars.buttons[name].firstMatch
        let anywhere = app.buttons[name].firstMatch
        let found = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in inBar.exists || anywhere.exists },
                                              object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [found], timeout: 30), .completed, app.debugDescription)
        return inBar.exists ? inBar : anywhere
    }

    @MainActor
    private func openFromLibrary(_ app: XCUIApplication, read: Bool = true) throws {
        rootTab(app, "資源庫").tap()
        let all = app.buttons["library.sources.all"].firstMatch
        for _ in 0..<6 where !all.exists { app.scrollViews.firstMatch.swipeUp(velocity: .slow) }
        XCTAssertTrue(all.waitForExistence(timeout: 10), app.debugDescription)
        all.tap()
        let source = app.buttons["library.source.\(Self.sourceName)"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10), app.debugDescription)
        source.tap()
        openBook(app, read: read)
    }

    /// The source's 熱門 added to 探索's home as a row (編輯首頁 › 新增欄目), then the run's book
    /// from it — the way `DetailReaderBackSwipeUITests` reaches a source's book from 探索.
    @MainActor
    private func openFromExplore(_ app: XCUIApplication) {
        rootTab(app, "探索").tap()
        XCTAssertTrue(app.buttons["explore.more"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let edit = app.buttons["home.edit"].firstMatch
        for _ in 0..<12 where !(edit.exists && edit.isHittable) { app.swipeUp() }
        XCTAssertTrue(edit.waitForExistence(timeout: 5), app.debugDescription)
        edit.tap()
        let add = app.buttons["homeEditor.addSection"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<8 where !add.isHittable { app.swipeUp() }
        add.tap()
        let layout = app.buttons["homeNewSection.layout.row"].firstMatch
        XCTAssertTrue(layout.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<4 where !layout.isHittable { app.swipeUp() }
        layout.tap()
        for id in ["homeSection.source", "homePicker.bookSources", "homePicker.source.\(Self.sourceName)",
                   "homePicker.item.熱門", "homeSection.add", "home.editDone"] {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 15), "\(id)\n\(app.debugDescription)")
            button.tap()
        }
        let card = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'home.card.bookSource.' AND label BEGINSWITH %@", title)).firstMatch
        for _ in 0..<12 where !(card.exists && card.isHittable) { app.swipeUp() }
        XCTAssertTrue(card.waitForExistence(timeout: 20), app.debugDescription)
        // The whole card above the tab bar: XCUITest counts a card under it as hittable.
        let tabBar = app.tabBars.firstMatch
        for _ in 0..<3 where tabBar.exists && card.frame.maxY > tabBar.frame.minY { app.swipeUp(velocity: .slow) }
        card.tap()
    }

    /// From the source's discover page: the run's book, then 立即閱讀 on its page.
    @MainActor
    private func openBook(_ app: XCUIApplication, read: Bool = true) {
        let book = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 30), app.debugDescription)
        book.tap()
        if read { tapRead(app) }
    }

    /// The book page's read button: 立即閱讀 on a source's book page, 開始閱讀 on 作品詳情.
    @MainActor
    private func tapRead(_ app: XCUIApplication) {
        let read = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '立即閱讀' OR label BEGINSWITH '開始閱讀'"))
            .firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 30), app.debugDescription)
        for _ in 0..<6 where !read.isHittable { app.swipeDown(velocity: .slow) }
        read.tap()
    }

    // MARK: Checks

    /// Taps the page until the reader's chrome is up (its top bar's back button hittable).
    @MainActor
    private func showChrome(_ app: XCUIApplication) throws {
        let back = app.buttons["reader_back_button"]
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            if back.exists, back.isHittable { return true }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            return false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 60), .completed, app.debugDescription)
    }

    /// What keeps VoiceOver off the bottom bar on this route; empty when nothing does.
    @MainActor
    private func bottomBarProblems(_ app: XCUIApplication, route: String) throws -> [String] {
        // Checked over the chapter's page, not its loading placeholder: the page is the
        // reader's own UIKit view, which the bar is drawn over.
        let text = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試閱讀器工具列")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 60), "\(route): the chapter never showed\n\(app.debugDescription)")
        try showChrome(app)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "reader chrome — \(route)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "accessibility tree — \(route)"
        tree.lifetime = .keepAlways
        add(tree)

        var problems: [String] = []
        var barFrame = CGRect.null
        for id in Self.toolIDs {
            let button = app.buttons[id]
            if !button.exists {
                problems.append("\(route): \(id) is not in the accessibility tree")
            } else if !button.isHittable {
                problems.append("\(route): \(id) is in the tree but not hittable at \(button.frame)")
                barFrame = barFrame.union(button.frame)
            } else {
                barFrame = barFrame.union(button.frame)
            }
        }
        let slider = app.sliders["閱讀進度"]
        if !slider.exists {
            problems.append("\(route): 閱讀進度 slider is not in the accessibility tree")
        } else {
            if !slider.isHittable { problems.append("\(route): 閱讀進度 slider is not hittable at \(slider.frame)") }
            barFrame = barFrame.union(slider.frame)
        }
        // Where the bar is drawn even if none of it reached the tree: the screen's bottom fifth.
        if barFrame.isNull {
            let window = app.windows.firstMatch.frame
            barFrame = CGRect(x: window.minX, y: window.maxY - window.height / 5, width: window.width, height: window.height / 5)
        }

        // Scoped to the bar: the page's own text is drawn by CoreText, and its contrast and
        // Dynamic Type findings say nothing about whether the bar is reachable.
        var dropped: [String] = []
        try app.performAccessibilityAudit(for: [.elementDetection, .hitRegion, .sufficientElementDescription]) { issue in
            let description = "\(issue.auditType): \(issue.compactDescription) — \(issue.element?.debugDescription ?? "no element")"
            if let element = issue.element, element.exists, element.frame.intersects(barFrame) {
                problems.append("\(route): audit — \(description)")
            } else {
                dropped.append(description)
            }
            return true
        }
        if !dropped.isEmpty {
            let attachment = XCTAttachment(string: dropped.joined(separator: "\n"))
            attachment.name = "audit issues outside the bottom bar — \(route)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        return problems
    }
}
