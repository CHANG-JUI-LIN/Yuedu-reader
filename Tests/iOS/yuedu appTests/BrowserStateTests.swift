import Testing
import WebKit
@testable import yuedu_app

/// The root view makes the browser's state at launch, whether or not the browser is ever
/// opened, so its web view waits for the first page: making a `WKWebView` starts a
/// WebContent process on the main thread (Crashlytics d489216c, a 0.53 s launch hang).
@MainActor
@Suite("Browser state")
struct BrowserStateTests {
    @Test("a new browser has no web view and reads as having no page")
    func newBrowserHasNoWebView() {
        let browser = BrowserState()
        #expect(browser.webView == nil)
        #expect(!browser.hasPage)
        #expect(!browser.isLoading)
        #expect(!browser.canGoBack)
        #expect(!browser.canGoForward)
        #expect(browser.currentURL.isEmpty)
        #expect(browser.pageTitle.isEmpty)
    }

    @Test("going back, forward or reloading before any page makes no web view")
    func navigationBeforeAnyPageMakesNoWebView() {
        let browser = BrowserState()
        browser.goBack()
        browser.goForward()
        browser.reload()
        browser.stopLoading()
        #expect(browser.webView == nil)
    }

    @Test("the first page makes the web view, and later pages reuse it")
    func firstLoadMakesTheWebViewOnce() throws {
        let browser = BrowserState()
        browser.load("https://browser-state.test/a")
        let webView = try #require(browser.webView)
        #expect(webView.navigationDelegate === browser)
        #expect(webView.customUserAgent == SourceWebIdentity.phoneUserAgent)
        browser.load("https://browser-state.test/b")
        #expect(browser.webView === webView)
    }

    @Test("電腦版網頁 chosen before the first page applies to it")
    func desktopChosenBeforeFirstPage() throws {
        let browser = BrowserState()
        browser.setDesktopSite(true)
        #expect(browser.webView == nil)
        browser.load("https://browser-state.test/")
        let webView = try #require(browser.webView)
        #expect((webView.customUserAgent ?? "").isEmpty)
    }
}
