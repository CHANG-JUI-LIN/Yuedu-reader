import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// Precise reason the browser engine could not lay a chapter out, or (for
/// `readerTranslation`) why the chapter goes to the CoreText path.
/// Never a bare string — distinguishes capability, content and resource
/// causes so diagnostics can tell "unsupported" from "empty" from "failed".
enum BrowserChapterFailureReason: Equatable {
    case unsupportedSVG
    case unsupportedLayoutProperty(String)
    case imageOnlyDocument
    case emptyRenderableContent
    case resourceFailure(String)
    case layoutFailure(String)
    /// 整章翻譯 is on: translations are spliced into the chapter document, which only the
    /// CoreText path lays out.
    case readerTranslation
    /// Admission refused the chapter on a device with no engine to hand it to (the Mac,
    /// `RefusedChapterHandling.placeholderPage`).
    case noFallbackEngine

    var description: String {
        switch self {
        case .unsupportedSVG: return "unsupported-svg"
        case .unsupportedLayoutProperty(let p): return "unsupported-layout(\(p))"
        case .imageOnlyDocument: return "image-only-document"
        case .emptyRenderableContent: return "empty-renderable-content"
        case .resourceFailure(let r): return "resource-failure(\(r))"
        case .layoutFailure(let f): return "layout-failure(\(f))"
        case .readerTranslation: return "reader-translation"
        case .noFallbackEngine: return "no-fallback-engine"
        }
    }

    /// Content/capability-level reasons describe a chapter the browser engine
    /// *cannot render*; the rest are failures (resource or layout).
    /// Failure pages split accordingly (unsupported vs failed).
    var isUnsupportedKind: Bool {
        switch self {
        case .unsupportedSVG, .unsupportedLayoutProperty, .imageOnlyDocument, .emptyRenderableContent, .readerTranslation,
             .noFallbackEngine:
            return true
        case .resourceFailure, .layoutFailure:
            return false
        }
    }
}

/// A chapter's terminal failure page, published by the BROWSER engine itself
/// when the chapter cannot be shown: its HTML could not be read or parsed, its
/// layout threw, or — in `browserForced` mode only — it is unsupported or laid
/// out empty. It is a REAL page owned by the browser engine
/// (`effectiveEngine=browser`) — never a legacy fallback, and never a
/// placeholder that can re-trigger layout. The reader treats it as one page;
/// page turning past it proceeds to the next chapter.
struct BrowserChapterFailurePage: Equatable {
    let spineIndex: Int
    let reason: BrowserChapterFailureReason
    let unsupportedFeatures: [UnsupportedFeature]

    /// What the page says, and what VoiceOver reads after the chapter's title.
    var message: String {
        reason == .noFallbackEngine ? localized("Reader.ChapterNotOnMac") : localized("章節載入失敗")
    }
}

/// What becomes of a chapter the browser engine's admission refuses.
enum RefusedChapterHandling: Equatable {
    /// The engine behind lays it out: on iOS, the legacy CoreText engine.
    case fallbackEngine
    /// It stands on one page of its own, saying it cannot be shown here: a device with no
    /// engine behind (the Mac). Not forced mode, which lays the chapter out anyway.
    case placeholderPage

    static var platformDefault: RefusedChapterHandling {
        #if os(iOS)
        .fallbackEngine
        #else
        .placeholderPage
        #endif
    }
}

/// Explicit per-chapter lifecycle state for browser-engine chapters. The state
/// is the SOURCE OF TRUTH for "what is happening" — `pages.isEmpty` is never
/// used to mean "not laid out yet" vs "laid out but empty" vs "unsupported"
/// vs "failed". Terminal states (ready / diagnostic) must not re-ensure.
enum ChapterLayoutState: Equatable {
    case idle            // not started, no session, no pages
    case loading         // a session is creating/inducing the chapter
    case ready           // browserChapters[spine] has >= 1 page
    case unsupportedDiagnostic(BrowserChapterFailurePage)
    case failedDiagnostic(BrowserChapterFailurePage)

    var isTerminal: Bool {
        switch self {
        case .ready, .unsupportedDiagnostic, .failedDiagnostic: return true
        case .idle, .loading: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return "idle"
        case .loading: return "loading"
        case .ready: return "ready"
        case .unsupportedDiagnostic: return "unsupportedDiagnostic"
        case .failedDiagnostic: return "failedDiagnostic"
        }
    }

    var diagnosticPage: BrowserChapterFailurePage? {
        switch self {
        case .unsupportedDiagnostic(let page), .failedDiagnostic(let page): return page
        case .idle, .loading, .ready: return nil
        }
    }
}

/// Per-chapter engine choice with structured reasons (never book content).
///
/// A chapter the browser engine fails on stays `.browser` and shows its failure
/// page (`ChapterLayoutState.failedDiagnostic`); only admission (`legacyFallback`)
/// and 整章翻譯 (`legacyEngineFailure(.readerTranslation)`) hand one to the delegate.
enum ChapterEngineChoice {
    case browser
    case legacyFallback([UnsupportedFeature])
    case legacyEngineFailure(BrowserChapterFailureReason)

    var isBrowser: Bool {
        if case .browser = self { return true }
        return false
    }

    var debugLabel: String {
        switch self {
        case .browser: return "browser"
        case .legacyFallback(let reasons): return "legacy: capability \(reasons.map(\.description).joined(separator: ","))"
        case .legacyEngineFailure(let reason): return "legacy: engineFailure \(reason.description)"
        }
    }
}
