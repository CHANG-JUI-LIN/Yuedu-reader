import Foundation
import Testing
import UIKit
@testable import YueduCoreText
@testable import yuedu_app

@Suite("Reader live style refresh", .serialized)
@MainActor
struct ReaderLiveStyleRefreshTests {
    @Test(arguments: [ReaderDisplayMode.paged, .scroll])
    func boldCanTurnOffBeforeGlobalPersistence(mode: ReaderDisplayMode) async throws {
        let global = GlobalSettings.shared
        let oldBold = global.readerFontBold
        let oldFont = global.selectedReaderFontPostScript
        defer {
            global.readerFontBold = oldBold
            global.selectedReaderFontPostScript = oldFont
        }
        global.selectedReaderFontPostScript = nil
        // ReaderConfig has already changed, but its debounced persistence has not.
        global.readerFontBold = true
        let renderer = try await load(EPUBPageRenderer.self, settings: settings(bold: true)) {
            // One untitled chapter: split as a file, a line starting 正文 is taken for a title.
            let text = "正文 Bold toggle regression"
            $0.loadTXTBook(text: text, chapterIndexes: [
                TXTChapterIndex(index: 0, title: "", contentRange: NSRange(location: 0, length: (text as NSString).length)),
            ], renderSize: CGSize(width: 320, height: 480), settings: $1)
        }
        for bold in [false, true, false] {
            try await refresh(renderer, intent: .layout, mode: mode, settings: settings(bold: bold))
            let text = try #require(content(renderer, mode: mode).compactMap { item -> DisplayTextItem? in
                if case .text(let text) = item, text.text.contains("Bold") { return text }
                return nil
            }.first)
            #expect(text.font.fontDescriptor.symbolicTraits.contains(.traitBold) == bold)
            if !bold {
                #expect(text.attributedText.attribute(.strokeWidth, at: 0, effectiveRange: nil) == nil)
            }
        }
    }

    @Test(arguments: [ReaderDisplayMode.paged, .scroll])
    func bubbleStyleRebuildsVisibleAndInactiveModes(mode: ReaderDisplayMode) async throws {
        let global = GlobalSettings.shared
        let oldFollow = global.commentBubbleFollowsSourceSVG
        let oldPreset = global.commentBubblePresetMode
        let oldScale = global.commentBubbleScale
        defer {
            global.commentBubbleFollowsSourceSVG = oldFollow
            global.commentBubblePresetMode = oldPreset
            global.commentBubbleScale = oldScale
        }
        global.commentBubbleFollowsSourceSVG = false
        global.commentBubblePresetMode = .square
        global.commentBubbleScale = 1
        let review = ReaderHTMLUtilities.rewriteReviewComments(
            #"<comment count="12" onClick="java.startBrowser('https://example.com/r?p=12','段评')"/>"#)
        let book = MutableOnlineBook(chapterCount: 1, bodies: [0: "<p>正文\(review)</p>"], html: true)
        let renderer = try await load(EPUBPageRenderer.self, settings: settings()) {
            $0.loadWithProvider(contentProvider: book, chapterSourceHrefs: [nil], bookIdentifier: UUID().uuidString,
                                renderSize: CGSize(width: 320, height: 480), settings: $1, movesLegacyText: { _, _ in })
        }
        let originalWidth = try badgeWidth(content(renderer, mode: .paged))
        let otherMode: ReaderDisplayMode = mode == .paged ? .scroll : .paged

        for scale in [1.5, 1.0] {
            global.commentBubbleScale = scale
            try await refresh(renderer, intent: .documentStyle, mode: mode, settings: settings())
            let updatedWidth = try badgeWidth(content(renderer, mode: mode))
            #expect(abs(updatedWidth - originalWidth * scale) < 1)
            // The other engine already exists; changing modes must not restore old geometry.
            try await refresh(renderer, intent: .modeActivation, mode: otherMode, settings: settings())
            #expect(try badgeWidth(content(renderer, mode: otherMode)) == updatedWidth)
        }
    }

    private func settings(bold: Bool = false) -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "test", textColor: .black, backgroundColor: .white,
            fontSize: 20, lineHeightMultiple: 1.5, lineSpacing: 0,
            paragraphSpacing: 8, letterSpacing: 0, marginH: 0, marginV: 0,
            footerHeight: 0, contentInsets: .zero, isBold: bold
        )
    }

    /// A renderer `open` opens a book in, once its first layout is ready.
    private func load(_: EPUBPageRenderer.Type, settings: ReaderRenderSettings,
                      open: (EPUBPageRenderer, ReaderRenderSettings) -> Void) async throws -> EPUBPageRenderer {
        let renderer = EPUBPageRenderer()
        open(renderer, settings)
        let deadline = Date().addingTimeInterval(10)
        while !renderer.isCoreTextReady && Date() < deadline { await Task.yield() }
        try #require(renderer.isCoreTextReady)
        return renderer
    }

    private func refresh(_ renderer: EPUBPageRenderer, intent: ReaderRenderRefreshIntent,
                         mode: ReaderDisplayMode, settings: ReaderRenderSettings) async throws {
        let task = Task {
            await renderer.refresh(ReaderRenderRefreshRequest(
                intent: intent, mode: mode, settings: settings, position: .chapterStart(0),
                viewportSize: CGSize(width: 320, height: 480)
            ))
        }
        let deadline = Date().addingTimeInterval(10)
        while renderer.pendingVisibleRefreshCommit == nil && Date() < deadline { await Task.yield() }
        let commit = try #require(renderer.pendingVisibleRefreshCommit)
        #expect(commit.position == .chapterStart(0))
        if mode == .scroll {
            let success = await renderer.scrollEngine?.reslice(
                restoreAt: 0, contentWidth: 320, restorePosition: commit.position
            )
            #expect(success == true)
        }
        renderer.finishVisibleRefresh(transactionID: commit.transactionID, outcome: .applied)
        #expect(await task.value.isCompleted)
    }

    /// What the chapter lays out in `mode`: the first page, or the scroll chapter.
    private func content(_ renderer: EPUBPageRenderer, mode: ReaderDisplayMode) throws -> [DisplayItem] {
        switch mode {
        case .paged:
            let page = try #require(renderer.engine?.pageViewController(at: 0) as? BrowserLayoutPageViewController)
            page.loadViewIfNeeded()
            return page.pageView.displayList.items
        case .scroll:
            let chapter = try #require(renderer.scrollEngine?.browserChapter(at: 0), "the browser engine lays the chapter out")
            return chapter.document.displayList.items
        }
    }

    /// How wide the chapter's comment bubble is drawn.
    private func badgeWidth(_ content: [DisplayItem]) throws -> CGFloat {
        try #require(content.compactMap { item -> CGFloat? in
            if case .image(let image) = item, image.source.contains("bubble") { return image.rect.rawValue.width }
            return nil
        }.first)
    }
}
