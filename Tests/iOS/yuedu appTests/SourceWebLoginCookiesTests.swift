import Foundation
import Testing
import WebKit
@testable import yuedu_app

/// Feedback #312: opening a source's login page joined every cookie of the in-app browser, all
/// sites', into that source's Cookie header. The site answered 400 to the oversized header and the
/// source's 發現 page came back empty; the other sites' sessions went to its host as well.
@Suite("A web login saves only its source's cookies", .serialized)
@MainActor
struct SourceWebLoginCookiesTests {
    /// Hosts of one test, so no saved state is shared with another.
    private let site = "s\(UUID().uuidString.prefix(8).lowercased()).com"

    private func cookie(
        _ name: String, _ value: String, domain: String, path: String = "/",
        secure: Bool = false, expires: Date? = Date(timeIntervalSinceNow: 86_400)
    ) throws -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path,
        ]
        if secure { properties[.secure] = "TRUE" }
        if let expires { properties[.expires] = expires }
        return try #require(HTTPCookie(properties: properties))
    }

    private func login(_ page: String, source: String) throws -> SourceWebLogin {
        SourceWebLogin(name: "源", url: try #require(URL(string: page)), storageKey: source)
    }

    private func pairs(_ header: String?) -> Set<String> {
        Set((header ?? "").components(separatedBy: "; ").filter { !$0.isEmpty })
    }

    private func savedHeader(_ login: SourceWebLogin) -> Set<String> {
        pairs(LoginManager.shared.getLoginHeaders(sourceUrl: login.storageKey)["Cookie"])
    }

    private func forget(_ login: SourceWebLogin) {
        LoginManager.shared.clearLogin(sourceUrl: login.storageKey)
        CookieStore.shared.remove(url: login.url.absoluteString)
        for cookie in HTTPCookieStorage.shared.cookies ?? [] where cookie.domain.contains(site) {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    @Test("other sites' cookies reach neither the login header nor the cookie store")
    func otherSitesAreLeftOut() throws {
        let login = try login("https://www.\(site)/login", source: "https://www.\(site)")
        defer { forget(login) }
        let jar = SourceWebLoginCookies.Jar(cookies: [
            try cookie("sid", "host", domain: "www.\(site)"),
            try cookie("uid", "parent", domain: ".\(site)"),
            try cookie("bank", "secret", domain: ".other-\(site)"),
            try cookie("prefix", "x", domain: "evil-www.\(site)"),
            try cookie("suffix", "x", domain: "www.\(site).evil.net"),
            try cookie("sibling", "x", domain: "m.\(site)"),
            try cookie("hostonly", "x", domain: site),
        ])

        SourceWebLoginCookies.save(jar, for: login, landedOn: login.url, userAgent: "UA")

        #expect(savedHeader(login) == ["sid=host", "uid=parent"])
        #expect(LoginManager.shared.getLoginHeaders(sourceUrl: login.storageKey)["User-Agent"] == "UA")
        let stored = pairs(CookieStore.shared.get(url: login.url.absoluteString))
        #expect(stored.isSuperset(of: ["sid=host", "uid=parent"]))
        #expect(!stored.contains("bank=secret"))
        #expect(!stored.contains("suffix=x"))
    }

    @Test("a voice source's login is held to the same cookies")
    func voiceSourceLogin() throws {
        let login = try login("https://bot.\(site)/", source: "tts-\(UUID().uuidString)")
        defer { forget(login) }
        let jar = SourceWebLoginCookies.Jar(cookies: [
            try cookie("token", "mine", domain: ".\(site)"),
            try cookie("bank", "secret", domain: ".other-\(site)"),
        ])

        SourceWebLoginCookies.save(jar, for: login, landedOn: login.url, userAgent: nil)

        #expect(savedHeader(login) == ["token=mine"])
    }

    // MARK: - Which cookies belong to a page

    @Test("path, Secure and expiry decide too")
    func matching() throws {
        let page = try #require(URL(string: "https://www.\(site)/login/form"))
        #expect(try cookie("a", "1", domain: "www.\(site)", path: "/login").isSent(to: page))
        #expect(try cookie("a", "1", domain: "www.\(site)", path: "/login/").isSent(to: page))
        #expect(try !cookie("a", "1", domain: "www.\(site)", path: "/log").isSent(to: page))
        #expect(try !cookie("a", "1", domain: "www.\(site)", path: "/other").isSent(to: page))
        #expect(try !cookie("a", "1", domain: "www.\(site)", expires: .distantPast).isSent(to: page))
        #expect(try cookie("a", "1", domain: "www.\(site)", expires: nil).isSent(to: page))
        let secure = try cookie("a", "1", domain: ".\(site)", secure: true)
        #expect(secure.isSent(to: page))
        #expect(!secure.isSent(to: try #require(URL(string: "http://www.\(site)/"))))
        let slash = try #require(URL(string: "https://www.\(site)/login/"))
        #expect(try cookie("a", "1", domain: "www.\(site)", path: "/login/").isSent(to: slash))
        #expect(try cookie("a", "1", domain: ".\(site)").isSent(to: try #require(URL(string: "https://\(site)"))))
    }

    /// The browser mirror asks this for every source request; it used to compare substrings.
    @Test("a parent domain's cookie reaches its hosts, another host's does not")
    func hostsOfOneSite() throws {
        let apex = try #require(URL(string: "https://\(site)/"))
        let mobile = try #require(URL(string: "https://m.\(site)/"))
        #expect(try cookie("a", "1", domain: ".\(site)").isSent(to: mobile))
        #expect(try !cookie("a", "1", domain: site).isSent(to: mobile))
        #expect(try !cookie("a", "1", domain: "www.\(site)").isSent(to: apex))
        #expect(try !cookie("a", "1", domain: "evil-\(site)").isSent(to: apex))
        #expect(try !cookie("a", "1", domain: ".\(site).evil.net").isSent(to: apex))
    }

    /// Through a real WebKit store, whose data records name the site.
    @Test("a login that ends on another host counts only when it is the same site")
    func landingPage() async throws {
        let login = try login("https://www.\(site)/login", source: "https://www.\(site)")
        defer { forget(login) }
        let store = WKWebsiteDataStore.nonPersistent()
        for cookie in [
            try cookie("mobile", "1", domain: "m.\(site)"),
            try cookie("google", "secret", domain: "accounts.provider-\(site)"),
        ] { await store.httpCookieStore.setCookie(cookie) }
        let jar = await SourceWebLoginCookies.Jar.read(from: store)
        #expect(jar.sites.contains(site))

        SourceWebLoginCookies.save(
            jar, for: login, landedOn: URL(string: "https://accounts.provider-\(site)/"), userAgent: nil)
        #expect(savedHeader(login).isEmpty)

        SourceWebLoginCookies.save(
            jar, for: login, landedOn: URL(string: "https://m.\(site)/home"), userAgent: nil)
        #expect(savedHeader(login) == ["mobile=1"])
    }

    @Test("a source on another site than its login page gets both, neither filed under the other")
    func loginOnAnotherSite() throws {
        let login = try login("https://passport.\(site)/", source: "https://api.second-\(site)")
        defer { forget(login) }
        SourceWebLoginCookies.save(.init(cookies: [
            try cookie("sso", "1", domain: "passport.\(site)"),
            try cookie("api", "2", domain: "api.second-\(site)"),
        ]), for: login, landedOn: login.url, userAgent: nil)

        #expect(savedHeader(login) == ["sso=1", "api=2"])
        #expect(CookieStore.shared.persistedCookies(host: "passport.\(site)") == ["sso": "1"])
        #expect(CookieStore.shared.persistedCookies(host: "api.second-\(site)") == ["api": "2"])
        CookieStore.shared.remove(url: login.storageKey)
    }

    // MARK: - Logins saved before the fix

    @Test("a header saved with every site's cookies keeps only what may be the source's")
    func repairsSavedLogin() async throws {
        let login = try login("https://www.\(site)/login", source: "https://www.\(site)")
        defer { forget(login) }
        let store = WKWebsiteDataStore.nonPersistent()
        // As 3.0.3 left it: `bank` belongs to another site and was copied under this host, in the
        // browser too. `gone` is the source's session cookie, which the browser forgot at quit.
        for cookie in [
            try cookie("sid", "mine", domain: ".\(site)"),
            try cookie("bank", "secret", domain: ".other-\(site)"),
            try cookie("bank", "secret", domain: "www.\(site)", expires: nil),
        ] { await store.httpCookieStore.setCookie(cookie) }
        let whole = "sid=mine; bank=secret; gone=session"
        CookieStore.shared.set(url: login.url.absoluteString, cookie: whole)
        LoginManager.shared.storeLoginHeaders(
            sourceUrl: login.storageKey, headers: ["Cookie": whole, "User-Agent": "UA"])

        #expect(await SourceWebLoginCookies.repair([login], in: store))

        #expect(savedHeader(login) == ["sid=mine", "gone=session"])
        #expect(LoginManager.shared.getLoginHeaders(sourceUrl: login.storageKey)["User-Agent"] == "UA")
        #expect(CookieStore.shared.persistedCookies(host: "www.\(site)") == ["sid": "mine", "gone": "session"])
        #expect(!pairs(CookieStore.shared.get(url: login.url.absoluteString)).contains("bank=secret"))
        let left = await store.httpCookieStore.allCookies().filter { $0.name == "bank" }.map(\.domain)
        #expect(left == [".other-\(site)"])
    }

    @Test("a cookie the source's own script put in the header is not touched")
    func repairLeavesScriptHeader() async throws {
        let login = try login("https://www.\(site)/login", source: "https://www.\(site)")
        defer { forget(login) }
        let store = WKWebsiteDataStore.nonPersistent()
        await store.httpCookieStore.setCookie(try cookie("partner", "1", domain: ".other-\(site)"))
        CookieStore.shared.set(url: login.url.absoluteString, cookie: "sid=mine")
        LoginManager.shared.storeLoginHeaders(sourceUrl: login.storageKey, headers: ["Cookie": "partner=1"])

        #expect(await SourceWebLoginCookies.repair([login], in: store))

        #expect(savedHeader(login) == ["partner=1"])
    }

    @Test("with no cookies in the browser nothing is judged, and the repair is not done")
    func repairWaitsForCookies() async throws {
        let login = try login("https://www.\(site)/login", source: "https://www.\(site)")
        #expect(await SourceWebLoginCookies.repair([login], in: .nonPersistent()) == false)
    }

    /// The other sites' cookies have since expired or changed value, so nothing proves whose they
    /// are. A header still too large for a server signs nobody in, so they go.
    @Test("a header still too large keeps only the cookies the browser holds for the source")
    func repairShrinksOversizedHeader() async throws {
        let login = try login("https://www.\(site)/login", source: "https://www.\(site)")
        defer { forget(login) }
        let store = WKWebsiteDataStore.nonPersistent()
        await store.httpCookieStore.setCookie(try cookie("sid", "mine", domain: ".\(site)"))
        await store.httpCookieStore.setCookie(try cookie("bank0", "rotated", domain: ".other-\(site)"))
        let whole = "sid=mine; " + (0..<10).map { "bank\($0)=" + String(repeating: "x", count: 1000) }
            .joined(separator: "; ")
        CookieStore.shared.set(url: login.url.absoluteString, cookie: whole)
        LoginManager.shared.storeLoginHeaders(sourceUrl: login.storageKey, headers: ["Cookie": whole])

        #expect(await SourceWebLoginCookies.repair([login], in: store))

        #expect(savedHeader(login) == ["sid=mine"])
        #expect(CookieStore.shared.persistedCookies(host: "www.\(site)") == ["sid": "mine"])
        #expect(pairs(CookieStore.shared.get(url: login.url.absoluteString)) == ["sid=mine"])
    }

    /// `cookie.setCookie(hostB, cookie.getCookie(hostA))` in a source that never used a web login.
    @Test("a cookie a script copied from another site stays in the store")
    func repairLeavesScriptCopies() async throws {
        let login = try login("https://www.\(site)/login", source: "https://www.\(site)")
        defer { forget(login) }
        let store = WKWebsiteDataStore.nonPersistent()
        await store.httpCookieStore.setCookie(try cookie("token", "1", domain: ".other-\(site)"))
        CookieStore.shared.set(url: login.url.absoluteString, cookie: "token=1")

        #expect(await SourceWebLoginCookies.repair([login], in: store))

        #expect(CookieStore.shared.persistedCookies(host: "www.\(site)") == ["token": "1"])
    }

    @Test("a new login does not collect a copy of another site's cookie")
    func newLoginSkipsLeakedCopy() async throws {
        let login = try login("https://www.\(site)/login", source: "https://www.\(site)")
        defer { forget(login) }
        let store = WKWebsiteDataStore.nonPersistent()
        for cookie in [
            try cookie("sid", "mine", domain: "www.\(site)", expires: nil),
            try cookie("bank", "secret", domain: ".other-\(site)"),
            try cookie("bank", "secret", domain: "www.\(site)", expires: nil),
        ] { await store.httpCookieStore.setCookie(cookie) }

        SourceWebLoginCookies.save(
            await .read(from: store), for: login, landedOn: login.url, userAgent: nil)

        #expect(savedHeader(login) == ["sid=mine"])
    }

    // MARK: - The login screen itself

    /// What 完成 runs: the page's cookies out of the app's own WebKit store, then the dismissal.
    @Test("done saves the page's cookies from the browser and then completes", .timeLimit(.minutes(1)))
    func doneThroughTheBrowser() async throws {
        let name = "sid_\(site.prefix(9))"
        let server = try LoopbackPageServer { _ in
            .answer(status: 200, headers: [
                "Content-Type": "text/html", "Set-Cookie": "\(name)=mine; Path=/",
            ], body: Data("<p>in</p>".utf8))
        }
        let base = try await server.start()
        defer { server.stop() }
        let login = try login(base.absoluteString, source: base.absoluteString)
        let jar = WKWebsiteDataStore.default().httpCookieStore
        let foreign = try cookie("bank_\(site.prefix(9))", "secret", domain: ".other-\(site)")
        await jar.setCookie(foreign)
        defer { forget(login) }

        let coordinator = SourceLoginWebViewRepresentable.Coordinator(login: login)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        // `didFinish` saves too: its notification is the page having loaded.
        let saved = NotificationCenter.default.notifications(named: .bookSourceLoginInfoDidChange)
            .compactMap { $0.userInfo?["sourceURL"] as? String }
        webView.load(URLRequest(url: login.url))
        for await source in saved where source == login.storageKey { break }
        LoginManager.shared.clearLogin(sourceUrl: login.storageKey)

        await withCheckedContinuation { done in
            coordinator.syncCookies(from: webView) { done.resume() }
        }

        let header = savedHeader(login)
        #expect(header.contains("\(name)=mine"))
        #expect(!header.contains { $0.hasPrefix("bank_") })
        await jar.deleteCookie(foreign)
        for cookie in await jar.allCookies() where cookie.name == name { await jar.deleteCookie(cookie) }
    }
}
