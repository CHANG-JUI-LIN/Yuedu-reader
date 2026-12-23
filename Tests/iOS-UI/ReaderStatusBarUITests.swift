import UIKit
import XCTest
import zlib

/// 顯示狀態列: with the reading menu closed the status bar stands over the page, and nothing of
/// the book is drawn in the band it stands in — not text scrolled up through it with the 頁首
/// off, not a comic's picture. Off, a comic fills the screen as it did.
final class ReaderStatusBarUITests: XCTestCase {
    private let title = "狀態列測試"
    private var folder: URL!
    /// The status bar's lower edge over 書架, as a share of the screen's height: read before the
    /// book is open, since a hidden status bar has no frame.
    private var statusBarEdge = 0.0

    override func setUpWithError() throws {
        continueAfterFailure = false
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderStatusBar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @MainActor
    func testScrolledTextStaysOutOfTheStatusBar() throws {
        let line = "捲動的正文不能從時間和電量底下穿過去，每一行都要在狀態列下面消失。"
        let text = "第1章 測試\n\n" + (0..<120).map { "\($0)\(line)\n\n" }.joined()
        let file = folder.appendingPathComponent("\(title).txt")
        try Data(text.utf8).write(to: file)
        // 頁首 and 頁尾 with nothing in them.
        let bars = Data(#"{"version":2,"fields":[],"showsHeaderDivider":false,"showsFooterDivider":false,"hidesHeaderOnChapterOpening":false}"#.utf8)
            .map { String(format: "%02x", $0) }.joined()
        let app = open(file, ["-yd_scroll_mode", "YES", "-yd_reader_bar_layout_data", "<\(bars)>", "-yd_reader_shows_status_bar", "YES"])
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "捲動的正文")).firstMatch
            .waitForExistence(timeout: 30), app.debugDescription)
        var before = try Screen(app, underClock: statusBarEdge)
        for turn in 0..<4 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7 - 0.13 * Double(turn + 1))))
            let screen = try Screen(app, underClock: statusBarEdge)
            attach(screen, "scroll-\(turn)")
            XCTAssertFalse(screen.showsSamePage(as: before), "the page did not scroll, drag \(turn)")
            before = screen
            XCTAssertTrue(screen.drawsStatusBar, "the status bar is up")
            XCTAssertFalse(screen.drawsSomething(in: screen.underClock), "text in the status bar's band, drag \(turn)")
        }
    }

    @MainActor
    func testComicStaysOutOfTheStatusBar() throws {
        for (mode, name) in [(1, "paged"), (4, "webtoon")] {
            let shown = try comicScreen(mode: mode, showsStatusBar: true)
            attach(shown, "comic-\(name)-shown")
            XCTAssertFalse(shown.isPicture(at: shown.underClock), "the picture under the status bar, mode \(name)")
            XCTAssertTrue(shown.drawsStatusBar, "the status bar is up and can be seen, mode \(name)")
            XCTAssertTrue(shown.isPicture(at: 0.5), "the comic is on screen, mode \(name)")
            let hidden = try comicScreen(mode: mode, showsStatusBar: false)
            attach(hidden, "comic-\(name)-hidden")
            XCTAssertTrue(hidden.isPicture(at: hidden.underClock), "without it the comic fills the screen, mode \(name)")
        }
    }

    /// A comic of pages longer than the screen in one colour, opened and its controls put away.
    @MainActor
    private func comicScreen(mode: Int, showsStatusBar: Bool) throws -> Screen {
        let file = folder.appendingPathComponent("\(title).cbz")
        if !FileManager.default.fileExists(atPath: file.path) {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let page = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 1304), format: format).pngData {
                UIColor.orange.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 600, height: 1304))
            }
            try Self.archive((1...6).map { ("00\($0).png", page) }).write(to: file)
        }
        let app = open(file, ["-yd_fixed_page_manga_default_mode", "\(mode)",
                              "-yd_reader_shows_status_bar", showsStatusBar ? "YES" : "NO"])
        var screen = try Screen(app, underClock: statusBarEdge)
        let deadline = Date().addingTimeInterval(20)
        while !screen.isPicture(at: 0.5), Date() < deadline { screen = try Screen(app, underClock: statusBarEdge) }
        let controls = app.buttons["返回"].firstMatch
        if controls.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(controls.waitForNonExistence(timeout: 5), app.debugDescription)
            screen = try Screen(app, underClock: statusBarEdge)
        }
        return screen
    }

    @MainActor
    private func open(_ file: URL, _ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-no-official-modules", "-onboarding.completed", "YES", "-AppleLanguages", "(zh-Hant)",
                               "-AppleLocale", "zh_TW", "-reset-reading-settings", "-auto-import-epub", file.path,
                               "-auto-import-title", title + file.pathExtension] + arguments
        app.launch()
        let shelf = app.tabBars.buttons["書架"].firstMatch
        XCTAssertTrue(shelf.waitForExistence(timeout: 30))
        shelf.tap()
        let band = XCUIApplication(bundleIdentifier: "com.apple.springboard").statusBars.firstMatch
        XCTAssertTrue(band.waitForExistence(timeout: 10))
        statusBarEdge = (band.frame.maxY - 2) / app.frame.height
        let book = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", title + file.pathExtension)).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 30), app.debugDescription)
        book.tap()
        XCTAssertTrue(shelf.waitForNonExistence(timeout: 15), app.debugDescription)
        return app
    }

    @MainActor
    private func attach(_ screen: Screen, _ name: String) {
        let shot = XCTAttachment(image: screen.image)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// A screenshot's pixels, by the share of the screen's height.
    private struct Screen {
        let image: UIImage
        private let pixels: [UInt8]
        private let width: Int
        private let height: Int
        /// The status bar's last points, under the clock and the battery.
        let underClock: Double

        @MainActor
        init(_ app: XCUIApplication, underClock: Double) throws {
            image = app.screenshot().image
            self.underClock = underClock
            let source = try XCTUnwrap(image.cgImage)
            width = source.width
            height = source.height
            var data = [UInt8](repeating: 0, count: width * height * 4)
            data.withUnsafeMutableBytes { buffer in
                CGContext(data: buffer.baseAddress, width: source.width, height: source.height, bitsPerComponent: 8,
                          bytesPerRow: source.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                    .draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
            }
            pixels = data
        }

        private func row(_ y: Double) -> [[Int]] {
            let start = Int(y * Double(height)) * width * 4
            return stride(from: start, to: start + width * 4, by: 4).map { [Int(pixels[$0]), Int(pixels[$0 + 1]), Int(pixels[$0 + 2])] }
        }

        /// Whether the clock stands in the band.
        var drawsStatusBar: Bool {
            stride(from: 0, to: underClock, by: underClock / 20).contains(where: drawsSomething)
        }

        /// Whether the lower half of the screen is as it was: the text stands where it stood.
        func showsSamePage(as other: Screen) -> Bool {
            pixels.count == other.pixels.count
                && pixels[(pixels.count / 2)...(pixels.count * 4 / 5)] == other.pixels[(pixels.count / 2)...(pixels.count * 4 / 5)]
        }

        /// Whether the row's left quarter, clear of the Dynamic Island, is more than one colour.
        func drawsSomething(in y: Double) -> Bool {
            let quarter = row(y).prefix(width / 4)
            guard let first = quarter.first else { return false }
            return quarter.contains { pixel in zip(pixel, first).contains { abs($0 - $1) > 48 } }
        }

        /// The comic's orange, a quarter of the way across.
        func isPicture(at y: Double) -> Bool {
            let pixel = row(y)[width / 4]
            return pixel[0] > 200 && (80...200).contains(pixel[1]) && pixel[2] < 90
        }
    }

    /// A zip of stored files.
    private static func archive(_ files: [(name: String, data: Data)]) -> Data {
        func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        var entries = Data(), directory = Data()
        for file in files {
            let name = Data(file.name.utf8)
            let crc = file.data.withUnsafeBytes { Int(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(file.data.count))) }
            let common = bytes(20, 2) + bytes(0, 2) + bytes(0, 2) + bytes(0, 2) + bytes(0x21, 2) + bytes(crc, 4)
                + bytes(file.data.count, 4) + bytes(file.data.count, 4) + bytes(name.count, 2) + bytes(0, 2)
            directory.append(contentsOf: bytes(0x0201_4b50, 4) + bytes(20, 2) + common + bytes(0, 2) + bytes(0, 2) + bytes(0, 2) + bytes(0, 4) + bytes(entries.count, 4))
            directory.append(name)
            entries.append(contentsOf: bytes(0x0403_4b50, 4) + common)
            entries.append(name)
            entries.append(file.data)
        }
        let end = bytes(0x0605_4b50, 4) + bytes(0, 4) + bytes(files.count, 2) + bytes(files.count, 2)
            + bytes(directory.count, 4) + bytes(entries.count, 4) + bytes(0, 2)
        return entries + directory + Data(end)
    }
}
