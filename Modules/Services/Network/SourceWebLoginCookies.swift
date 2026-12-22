import Foundation
import WebKit

extension HTTPCookie {
    /// Whether a browser sends this cookie with a request for `url` (RFC 6265 §5.4): the domain,
    /// the path, `Secure` and the expiry all have to allow it. A domain without a leading dot is
    /// a host-only cookie's, and matches that host alone.
    func isSent(to url: URL, at now: Date = Date()) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let domain = self.domain.lowercased()
        guard domain.hasPrefix(".")
            ? host == domain.dropFirst() || host.hasSuffix(domain)
            : host == domain
        else { return false }
        if let expiresDate, expiresDate <= now { return false }
        if isSecure, url.scheme?.lowercased() != "https" { return false }

        let cookiePath = path.isEmpty ? "/" : path
        // `URL.path` drops a trailing slash, which `Path=/login/` needs.
        let encoded = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? ""
        let requestPath = encoded.isEmpty ? "/" : encoded
        guard requestPath.hasPrefix(cookiePath) else { return false }
        return cookiePath.hasSuffix("/")
            || requestPath.count == cookiePath.count
            || requestPath.dropFirst(cookiePath.count).hasPrefix("/")
    }
}

/// What a web login leaves behind for its source: the cookies of the in-app browser that belong
/// to it, saved where its requests read them.
///
/// Legado (legado-E, MD3 and Sigma agree) files `CookieManager.getCookie(url)` of the page the
/// login shows under the source's key: the cookies a browser would send to that page, never the
/// whole jar. `WKHTTPCookieStore` only hands out the whole jar, so the choice is made here.
enum SourceWebLoginCookies {
    /// The in-app browser's cookies, and the sites WebKit files its data under.
    struct Jar: Sendable {
        var cookies: [HTTPCookie]
        /// Registrable domains (`example.com`, `example.co.uk`), from WebKit's own data records:
        /// iOS offers no public suffix list, and a site cannot be told from a host without one.
        var sites: [String] = []

        @MainActor
        static func read(from store: WKWebsiteDataStore) async -> Jar {
            let cookies = await store.httpCookieStore.allCookies()
            let records = await store.dataRecords(ofTypes: [WKWebsiteDataTypeCookies])
            return Jar(cookies: cookies, sites: records.map { $0.displayName.lowercased() })
        }

        func site(of host: String) -> String? {
            sites.first { SourceWebLoginCookies.host(host, isWithin: $0) }
        }

        /// The cookies sent to `page`, one per name, the most specific first. A login that ended
        /// on another host of the same site (`www.` sent a phone to `m.`) counts that page's too,
        /// as Legado does; one that ended on another site does not, or the cookies of a sign-in
        /// provider would go to the source.
        func cookies(for page: URL, landedOn: URL?) -> [HTTPCookie] {
            var pages = [page]
            if let landedOn, let landedHost = landedOn.host?.lowercased(),
               let pageHost = page.host?.lowercased(), let site = site(of: landedHost),
               SourceWebLoginCookies.host(pageHost, isWithin: site) {
                pages.append(landedOn)
            }
            return SourceWebLoginCookies.firstOfEachName(pages.flatMap { url in
                cookies.filter { $0.isSent(to: url) }.sorted {
                    ($0.path.count, $0.domain.count) > ($1.path.count, $1.domain.count)
                }
            })
        }
    }

    /// Saves the login's cookies into `CookieStore`, `HTTPCookieStorage` and the source's login
    /// header. `landedOn` is the page the browser shows; `userAgent` the identity it signed in as.
    static func save(_ jar: Jar, for login: SourceWebLogin, landedOn: URL?, userAgent: String?) {
        // Each keeps its own domain there, so URLSession sends it only where it belongs.
        jar.cookies.forEach { HTTPCookieStorage.shared.setCookie($0) }

        // By page, not one string for all: `CookieStore` files a string under the page's host.
        let byPage = login.cookiePages.map { page in
            (url: page.absoluteString, cookies: jar.cookies(for: page, landedOn: landedOn))
        }
        let own = firstOfEachName(byPage.flatMap(\.cookies))
        guard !own.isEmpty else { return }
        CookieStore.shared.set(byPage.map { (url: $0.url, cookie: header($0.cookies)) })

        // Read by `applyLoginHeaders` when the rule engine builds a request, and merged into every
        // TTS synthesis request by `CustomHTTPProvider.buildJSRequestOrThrow`.
        var headers = LoginManager.shared.getLoginHeaders(sourceUrl: login.storageKey)
        headers["Cookie"] = header(own)
        if let userAgent, !userAgent.isEmpty { headers["User-Agent"] = userAgent }
        LoginManager.shared.storeLoginHeaders(sourceUrl: login.storageKey, headers: headers)
    }

    // MARK: - Logins saved before FB-312

    private static let repairedKey = "yd_source_web_login_cookies_repaired_v1"

    /// Runs `repair` once per install, over every source with a web login.
    static func repairOnce(bookSources: [BookSource], ttsSources: [ImportedTTSSource]) async {
        guard !UserDefaults.standard.bool(forKey: repairedKey) else { return }
        let logins = bookSources.compactMap(SourceWebLogin.init(bookSource:))
            + ttsSources.compactMap(SourceWebLogin.init(ttsSource:))
        if await repair(logins, in: .default()) {
            UserDefaults.standard.set(true, forKey: repairedKey)
        }
    }

    /// Takes other sites' cookies out of what web logins saved while they stored the whole jar
    /// (3.0.3 and earlier). They were saved in the login header and, through `CookieStore`, as
    /// host-only cookies of the login page's own host — which reach the in-app browser again, so
    /// a new login alone would collect them as the source's.
    ///
    /// Only a pair the browser still holds for another site is removed. Anything else stays, the
    /// source's own expired-from-the-browser session included: nobody is signed out by this.
    /// Returns false when the browser has no cookies to judge by. Can be deleted once no one
    /// updates from 3.0.3 or earlier.
    @MainActor
    static func repair(_ logins: [SourceWebLogin], in store: WKWebsiteDataStore) async -> Bool {
        let jar = await Jar.read(from: store)
        guard !jar.cookies.isEmpty else { return false }
        // A copy cannot testify: it may be this source's own cookie, saved under another's host.
        let originals = Dictionary(
            grouping: jar.cookies.filter { !isStoreCopy($0) }, by: { Pair($0) }
        )
        // Sources can share a login host; each is judged by what the host held before the repair.
        var storedByHost: [String: [String: String]] = [:]

        for login in logins {
            guard let host = login.url.host?.lowercased() else { continue }
            let stored = storedByHost[host] ?? CookieStore.shared.persistedCookies(host: host)
            storedByHost[host] = stored
            guard !stored.isEmpty else { continue }
            let hosts = login.cookiePages.compactMap { $0.host?.lowercased() }

            func isForeign(_ pair: Pair) -> Bool {
                guard let holders = originals[pair] else { return false }
                return holders.allSatisfy { cookie in
                    guard let site = jar.site(of: bareDomain(cookie)) else { return false }
                    return !hosts.contains { Self.host($0, isWithin: site) }
                }
            }

            let leaked = Set(stored.map { Pair(name: $0.key, value: $0.value) }.filter(isForeign))
            if !leaked.isEmpty {
                CookieStore.shared.removeCopies(host: host) { leaked.contains(Pair(name: $0, value: $1)) }
                for cookie in jar.cookies
                where isStoreCopy(cookie) && cookie.domain.lowercased() == host && leaked.contains(Pair(cookie)) {
                    await store.httpCookieStore.deleteCookie(cookie)
                }
            }

            var headers = LoginManager.shared.getLoginHeaders(sourceUrl: login.storageKey)
            let saved = pairs(in: headers["Cookie"])
            // The web login wrote the header and the store together: a name the store never had
            // is one the source's own script put in the header.
            let kept = saved.filter { !(stored[$0.name] != nil && isForeign($0)) }
            if kept.count < saved.count {
                headers["Cookie"] = kept.isEmpty
                    ? nil : kept.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                LoginManager.shared.storeLoginHeaders(sourceUrl: login.storageKey, headers: headers)
            }
            if !leaked.isEmpty || kept.count < saved.count {
                AppLogger.parse("⟐ web login: other sites' cookies removed", context: [
                    "source": login.name, "stored": leaked.count,
                    "header": saved.count - kept.count, "kept": kept.count,
                ])
            }
        }
        return true
    }

    /// The shape `CookieStore` gives a cookie it writes: host-only, session, path `/`, no flags.
    static func isStoreCopy(_ cookie: HTTPCookie) -> Bool {
        !cookie.domain.hasPrefix(".") && cookie.path == "/" && cookie.expiresDate == nil
            && !cookie.isSecure && !cookie.isHTTPOnly
    }

    // MARK: - Helpers

    private struct Pair: Hashable {
        let name: String
        let value: String

        init(name: String, value: String) { (self.name, self.value) = (name, value) }
        init(_ cookie: HTTPCookie) { self.init(name: cookie.name, value: cookie.value) }
    }

    /// `host` is `site` or one of its subdomains.
    private static func host(_ host: String, isWithin site: String) -> Bool {
        host == site || host.hasSuffix("." + site)
    }

    private static func bareDomain(_ cookie: HTTPCookie) -> String {
        let domain = cookie.domain.lowercased()
        return domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
    }

    private static func firstOfEachName(_ cookies: [HTTPCookie]) -> [HTTPCookie] {
        var names: Set<String> = []
        return cookies.filter { names.insert($0.name).inserted }
    }

    private static func header(_ cookies: [HTTPCookie]) -> String {
        cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    private static func pairs(in header: String?) -> [Pair] {
        (header ?? "").components(separatedBy: ";").compactMap { segment in
            let parts = segment.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            return Pair(name: name, value: parts[1].trimmingCharacters(in: .whitespaces))
        }
    }
}
