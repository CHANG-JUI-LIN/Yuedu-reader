import StoreKitTest
import XCTest

/// 書架分組：左右滑在「全部」和各分組之間翻頁，分組列跟著選中；點分組翻到那一頁；一個字的
/// 分組名也不會讓膠囊窄過 44pt。「全部」把每個分組收成一個資料夾，點了推入那個分組的頁面。
///
/// `-seed-shelf grouped` gives it a shelf of twelve books and two groups (`BookStoreTestSeed`).
final class BookshelfGroupsUITests: XCTestCase {
    /// An erased simulator has no Apple ID, and the app's StoreKit check asks for one over the
    /// shelf; the local session answers it instead.
    private var storeKitSession: SKTestSession?

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Group bar

    @MainActor
    func testSwipingPagesBetweenGroups() throws {
        for isGrid in [false, true] {
            let app = try launchShelf(grid: isGrid)
            let chips = groupChips(in: app)
            let all = chips.element(boundBy: 0)
            let firstGroup = chips.element(boundBy: 1)
            XCTAssertTrue(all.isSelected, "the shelf opens on 全部")

            // On the first folder, which leads 全部: over a book row a swipe to the left opens its
            // 置頂／刪除 instead (FB-184).
            let folder = shelf(in: app, grid: isGrid)
                .descendants(matching: .any).matching(identifier: "home_group_folder").firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 10), app.debugDescription)
            folder.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: folder.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.3)),
                       withVelocity: 1200, thenHoldForDuration: 0)
            XCTAssertTrue(waitUntil(firstGroup, isSelected: true), "a swipe to the left pages to the first group")
            XCTAssertFalse(all.isSelected)
            assertOnePageInView(in: app, grid: isGrid)
            attachScreenshot(of: app, named: "Swiped to the first group, grid \(isGrid)")

            shelf(in: app, grid: isGrid).swipeRight()
            XCTAssertTrue(waitUntil(all, isSelected: true), "a swipe to the right pages back to 全部")
            XCTAssertFalse(firstGroup.isSelected)
            app.terminate()
        }
    }

    /// The last group is pages away from 全部: a tap goes straight there, without stopping
    /// on a page in between.
    @MainActor
    func testTappingAGroupPagesToIt() throws {
        let app = try launchShelf(grid: false)
        let chips = groupChips(in: app)
        let lastGroup = chips.element(boundBy: chips.count - 1)
        lastGroup.tap()
        XCTAssertTrue(waitUntil(lastGroup, isSelected: true), "a tapped group is the page in view")
        XCTAssertFalse(chips.element(boundBy: 0).isSelected)
        for index in 1..<(chips.count - 1) {
            XCTAssertFalse(chips.element(boundBy: index).isSelected, "the page stopped on the way at group \(index)")
        }
        assertOnePageInView(in: app, grid: false)
        attachScreenshot(of: app, named: "Tapped the last group")
    }

    @MainActor
    func testGroupChipsKeepTheirMinimumWidth() throws {
        let app = try launchShelf(grid: false)
        let chips = groupChips(in: app)
        for index in 0..<chips.count {
            let chip = chips.element(boundBy: index)
            XCTAssertGreaterThanOrEqual(chip.frame.width, 44, "\(chip.label) is narrower than 44pt")
            XCTAssertGreaterThanOrEqual(chip.frame.width, chip.frame.height, "\(chip.label) is narrower than it is tall")
        }
        attachScreenshot(of: app, named: "Group bar")
    }

    /// Covers passing under the chips made a muddle of both: the chips go once the page
    /// leaves its top, and are back once it is at its top again.
    @MainActor
    func testGroupChipsLeaveWithTheTitle() throws {
        guard #available(iOS 26.0, *) else {
            throw XCTSkip("Before iOS 26 nothing passes under the chips, so they stay (HomeView.groupedShelf).")
        }
        let app = try launchShelf(grid: false)
        let chips = groupChips(in: app)
        let shelf = shelf(in: app, grid: false)

        shelf.swipeUp()
        XCTAssertTrue(chips.firstMatch.waitForNonExistence(timeout: 5), "the chips stay over a scrolled page: \(app.debugDescription)")
        attachScreenshot(of: app, named: "Scrolled, no chips")

        for _ in 0..<3 where !chips.firstMatch.exists {
            shelf.swipeDown()
        }
        XCTAssertTrue(chips.firstMatch.waitForExistence(timeout: 5), "the chips are not back at the top: \(app.debugDescription)")
    }

    // MARK: - Folders

    /// A folder's ••• holds 重命名分組, which opens on the group's name, and 解散分組, which
    /// asks first. Both are cancelled here, so the shelf's groups stay as they were; the store's
    /// tests cover what a rename and an ungroup change.
    @MainActor
    func testFolderMenuRenamesAndUngroupsOnlyWhenConfirmed() throws {
        for isGrid in [false, true] {
            try assertFolderMenuRenamesAndUngroupsOnlyWhenConfirmed(grid: isGrid)
        }
    }

    @MainActor
    private func assertFolderMenuRenamesAndUngroupsOnlyWhenConfirmed(grid: Bool) throws {
        let app = try launchShelf(grid: grid)
        _ = groupChips(in: app)
        let folder = shelf(in: app, grid: grid)
            .descendants(matching: .any).matching(identifier: "home_group_folder").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 10), app.debugDescription)
        let label = folder.label
        let group = try XCTUnwrap(label.components(separatedBy: "，").first)

        openMenu(of: folder, in: app, grid: grid)
        app.buttons["Rename Group"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(field.value as? String, group, "the rename opens on the group's name")
        // Tapped first: on an erased simulator the first keyboard can come up behind iOS's own
        // prompts (notifications, 滑動輸入), and the field does not get its focus back by itself.
        field.tap()
        field.typeText("X")
        attachScreenshot(of: app, named: "Renaming \(group)")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertEqual(folder.label, label, "a cancelled rename still renamed \(group)")

        openMenu(of: folder, in: app, grid: grid)
        app.buttons["Ungroup"].tap()
        let question = app.staticTexts["Ungroup “\(group)”?"]
        XCTAssertTrue(question.waitForExistence(timeout: 5), "解散分組 does not ask first: \(app.debugDescription)")
        attachScreenshot(of: app, named: "Ungroup \(group)?")
        let cancel = app.buttons["Cancel"]
        if cancel.exists {
            cancel.tap()
        } else {
            // From iOS 26 the question is a popover over the •••, which a tap outside cancels.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        }
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertEqual(folder.label, label, "a cancelled 解散分組 still ungrouped \(group)")
        app.terminate()
    }

    /// 全部 shows one folder per group — the groups' books are inside them, not beside them.
    @MainActor
    func testAllFoldsEachGroupIntoOneFolder() throws {
        for isGrid in [false, true] {
            let app = try launchShelf(grid: isGrid)
            let chips = groupChips(in: app)
            let shelf = shelf(in: app, grid: isGrid)
            let folders = shelf.descendants(matching: .any).matching(identifier: "home_group_folder")
            XCTAssertTrue(folders.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            for index in 1..<chips.count {
                let group = chips.element(boundBy: index).label
                let folder = folders.matching(NSPredicate(format: "label BEGINSWITH %@", group + "，")).firstMatch
                XCTAssertTrue(folder.exists, "全部 has no folder for \(group): \(app.debugDescription)")
            }
            XCTAssertEqual(folders.count, chips.count - 1, "one folder per group")
            attachScreenshot(of: app, named: "全部 with folders, grid \(isGrid)")
            app.terminate()
        }
    }

    /// A folder opens its group's page: the group's name as the title, its books in the
    /// shelf's layout, and 書架's options; back is 全部 again.
    @MainActor
    func testFolderPushesItsGroupsPage() throws {
        for isGrid in [false, true] {
            let app = try launchShelf(grid: isGrid)
            _ = groupChips(in: app)
            let folder = shelf(in: app, grid: isGrid)
                .descendants(matching: .any).matching(identifier: "home_group_folder").firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 10), app.debugDescription)
            let parts = folder.label.components(separatedBy: "，")
            let group = try XCTUnwrap(parts.first)
            folder.tap()

            let page = app.descendants(matching: .any)[isGrid ? "home_folder_grid" : "home_folder_list"]
            XCTAssertTrue(page.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.navigationBars[group].exists, "the page is titled \(group): \(app.debugDescription)")
            XCTAssertTrue(app.buttons["home_options_menu"].exists, "the group's page has 書架's options")
            XCTAssertFalse(app.buttons["home_add_book"].exists, "adding books stays on 書架")
            XCTAssertEqual(
                page.descendants(matching: .any).matching(identifier: "home_group_folder").count, 0,
                "a group's page lists its books, not folders"
            )
            attachScreenshot(of: app, named: "Folder \(group), grid \(isGrid)")

            app.navigationBars[group].buttons.element(boundBy: 0).tap()
            XCTAssertTrue(shelf(in: app, grid: isGrid).waitForExistence(timeout: 10), "back is 全部")
            XCTAssertTrue(groupChips(in: app).element(boundBy: 0).isSelected)

            if isGrid {
                // Under the folder, its name and its count open it as the cover does; the •••
                // beside the count is the menu's (testFolderMenuRenamesAndUngroupsOnlyWhenConfirmed).
                let frame = folder.frame
                let nameLine = (frame.width * 3 / 2 + frame.height - 32) / 2
                for (part, dy) in [("name", nameLine), ("count", frame.height - 16)] {
                    folder.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 16, dy: dy)).tap()
                    XCTAssertTrue(page.waitForExistence(timeout: 10),
                                  "the folder's \(part) did not open it: \(app.debugDescription)")
                    app.navigationBars[group].buttons.element(boundBy: 0).tap()
                    XCTAssertTrue(page.waitForNonExistence(timeout: 10), "back is 全部")
                }
            }
            app.terminate()
        }
    }

    // MARK: - A book's •••

    /// A book's ••• holds 加入分組: a group from its list takes the book into that group's
    /// folder, and 新建分組 names a new group in an alert and puts the book there. On iOS 17 the
    /// list is a pushed page, as a sheet asked for from a menu can be dropped there
    /// (`MenuModalPresentationPolicy`); from iOS 18 it is a sheet.
    @MainActor
    func testBookMenuAddsTheBookToAGroup() throws {
        for isGrid in [false, true] {
            let app = try launchShelf(grid: isGrid)
            let chips = groupChips(in: app)
            let groupsBefore = chips.count - 1
            let group = chips.element(boundBy: 1).label
            let shelf = shelf(in: app, grid: isGrid)
            let folder = shelf.descendants(matching: .any).matching(identifier: "home_group_folder")
                .matching(NSPredicate(format: "label BEGINSWITH %@", group + "，")).firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 10), app.debugDescription)
            let folderBefore = folder.label

            if #unavailable(iOS 18.0) {
                // Pushed, with no 取消: back leaves 加入分組 without a choice, on 全部.
                let unchosen = openAddToGroup(ofBook: "測試書1", on: shelf, in: app, grid: isGrid)
                app.navigationBars["Add to Group"].buttons.element(boundBy: 0).tap()
                XCTAssertTrue(unchosen.waitForNonExistence(timeout: 5), "back did not leave 加入分組")
                XCTAssertTrue(book("測試書1", on: shelf).waitForExistence(timeout: 5),
                              "back moved the book or left 全部: \(app.debugDescription)")
            }

            // An existing group.
            let picker = openAddToGroup(ofBook: "測試書1", on: shelf, in: app, grid: isGrid)
            attachScreenshot(of: app, named: "加入分組, grid \(isGrid)")
            picker.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", group)).firstMatch.tap()
            XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "加入分組 stayed open after a group was chosen")
            XCTAssertTrue(
                book("測試書1", on: shelf).waitForNonExistence(timeout: 5),
                "the book is still loose on 全部: \(app.debugDescription)"
            )
            XCTAssertNotEqual(folder.label, folderBefore, "\(group)'s folder did not take the book")

            // 新建分組.
            let newGroupPicker = openAddToGroup(ofBook: "測試書2", on: shelf, in: app, grid: isGrid)
            newGroupPicker.buttons["New Group"].tap()
            let field = app.alerts.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
            field.tap() // as in testFolderMenuRenamesAndUngroupsOnlyWhenConfirmed
            field.typeText("Z")
            app.alerts.buttons["New"].tap()
            XCTAssertTrue(newGroupPicker.waitForNonExistence(timeout: 5), "加入分組 stayed open after 新建分組")
            XCTAssertTrue(app.buttons.matching(identifier: "home_group_chip")["Z"].waitForExistence(timeout: 5),
                          "no chip for the new group: \(app.debugDescription)")
            XCTAssertEqual(app.buttons.matching(identifier: "home_group_chip").count, groupsBefore + 2)
            XCTAssertFalse(book("測試書2", on: shelf).exists, "the book is still loose on 全部")
            attachScreenshot(of: app, named: "After 新建分組, grid \(isGrid)")
            app.terminate()
        }
    }

    /// On a group's page, moving its last book out with the book's 加入分組 empties the group,
    /// and its page closes — on iOS 17 together with the pushed 加入分組 — back to 全部, where
    /// the other group's folder still opens.
    @MainActor
    func testBookMenuMovesAGroupsLastBookOut() throws {
        for isGrid in [false, true] {
            let app = try launchShelf(grid: isGrid)
            let chips = groupChips(in: app)
            let groupsBefore = chips.count - 1
            let shelf = shelf(in: app, grid: isGrid)
            let folders = shelf.descendants(matching: .any).matching(identifier: "home_group_folder")
            XCTAssertTrue(folders.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            let group = try XCTUnwrap(folders.firstMatch.label.components(separatedBy: "，").first)
            let other = try XCTUnwrap(
                (1..<chips.count).map { chips.element(boundBy: $0).label }.first { $0 != group }
            )
            folders.firstMatch.tap()
            let page = app.descendants(matching: .any)[isGrid ? "home_folder_grid" : "home_folder_list"]
            XCTAssertTrue(page.waitForExistence(timeout: 10), app.debugDescription)

            if #unavailable(iOS 18.0) {
                // Back leaves the pushed 加入分組 for the group's page, not for 全部.
                let unchosen = openAddToGroup(ofBook: "\(group)書1", on: page, in: app, grid: isGrid)
                app.navigationBars["Add to Group"].buttons.element(boundBy: 0).tap()
                XCTAssertTrue(unchosen.waitForNonExistence(timeout: 5), "back did not leave 加入分組")
                XCTAssertTrue(app.navigationBars[group].waitForExistence(timeout: 5),
                              "back left \(group)'s page: \(app.debugDescription)")
            }

            for index in 1...2 {
                let picker = openAddToGroup(ofBook: "\(group)書\(index)", on: page, in: app, grid: isGrid)
                if index == 2 { attachScreenshot(of: app, named: "\(group)'s last book, grid \(isGrid)") }
                picker.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", other)).firstMatch.tap()
                XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "加入分組 stayed open: \(app.debugDescription)")
            }

            XCTAssertTrue(page.waitForNonExistence(timeout: 5), "the emptied group's page stayed: \(app.debugDescription)")
            XCTAssertTrue(shelf.waitForExistence(timeout: 5), "not back on 全部: \(app.debugDescription)")
            XCTAssertEqual(app.buttons.matching(identifier: "home_group_chip").count, groupsBefore,
                           "\(group) still has a chip")
            let otherFolder = folders.matching(NSPredicate(format: "label BEGINSWITH %@", other + "，")).firstMatch
            XCTAssertTrue(otherFolder.exists, app.debugDescription)
            attachScreenshot(of: app, named: "Back on 全部, grid \(isGrid)")
            otherFolder.tap()
            XCTAssertTrue(page.waitForExistence(timeout: 10), "\(other)'s folder no longer opens: \(app.debugDescription)")
            XCTAssertTrue(app.navigationBars[other].exists, app.debugDescription)
            app.terminate()
        }
    }

    /// 編輯書籍資訊 from a book's ••• closes back to the page the book is on: 全部, or a group's
    /// page, which stays while the group keeps a book and closes back to 全部 once the editor
    /// moves its last book out. On iOS 17 the editor is pushed (`BookInfoEditPresentationPolicy`);
    /// from iOS 18 it is a sheet.
    @MainActor
    func testEditDetailsClosesToTheBooksPage() throws {
        for isGrid in [false, true] {
            let app = try launchShelf(grid: isGrid)
            let chips = groupChips(in: app)
            let groupsBefore = chips.count - 1
            let shelf = shelf(in: app, grid: isGrid)

            // On 全部.
            var done = openEditDetails(ofBook: "測試書1", on: shelf, in: app, grid: isGrid)
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 5), "書籍資訊 stayed open after 完成")
            XCTAssertTrue(book("測試書1", on: shelf).waitForExistence(timeout: 5),
                          "完成 left 全部: \(app.debugDescription)")

            let folders = shelf.descendants(matching: .any).matching(identifier: "home_group_folder")
            XCTAssertTrue(folders.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            let group = try XCTUnwrap(folders.firstMatch.label.components(separatedBy: "，").first)
            let other = try XCTUnwrap(
                (1..<chips.count).map { chips.element(boundBy: $0).label }.first { $0 != group }
            )
            folders.firstMatch.tap()
            let page = app.descendants(matching: .any)[isGrid ? "home_folder_grid" : "home_folder_list"]
            XCTAssertTrue(page.waitForExistence(timeout: 10), app.debugDescription)

            // On the group's page, unchanged.
            done = openEditDetails(ofBook: "\(group)書1", on: page, in: app, grid: isGrid)
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 5), "書籍資訊 stayed open after 完成")
            XCTAssertTrue(app.navigationBars[group].waitForExistence(timeout: 5),
                          "完成 left \(group)'s page: \(app.debugDescription)")
            XCTAssertTrue(page.exists, app.debugDescription)

            if #unavailable(iOS 18.0) {
                // Pushed, with no 關閉: back leaves 書籍資訊 for the group's page, not for 全部.
                done = openEditDetails(ofBook: "\(group)書1", on: page, in: app, grid: isGrid)
                app.navigationBars["Book Info"].buttons.element(boundBy: 0).tap()
                XCTAssertTrue(done.waitForNonExistence(timeout: 5), "back did not leave 書籍資訊")
                XCTAssertTrue(app.navigationBars[group].waitForExistence(timeout: 5),
                              "back left \(group)'s page: \(app.debugDescription)")
            }

            // Into the other group: the page stays while the group keeps a book, then closes.
            for index in 1...2 {
                let title = "\(group)書\(index)"
                done = openEditDetails(ofBook: title, on: page, in: app, grid: isGrid)
                let groupButton = app.buttons.matching(
                    NSPredicate(format: "label == %@ AND identifier != %@", other, "home_group_chip")
                ).firstMatch
                for _ in 0..<6 where !(groupButton.exists && groupButton.isHittable) { app.swipeUp() }
                XCTAssertTrue(groupButton.isHittable, "no \(other) among the editor's groups: \(app.debugDescription)")
                groupButton.tap()
                if index == 2 { attachScreenshot(of: app, named: "\(title) to \(other), grid \(isGrid)") }
                done.tap()
                XCTAssertTrue(done.waitForNonExistence(timeout: 5), "書籍資訊 stayed open after 完成")
                if index == 1 {
                    XCTAssertTrue(app.navigationBars[group].waitForExistence(timeout: 5),
                                  "完成 left \(group)'s page: \(app.debugDescription)")
                    XCTAssertTrue(book(title, on: page).waitForNonExistence(timeout: 5),
                                  "\(title) is still in \(group): \(app.debugDescription)")
                }
            }

            XCTAssertTrue(page.waitForNonExistence(timeout: 5), "the emptied group's page stayed: \(app.debugDescription)")
            XCTAssertTrue(shelf.waitForExistence(timeout: 5), "not back on 全部: \(app.debugDescription)")
            XCTAssertEqual(app.buttons.matching(identifier: "home_group_chip").count, groupsBefore,
                           "\(group) still has a chip")
            let otherFolder = folders.matching(NSPredicate(format: "label BEGINSWITH %@", other + "，")).firstMatch
            XCTAssertTrue(otherFolder.exists, app.debugDescription)
            otherFolder.tap()
            XCTAssertTrue(page.waitForExistence(timeout: 10), "\(other)'s folder no longer opens: \(app.debugDescription)")
            XCTAssertTrue(app.navigationBars[other].exists, app.debugDescription)
            XCTAssertTrue(book("\(group)書2", on: page).exists, "\(group)書2 is not in \(other): \(app.debugDescription)")
            app.terminate()
        }
    }

    /// 選取's 加入分組 moves every selected book into the chosen group and ends 選取.
    @MainActor
    func testSelectionAddsTheBooksToAGroup() throws {
        let app = try launchShelf(grid: true)
        let chips = groupChips(in: app)
        let group = chips.element(boundBy: 1).label
        let shelf = shelf(in: app, grid: true)
        let first = book("測試書1", on: shelf)
        let second = book("測試書2", on: shelf)
        XCTAssertTrue(second.waitForExistence(timeout: 10), app.debugDescription)

        app.buttons["home_options_menu"].tap()
        let select = app.buttons["Select"]
        XCTAssertTrue(select.waitForExistence(timeout: 5), app.debugDescription)
        select.tap()
        let addToGroup = app.buttons["home_add_to_group"]
        XCTAssertTrue(addToGroup.waitForExistence(timeout: 5), app.debugDescription)
        first.tap()
        second.tap()
        XCTAssertTrue(addToGroup.isEnabled, "two books are selected")
        addToGroup.tap()

        let picker = app.descendants(matching: .any)["home_add_to_group_list"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "加入分組 did not open: \(app.debugDescription)")
        picker.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", group)).firstMatch.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "加入分組 stayed open")
        XCTAssertTrue(addToGroup.waitForNonExistence(timeout: 5), "選取 did not end: \(app.debugDescription)")
        XCTAssertTrue(first.waitForNonExistence(timeout: 5), "測試書1 is still loose on 全部")
        XCTAssertFalse(second.exists, "測試書2 is still loose on 全部")
    }

    // MARK: - Helpers

    /// A loose book on 全部, by its title (the label goes on with the author after a "，").
    @MainActor
    private func book(_ title: String, on shelf: XCUIElement) -> XCUIElement {
        shelf.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", title + "，")).firstMatch
    }

    /// Taps a book's ••• where it sits — it is not its own element — and then `item` in it.
    @MainActor
    private func tapBookMenuItem(
        _ item: String, ofBook title: String, on shelf: XCUIElement, in app: XCUIApplication, grid: Bool
    ) {
        let row = book(title, on: shelf)
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        let frame = row.frame
        let corner = grid ? CGVector(dx: frame.width - 12, dy: frame.height - 12)
            : CGVector(dx: frame.width - 22, dy: frame.height - 32)
        row.coordinate(withNormalizedOffset: .zero).withOffset(corner).tap()
        let button = app.buttons[item]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(item) in the book's •••: \(app.debugDescription)")
        button.tap()
    }

    /// Opens a book's 編輯書籍資訊 — a sheet, or (iOS 17) a pushed page — and returns its 完成.
    @MainActor
    private func openEditDetails(
        ofBook title: String, on shelf: XCUIElement, in app: XCUIApplication, grid: Bool
    ) -> XCUIElement {
        tapBookMenuItem("Edit Details", ofBook: title, on: shelf, in: app, grid: grid)
        XCTAssertTrue(app.navigationBars["Book Info"].waitForExistence(timeout: 5),
                      "書籍資訊 did not open: \(app.debugDescription)")
        let done = app.navigationBars["Book Info"].buttons["Done"]
        XCTAssertTrue(done.exists, app.debugDescription)
        return done
    }

    /// Opens a book's 加入分組; returns the list of groups, a sheet or (iOS 17) a pushed page.
    @MainActor
    private func openAddToGroup(
        ofBook title: String, on shelf: XCUIElement, in app: XCUIApplication, grid: Bool
    ) -> XCUIElement {
        tapBookMenuItem("Add to Group", ofBook: title, on: shelf, in: app, grid: grid)
        let picker = app.descendants(matching: .any)["home_add_to_group_list"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "加入分組 did not open: \(app.debugDescription)")
        if #unavailable(iOS 18.0) {
            XCTAssertTrue(app.navigationBars["Add to Group"].exists, "on iOS 17 加入分組 is pushed")
        }
        return picker
    }

    /// The folder's ••• is not its own element — VoiceOver has its items as the folder's
    /// actions — so it is tapped where it sits, at the row's bottom trailing corner.
    /// In the grid it sits at the end of the count line, under the cover; tapping it must
    /// open the menu, not the folder.
    @MainActor
    private func openMenu(of folder: XCUIElement, in app: XCUIApplication, grid: Bool) {
        let frame = folder.frame
        let corner = grid ? CGVector(dx: frame.width - 16, dy: frame.height - 16)
            : CGVector(dx: frame.width - 22, dy: frame.height - 32)
        folder.coordinate(withNormalizedOffset: .zero).withOffset(corner).tap()
        XCTAssertTrue(app.buttons["Rename Group"].waitForExistence(timeout: 5), "no ••• menu: \(app.debugDescription)")
        XCTAssertFalse(
            app.descendants(matching: .any)[grid ? "home_folder_grid" : "home_folder_list"].exists,
            "the ••• opened the folder"
        )
    }

    @MainActor
    private func launchShelf(grid: Bool) throws -> XCUIApplication {
        storeKitSession = try StoreKitTestSessions.fresh(StoreKitTestSessions.yueduPro())
        // A simulator that never answered the notification prompt shows it at launch, and
        // SpringBoard's alert takes every touch meant for the shelf until it is answered.
        addUIInterruptionMonitor(withDescription: "System permission prompt") { alert in
            alert.buttons.element(boundBy: 0).tap()
            return true
        }
        let app = XCUIApplication()
        // English, as the menu's labels here are: an erased simulator can come up in 繁中.
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES", "-yd_root_tab_visible_ids", "(bookshelf, settings)",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-bookLayoutIsGrid", grid ? "YES" : "NO",
                               "-bookSortOrder", "manual", "-seed-shelf", "grouped"]
        app.launch()
        return app
    }

    /// 全部 and then each group, in the bar's order.
    @MainActor
    private func groupChips(in app: XCUIApplication) -> XCUIElementQuery {
        let chips = app.buttons.matching(identifier: "home_group_chip")
        XCTAssertTrue(chips.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertGreaterThanOrEqual(chips.count, 2, "the shelf needs at least one group")
        return chips
    }

    @MainActor
    private func shelf(in app: XCUIApplication, grid: Bool) -> XCUIElement {
        let shelf = app.descendants(matching: .any)[grid ? "home_book_grid" : "home_book_list"]
        XCTAssertTrue(shelf.waitForExistence(timeout: 10), app.debugDescription)
        return shelf
    }

    /// VoiceOver reads one page: the others are hidden from it.
    @MainActor
    private func assertOnePageInView(in app: XCUIApplication, grid: Bool) {
        let pages = app.descendants(matching: .any).matching(identifier: grid ? "home_book_grid" : "home_book_list")
        XCTAssertEqual(pages.count, 1, app.debugDescription)
    }

    @MainActor
    private func waitUntil(_ element: XCUIElement, isSelected: Bool) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isSelected == %@", NSNumber(value: isSelected)),
            object: element
        )
        return XCTWaiter().wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
