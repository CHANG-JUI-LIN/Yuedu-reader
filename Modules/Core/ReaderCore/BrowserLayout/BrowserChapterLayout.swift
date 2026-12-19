import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// One browser-laid-out chapter: pages, source text, anchors, and the
/// source-offset → page mapping.
struct BrowserChapterLayout {
    let spineIndex: Int
    var pages: [PageFragments] {
        didSet {
            pageSourceRanges = Self.buildPageRanges(pages, sourceText: sourceText)
            pageAddedStarts = Self.buildPageAddedStarts(pages, sourceText: sourceText)
        }
    }
    let sourceText: String
    let anchorOffsets: [String: Int]
    /// nodeID → owning `<a href>` (Phase 3A). Joined with page geometry to build
    /// `LinkInteractionRegionSet`; never consulted by layout.
    let linkAnchors: [Int: LinkAnchorInfo]
    let mediaAttachments: [Int: EPUBMediaAttachment]
    let pronunciationHints: [TTSPronunciationHint]
    let paragraphRanges: [NSRange]
    /// The units of the chapter's text 整章翻譯 was offered (`BrowserReaderTranslation`); none
    /// without translation on.
    let textUnits: [BrowserTextUnit]
    /// The picture characters of `sourceText`, and the map for offsets saved before they had one.
    let pictureOffsets: BrowserPictureOffsets
    /// Page-local source ranges (into `sourceText`), rebuilt whenever `pages`
    /// changes (incremental completion grows them).
    ///
    /// STORED, not computed. As a computed property it re-walked every fragment
    /// of every page on each access — and `pageIndex(forCharOffset:)` reads it
    /// INSIDE its binary-search loop, so one page-index lookup on a 40-page
    /// chapter cost ~7 full rebuilds (tens of thousands of fragment visits), on
    /// every page turn and every progress update.
    private(set) var pageSourceRanges: [NSRange]
    /// For a page of nothing but pictures added to the chapter (a module's comment cards), the
    /// picture it starts with; nil for every other page. Such a page shows no character of the
    /// source, so this is what its reading position is found by (`BrowserAddedContent`).
    private(set) var pageAddedStarts: [Int?] = []
    let fontSize: CGFloat
    let themeTextColor: PlatformColor
    let themeBackgroundColor: PlatformColor
    /// Lifecycle accounting: estimated retained bytes for this chapter's
    /// style tree / box tree / fragments (released on chapter eviction).
    var estimatedStyleBytes: Int64 = 0
    var estimatedBoxBytes: Int64 = 0
    var estimatedFragmentBytes: Int64 = 0
    /// Bytes of built DisplayLists for this chapter (released on eviction).
    var displayListBytes: Int64 = 0
    /// DEBUG-only: layout generation for on-device diagnostics.
    var diagnosticGeneration: Int = -1

    init(spineIndex: Int, pages: [PageFragments], sourceText: String, anchorOffsets: [String: Int],
         linkAnchors: [Int: LinkAnchorInfo] = [:],
         mediaAttachments: [Int: EPUBMediaAttachment] = [:],
         pronunciationHints: [TTSPronunciationHint] = [],
         paragraphRanges: [NSRange] = [],
         textUnits: [BrowserTextUnit] = [],
         pictureOffsets: BrowserPictureOffsets = BrowserPictureOffsets([]),
         fontSize: CGFloat, themeTextColor: PlatformColor, themeBackgroundColor: PlatformColor) {
        self.spineIndex = spineIndex
        self.pictureOffsets = pictureOffsets
        self.pages = pages
        self.sourceText = sourceText
        self.anchorOffsets = anchorOffsets
        self.linkAnchors = linkAnchors
        self.mediaAttachments = mediaAttachments
        self.pronunciationHints = pronunciationHints
        self.paragraphRanges = paragraphRanges
        self.textUnits = textUnits
        // `didSet` does not run during init.
        self.pageSourceRanges = Self.buildPageRanges(pages, sourceText: sourceText)
        self.pageAddedStarts = Self.buildPageAddedStarts(pages, sourceText: sourceText)
        self.fontSize = fontSize
        self.themeTextColor = themeTextColor
        self.themeBackgroundColor = themeBackgroundColor
    }

    static func buildPageRanges(_ pages: [PageFragments], sourceText: String) -> [NSRange] {
        BrowserPageGeometry.buildPageRanges(pages, sourceText: sourceText)
    }

    /// For each page, the added picture it starts with when it shows nothing of the book's
    /// (`BrowserChapterAdditions`): a page of cards alone is found by it.
    static func buildPageAddedStarts(_ pages: [PageFragments], sourceText: String) -> [Int?] {
        BrowserPageGeometry.buildPageAddedStarts(pages, sourceText: sourceText)
    }

    /// Page index containing `charOffset` (binary search, clamped to the page
    /// whose range is nearest — offsets from another engine's collapse space
    /// are approximate; the spec restores to *nearby* content). With `addedIndex`, the page
    /// of added pictures that holds that picture, when there is one.
    func pageIndex(forCharOffset charOffset: Int, addedIndex: Int? = nil) -> Int {
        BrowserPageGeometry.pageIndex(forCharOffset: charOffset, addedIndex: addedIndex, ranges: pageSourceRanges,
                                      addedStarts: pageAddedStarts, sourceText: sourceText)
    }

    func displayList(forPage localPage: Int, themeTextColor: PlatformColor, oldThemeColor: PlatformColor) -> DisplayList {
        guard pages.indices.contains(localPage) else { return .empty }
        return DisplayListBuilder.build(for: pages[localPage], sourceText: sourceText,
            themeTextColor: themeTextColor, oldThemeColor: oldThemeColor)
    }

    // MARK: - Lifecycle accounting

    /// Records this chapter's estimated style-tree / box-tree bytes (per
    /// chapter, so eviction can release them) and its current fragment bytes.
    mutating func recordLifecycleBytes(nodeCount: Int, boxCount: Int) {
        estimatedStyleBytes = Int64(nodeCount) * 120
        estimatedBoxBytes = Int64(boxCount) * 200
        refreshFragmentBytes()
        MemoryTracker.record(.domStyleTree, bytes: estimatedStyleBytes)
        MemoryTracker.record(.layoutBoxTree, bytes: estimatedBoxBytes)
    }

    /// Re-accounts fragment bytes after pages grew (incremental completion).
    mutating func refreshFragmentBytes() {
        let fragmentCount = pages.reduce(0) { total, page in
            total + Self.countFragments(page.fragments)
        }
        let delta = Int64(fragmentCount) * 60 - estimatedFragmentBytes
        if delta > 0 {
            MemoryTracker.record(.fragmentTree, bytes: delta)
        } else if delta < 0 {
            MemoryTracker.release(.fragmentTree, bytes: -delta)
        }
        estimatedFragmentBytes = Int64(fragmentCount) * 60
    }

    func releaseLifecycleBytes() {
        MemoryTracker.release(.domStyleTree, bytes: estimatedStyleBytes)
        MemoryTracker.release(.layoutBoxTree, bytes: estimatedBoxBytes)
        MemoryTracker.release(.fragmentTree, bytes: estimatedFragmentBytes)
        if displayListBytes > 0 {
            MemoryTracker.release(.displayList, bytes: displayListBytes)
        }
    }

    private static func countFragments(_ fragments: [Fragment]) -> Int {
        var count = 0
        for fragment in fragments {
            switch fragment {
            case .text, .fill, .image: count += 1
            case .group(let children): count += countFragments(children)
            }
        }
        return count
    }
}
