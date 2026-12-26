import StoreKitTest
import XCTest

final class EdgeTTSSettingsUITests: XCTestCase {
    /// Without it iOS 17.5 covers the app with the system's Apple ID sign-in.
    private var storeKitSession: SKTestSession?

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testBuiltInVoiceSelectionAndNativePicker() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-no-official-modules", "-onboarding.completed", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        seedImportedVoices(app)
        app.launch()
        openSettings(app)

        let source = app.buttons["tts_edge_source"]
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        let system = app.buttons["tts_system_source"]
        XCTAssertTrue(system.exists)
        system.tap()
        XCTAssertEqual(system.value as? String, "In Use")
        source.tap()
        XCTAssertEqual(system.value as? String, "Not Selected")
        XCTAssertEqual(source.value as? String, "In Use")
        XCTAssertTrue(app.staticTexts["tts_builtin_section"].exists)
        let builtInHeight = app.cells.containing(.button, identifier: "tts_edge_source").firstMatch.frame.height
        // The cloud voices sit between, so the imported ones start below the fold.
        let imported = app.descendants(matching: .any)["tts_imported_fixture-account"].firstMatch
        for _ in 0..<3 where !imported.isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["tts_imported_section"].exists)
        XCTAssertTrue(imported.exists)
        XCTAssertFalse(app.staticTexts["@js:fixture-account"].exists)
        XCTAssertFalse(app.staticTexts["Account Required"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "sent to Microsoft")).firstMatch.exists)
        let importedCell = app.cells.containing(.any, identifier: "tts_imported_fixture-account").firstMatch
        XCTAssertEqual(builtInHeight, importedCell.frame.height, accuracy: 1)
        attach("edge-tts-settings")

        let picker = app.descendants(matching: .any)["tts_edge_voice"].firstMatch
        for _ in 0..<3 where !picker.isHittable { app.swipeDown() }
        XCTAssertTrue(picker.exists)
        picker.tap()
        let voice = app.buttons["Yunxi · Mandarin · Male"].firstMatch
        for _ in 0..<4 where !voice.isHittable { app.swipeUp() }
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        attach("edge-tts-voice-picker")
        voice.tap()
        // Native navigation-link pickers may return immediately after selection.
        if !source.waitForExistence(timeout: 2) { app.navigationBars.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue((picker.value as? String)?.contains("Yunxi") == true)
        XCTAssertTrue(app.buttons["tts_edge_preview"].exists)
        attach("edge-tts-selected-voice")
    }

    @MainActor
    func testTraditionalChineseLargestTextLayout() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "-onboarding.completed", "YES",
            "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-AppleInterfaceStyle", "Dark",
        ]
        seedImportedVoices(app)
        app.launch()
        openSettings(app)
        let source = app.buttons["tts_edge_source"]
        for _ in 0..<4 where !source.isHittable { app.swipeUp() }
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        attach("edge-tts-traditional-chinese-large-text")
        let picker = app.descendants(matching: .any)["tts_edge_voice"].firstMatch
        for _ in 0..<3 where !picker.isHittable { app.swipeUp() }
        picker.tap()
        let firstVoice = app.buttons["曉臻・台灣華語・女聲"].firstMatch
        for _ in 0..<4 where !firstVoice.isHittable { app.swipeDown() }
        XCTAssertTrue(firstVoice.waitForExistence(timeout: 5))
        attach("edge-tts-voice-picker-large-text")
    }

    /// 選取 mode: the bottom bar acts on the imported voices picked, after asking.
    @MainActor
    func testSelectionModeDeletesImportedVoices() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-no-official-modules", "-onboarding.completed", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        seedImportedVoices(app)
        app.launch()
        openSettings(app)

        XCTAssertTrue(app.buttons["tts_edge_source"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["tts.selectAll"].exists)
        app.navigationBars.buttons["More"].firstMatch.tap()
        app.buttons["Select"].firstMatch.tap()
        XCTAssertTrue(app.buttons["tts.selectAll"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.toolbars.buttons["Delete"].isEnabled)
        let first = app.descendants(matching: .any)["tts_imported_fixture-account"].firstMatch
        let second = app.descendants(matching: .any)["tts_imported_fixture-simple"].firstMatch
        first.tap()
        XCTAssertTrue(app.navigationBars["1 selected"].waitForExistence(timeout: 5))
        attach("tts-one-selected")
        app.toolbars.buttons["Delete"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        XCTAssertTrue(second.exists)

        // Deleting the last one leaves 選取 by itself.
        app.buttons["tts.selectAll"].tap()
        app.toolbars.buttons["Delete"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["tts_edge_source"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["tts.selectAll"].exists)
    }

    /// 清除已匯入語音源 asks before it clears, from a menu and, before iOS 18, from a chooser.
    @MainActor
    func testClearingImportedVoicesAsks() throws {
        storeKitSession = try StoreKitTestSessions.fresh(StoreKitTestSessions.yueduPro())
        let app = XCUIApplication()
        app.launchArguments += ["-no-official-modules", "-onboarding.completed", "YES", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        seedImportedVoices(app, json: #"[{"id":"shared","name":"共用識別甲","urlTemplate":"https://example.invalid/a","headers":{}},{"id":"shared","name":"共用識別乙","urlTemplate":"https://example.invalid/b","headers":{}},{"id":"other","name":"另一個","urlTemplate":"https://example.invalid/c","headers":{}}]"#)
        app.launch()
        openSettings(app)

        let more = app.navigationBars.buttons["更多"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        // Two of the three share an id and go together: selecting one says two.
        let row = { (name: String) in
            app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH 'tts_imported_' AND label == %@", name)).firstMatch
        }
        more.tap()
        app.buttons["選取"].firstMatch.tap()
        XCTAssertTrue(app.buttons["tts.selectAll"].waitForExistence(timeout: 5))
        row("共用識別甲").tap()
        XCTAssertTrue(app.navigationBars["已選 2 個"].waitForExistence(timeout: 5))
        app.toolbars.buttons["刪除"].tap()
        XCTAssertTrue(app.staticTexts["確定要刪除 2 個語音源嗎？"].waitForExistence(timeout: 5))
        app.alerts.buttons["刪除"].tap()
        XCTAssertTrue(row("共用識別甲").waitForNonExistence(timeout: 5))
        XCTAssertFalse(row("共用識別乙").exists)
        XCTAssertTrue(row("另一個").exists)
        app.navigationBars.buttons["完成"].firstMatch.tap()

        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        app.buttons["清除已匯入語音源"].firstMatch.tap()
        let confirm = app.alerts.buttons["刪除"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["確定要刪除 1 個語音源嗎？"].exists)
        attach("tts-clear-asks")
        confirm.tap()
        XCTAssertTrue(more.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func seedImportedVoices(_ app: XCUIApplication, json: String = #"[{"id":"fixture-account","name":"小米 MiMo TTS","urlTemplate":"@js:fixture-account","headers":{},"loginUi":"[]"},{"id":"fixture-simple","name":"納米 AI TTS","urlTemplate":"https://example.invalid/tts","headers":{}}]"#) {
        let hex = Data(json.utf8).map { String(format: "%02x", $0) }.joined()
        app.launchArguments += ["-yd_imported_tts_sources", "<\(hex)>"]
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication) {
        let notNow = app.buttons["Don’t Allow"]
        if notNow.waitForExistence(timeout: 2) { notNow.tap() }
        let settings = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Settings", "設定"])).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        let entry = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Read Aloud", "語音朗讀設定"])).firstMatch
        for _ in 0..<6 where !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
    }

    @MainActor
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
