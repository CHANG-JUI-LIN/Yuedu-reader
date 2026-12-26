import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import WebKit

// MARK: - Rich introduction (`<usehtml>` / `<useweb>`)

/// Renders a `<usehtml>` fragment or a `<useweb>` page with WebKit, so its CSS applies
/// in full — legado-E shows `<useweb>` in a WebView and MD3 both modes. The view
/// reports its content height and never scrolls itself; the detail page scrolls.
///
/// A fragment's `<button>名稱@onclick:腳本</button>` and `url,{"click":…}` images run
/// their scripts through `onAction`, as legado-E and MD3 do on `<usehtml>` only: a
/// `<useweb>` page is shown as written.
struct BookIntroWebView: PlatformViewRepresentable {
    enum Mode {
        case fragment
        case page
    }

    let markup: String
    let mode: Mode
    let baseURL: URL?
    @Binding var layout: BookIntroLayout
    /// Runs a button's or image's script; nil leaves them inert.
    var onAction: ((BookIntroAction) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator(layout: $layout) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: Coordinator.heightMessage)
        configuration.userContentController.add(context.coordinator, name: Coordinator.actionMessage)
        for script in [Coordinator.heightScript, Coordinator.actionScript] {
            configuration.userContentController.addUserScript(WKUserScript(
                source: script,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            ))
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.drawsClearBackground()
        #if os(iOS)
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onAction = onAction
        let document = documentHTML(traits: webView.platformTraits, coordinator: context.coordinator)
        guard context.coordinator.loadedDocument != document else { return }
        context.coordinator.loadedDocument = document
        webView.loadHTMLString(document, baseURL: baseURL)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        for name in [Coordinator.heightMessage, Coordinator.actionMessage] {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: name)
        }
    }

    /// A `<usehtml>` fragment inherits the page's text style, as MD3 wraps it; a
    /// `<useweb>` page that brings its own document is loaded as written.
    private func documentHTML(traits: PlatformTraits, coordinator: Coordinator) -> String {
        if mode == .page, markup.range(of: "<html", options: .caseInsensitive) != nil {
            return markup
        }
        let body = mode == .fragment ? coordinator.interactiveFragment(for: markup).html : markup
        let resolvedTraits = traits.with(colorScheme == .dark ? .dark : .light)
        let textColor = DSUIColor.textPrimary.resolvedColor(with: resolvedTraits).cssHex
        // The accent of the page around it, from the environment in the web view's traits —
        // why there is no `DSUIColor.accent`.
        let accent = PlatformColor(DSColor.accent).resolvedColor(with: resolvedTraits)
        let linkColor = accent.cssHex
        // The buttons are filled with `linkColor`, so their text answers that colour.
        let buttonTextColor = (DSColor.prefersDarkText(onAccent: accent.rgb) ? PlatformColor.black : PlatformColor.white).cssHex
        #if canImport(UIKit)
        let fontSize = PlatformFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).pointSize
        #else
        let fontSize = PlatformFont.preferredFont(forTextStyle: .body).pointSize
        #endif
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <style>
        html,body{margin:0;padding:0;background:transparent;}
        body{color:\(textColor);font:-apple-system-subheadline;font-size:\(fontSize)px;
        line-height:1.5;word-wrap:break-word;-webkit-text-size-adjust:none;}
        a{color:\(linkColor);} img{max-width:100%;height:auto;}
        .\(BookIntroInteractiveFragment.buttonClass){-webkit-appearance:none;appearance:none;border:0;
        border-radius:8px;margin:4px 8px 4px 0;padding:4px 10px;background:\(linkColor);
        color:\(buttonTextColor);font:inherit;font-size:0.9em;font-weight:600;}
        [\(BookIntroInteractiveFragment.actionAttribute)]{cursor:pointer;}
        </style></head><body>\(body)</body></html>
        """
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        static let heightMessage = "yueduIntroHeight"
        /// Reports the document's height and its lines of text (`BookIntroLayout`) now and
        /// whenever layout changes them (images arriving, fonts loading). Lines are read only
        /// as deep as `BookIntroLayout.reportedLineDepth`: the intro collapses well above it.
        static let heightScript = """
        (function(){
          function lines(){
            var found = [], seen = {}, root = document.body || document.documentElement;
            var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), range = document.createRange();
            var y = window.scrollY, node;
            while ((node = walker.nextNode())) {
              if (!/\\S/.test(node.nodeValue)) { continue; }
              range.selectNodeContents(node);
              var rects = range.getClientRects();
              for (var i = 0; i < rects.length; i++) {
                var top = rects[i].top + y, bottom = rects[i].bottom + y;
                if (rects[i].width <= 0 || bottom <= top || top > \(Int(BookIntroLayout.reportedLineDepth))) { continue; }
                var key = top.toFixed(1) + ':' + bottom.toFixed(1);
                if (!seen[key]) { seen[key] = true; found.push([top, bottom]); }
              }
            }
            return found;
          }
          function post(){ window.webkit.messageHandlers.\(heightMessage).postMessage({
            height: Math.ceil(document.documentElement.scrollHeight), lines: lines() }); }
          new ResizeObserver(post).observe(document.documentElement);
          window.addEventListener('load', post); post();
        })();
        """

        static let actionMessage = "yueduIntroAction"
        /// Sends the index of the button or image the reader tapped.
        static let actionScript = """
        (function(){
          var attribute = '\(BookIntroInteractiveFragment.actionAttribute)';
          document.addEventListener('click', function(event){
            var element = event.target.closest('[' + attribute + ']');
            if (!element) { return; }
            event.preventDefault();
            window.webkit.messageHandlers.\(actionMessage).postMessage(element.getAttribute(attribute));
          }, true);
        })();
        """

        @Binding var layout: BookIntroLayout
        var loadedDocument: String?
        var onAction: ((BookIntroAction) -> Void)?
        /// Parsed once per intro rather than on every update.
        private var parsedMarkup: String?
        private var parsedFragment = BookIntroInteractiveFragment(html: "", actions: [])

        func interactiveFragment(for markup: String) -> BookIntroInteractiveFragment {
            if parsedMarkup != markup {
                parsedMarkup = markup
                parsedFragment = BookIntroInteractiveFragment(fragment: markup)
            }
            return parsedFragment
        }

        init(layout: Binding<BookIntroLayout>) {
            _layout = layout
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            switch message.name {
            case Self.heightMessage:
                guard let reported = BookIntroLayout(messageBody: message.body) else {
                    AppLogger.parse("⟐ intro layout message unreadable", context: [
                        "body": String(describing: message.body).prefix(200).description
                    ])
                    return
                }
                guard reported.height > 0, reported != layout else { return }
                layout = reported
            case Self.actionMessage:
                guard let index = (message.body as? String).flatMap({ Int($0) }),
                      parsedFragment.actions.indices.contains(index) else { return }
                onAction?(parsedFragment.actions[index])
            default:
                break
            }
        }

        /// Accepts the server's certificate, as Legado's WebViews do (`ServerTrustPolicy`).
        func webView(
            _ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge
        ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            ServerTrustPolicy.answer(challenge)
        }

        /// The intro's own document loads in place; a link the reader taps opens in
        /// the system browser rather than replacing the intro.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard navigationAction.navigationType == .linkActivated,
                  let url = navigationAction.request.url else {
                return .allow
            }
            PlatformApp.open(url)
            return .cancel
        }
    }
}

/// A rich intro's document as laid out: its height, and its lines of text, so it collapses
/// between two lines rather than through one. A fixed height cut through the second line
/// wherever the source's own CSS set lines apart from ours (#57).
struct BookIntroLayout: Equatable {
    /// How far down the script reads lines; the collapsed intro, four lines at the largest
    /// accessibility size, ends well above it.
    static let reportedLineDepth: CGFloat = 1000

    var height: CGFloat = 0
    /// Each run of text on a line, the top and bottom of its box, in points from the top.
    var lines: [ClosedRange<CGFloat>] = []

    init(height: CGFloat = 0, lines: [ClosedRange<CGFloat>] = []) {
        self.height = height
        self.lines = lines
    }

    /// What the script posts: `{height, lines: [[top, bottom], …]}`.
    init?(messageBody: Any) {
        guard let body = messageBody as? [String: Any],
              let height = body["height"] as? NSNumber,
              let lines = body["lines"] as? [[NSNumber]] else { return nil }
        self.height = CGFloat(truncating: height)
        self.lines = lines.compactMap { pair in
            guard pair.count == 2 else { return nil }
            let top = CGFloat(truncating: pair[0]), bottom = CGFloat(truncating: pair[1])
            return top < bottom ? top...bottom : nil
        }
    }

    /// The tallest height up to `limit` that cuts no line of text: `limit` itself where it
    /// falls between lines (or through a picture), else the bottom of the last line above it.
    /// A first line taller than `limit` on its own is shown whole.
    func collapsedHeight(limit: CGFloat) -> CGFloat {
        guard height > limit else { return height }
        // Half a point either way: a line's box ends on fractions of a point.
        func cutsALine(_ y: CGFloat) -> Bool {
            lines.contains { $0.lowerBound < y - 0.5 && $0.upperBound > y + 0.5 }
        }
        let cuts = [limit] + lines.map(\.upperBound).filter { $0 <= limit }
        if let cut = cuts.filter({ $0 > 0 && !cutsALine($0) }).max() {
            return cut
        }
        return lines.filter { $0.contains(limit) }.map(\.upperBound).min() ?? limit
    }
}

private extension PlatformColor {
    var rgb: CoverTint.RGB {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return CoverTint.RGB(red: red, green: green, blue: blue)
    }

    var cssHex: String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(
            format: "rgba(%d,%d,%d,%.3f)",
            Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()), alpha
        )
    }
}

// MARK: - Running intro scripts

/// One tap on a 簡介 button or image, with the book and source its script runs against.
struct BookIntroActionRequest: Identifiable, Equatable {
    let id = UUID()
    let action: BookIntroAction
    let source: BookSource
    let book: ReaderHTMLUtilities.LegadoSourceActionContext.BookSnapshot
    let runtimeVariables: [String: String]

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension View {
    /// Runs the 簡介 script in `request` and shows what it asks for: toasts, a page it
    /// builds, its error, and — for `java.refreshBookInfo()` — the detail page's reload.
    func bookIntroActions(
        _ request: Binding<BookIntroActionRequest?>,
        onRefresh: @escaping () async -> Void
    ) -> some View {
        modifier(BookIntroActionHost(request: request, onRefresh: onRefresh))
    }
}

private struct BookIntroActionHost: ViewModifier {
    @Binding var request: BookIntroActionRequest?
    let onRefresh: () async -> Void

    @State private var page: ReaderHTMLUtilities.ReviewTarget?
    @State private var failure: Failure?

    struct Failure: Identifiable {
        let id = UUID()
        let name: String
        let message: String
    }

    func body(content: Content) -> some View {
        content
            .task(id: request?.id) {
                guard let request else { return }
                let outcome = await LegadoReviewActionRunner.shared.runIntroAction(
                    request.action,
                    book: request.book,
                    runtimeVariables: request.runtimeVariables,
                    source: request.source,
                    presentToast: { BookSourceFormLoginView.presentToastAlert(message: $0) }
                )
                if let message = outcome.errorMessage {
                    failure = Failure(name: request.action.displayName, message: message)
                }
                if let target = outcome.page {
                    // A script that toasts and then opens its page (光遇聚合's 书籍讨论)
                    // would otherwise ask for the sheet while the toast holds the presenter.
                    BookSourceFormLoginView.dismissToastAlert { page = target }
                }
                if outcome.refreshesBook {
                    await onRefresh()
                }
                self.request = nil
            }
            .sheet(item: $page) { target in
                LegadoReviewBrowserView(target: target) { _ in page = nil }
                    .presentationDetents([.medium, .large])
            }
            .alert(
                localized("來源配置腳本錯誤"),
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                presenting: failure
            ) { _ in
                Button(localized("好"), role: .cancel) {}
            } message: { failure in
                Text(verbatim: "\(failure.name)\n\(failure.message)")
            }
    }
}
