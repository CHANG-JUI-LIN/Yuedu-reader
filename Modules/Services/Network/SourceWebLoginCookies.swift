import Foundation
import WebKit

extension HTTPCookie {
    /// Whether a browser sends this cookie with a request for `url` (RFC 6265 §5.4): the domain,
    /// the path, `Secure` and the expiry all have to allow it. A domain without a leading dot is
    /// a host-only cookie's, and matches that host alone.
    func isSent(to url: URL, at now: Date = Date()) -> Bool {
        guard covers(host: url.host ?? "") else { return false }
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

    /// Whether `host` is one the cookie's domain names.
    func covers(host: String) -> Bool {
        let host = host.lowercased()
        let domain = self.domain.lowercased()
        guard !host.isEmpty else { return false }
        return domain.hasPrefix(".") ? host == domain.dropFirst() || host.hasSuffix(domain) : host == domain
    }

    /// Whether a jar holds this cookie and `other` in one place, the later replacing the earlier.
    func replaces(_ other: HTTPCookie) -> Bool {
        name == other.name && path == other.path && domain.lowercased() == other.domain.lowercased()
    }
}

extension [HTTPCookie] {
    /// The cookies to send with one request. More than any server accepts are cut down to those
    /// sites set themselves: the copies `CookieStore` wrote are what 3.0.3's web logins filled
    /// with other sites' cookies (FB-312), and `repair` leaves the ones it cannot prove foreign,
    /// as another source may read its session there. Can be deleted together with `repair`.
    func fittingOneRequest() -> [HTTPCookie] {
        let bytes = reduce(0) { $0 + $1.name.utf8.count + $1.value.utf8.count + 3 }
        guard bytes > SourceWebLoginCookies.largestUsableHeader else { return self }
        return filter { !SourceWebLoginCookies.isStoreCopy($0) }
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

        /// The pages whose cookies a login of `pages` counts. One that ended on another host of
        /// the same site (`www.` sent a phone to `m.`) counts that page too, as Legado does; one
        /// that ended on another site does not, or the cookies of a sign-in provider would go to
        /// the source.
        func pages(_ pages: [URL], landedOn: URL?) -> [URL] {
            guard let landedOn, let landedHost = landedOn.host?.lowercased(),
                  let site = site(of: landedHost),
                  pages.contains(where: {
                      $0.host.map { SourceWebLoginCookies.host($0.lowercased(), isWithin: site) } ?? false
                  })
            else { return pages }
            return pages + [landedOn]
        }

        /// The cookies sent to `page`, one per name, the most specific first.
        func cookies(for page: URL) -> [HTTPCookie] {
            SourceWebLoginCookies.firstOfEachName(cookies.filter { $0.isSent(to: page) }.fittingOneRequest().sorted {
                ($0.path.count, $0.domain.count) > ($1.path.count, $1.domain.count)
            })
        }

        /// Who holds each pair, by the cookies sites set themselves. A copy `CookieStore` wrote
        /// cannot testify: it may be one source's own cookie, saved under another's host.
        fileprivate func originals() -> [Pair: [HTTPCookie]] {
            Dictionary(
                grouping: cookies.filter { !SourceWebLoginCookies.isStoreCopy($0) }, by: { Pair($0) }
            )
        }

        /// Whether the browser holds this pair for other sites than those of `hosts`, and only so.
        /// Two sites hold a short value (`lang=zh`, `login=1`) by chance, so it proves nothing.
        fileprivate func isForeign(
            _ pair: Pair, to hosts: [String], _ originals: [Pair: [HTTPCookie]]
        ) -> Bool {
            guard pair.value.utf8.count >= 16, let holders = originals[pair] else { return false }
            return holders.allSatisfy { cookie in
                guard let site = site(of: SourceWebLoginCookies.bareDomain(cookie)) else { return false }
                return !hosts.contains { SourceWebLoginCookies.host($0, isWithin: site) }
            }
        }
    }

    /// Saves the login's cookies into `CookieStore`, `HTTPCookieStorage` and the source's login
    /// header. `landedOn` is the page the browser shows; `userAgent` the identity it signed in as.
    static func save(_ jar: Jar, for login: SourceWebLogin, landedOn: URL?, userAgent: String?) {
        // Each keeps its own domain there, so URLSession sends it only where it belongs.
        CookieStore.keep(jar.cookies)

        // By page, not one string for all: `CookieStore` files a string under the page's host,
        // where every source on that host reads it.
        let byPage = jar.pages(login.cookiePages, landedOn: landedOn).map { page in
            (url: page.absoluteString, cookies: jar.cookies(for: page))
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
        if await repair(savedLogins(bookSources: bookSources, ttsSources: ttsSources), in: .default()) {
            UserDefaults.standard.set(true, forKey: repairedKey)
        }
    }

    /// The sources whose web login could have been opened: a book source without a `loginUrl`
    /// shows no login entry, so its saved header is its own script's.
    static func savedLogins(bookSources: [BookSource], ttsSources: [ImportedTTSSource]) -> [SourceWebLogin] {
        bookSources
            .filter { !$0.loginUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .compactMap(SourceWebLogin.init(bookSource:))
            + ttsSources.compactMap(SourceWebLogin.init(ttsSource:))
    }

    /// A longer Cookie header is one no common server accepts by default: nginx, Apache and
    /// Tomcat stop at 8 KB, Node and IIS at 16. Between the two the session may be working.
    fileprivate static let largestUsableHeader = 16_384

    /// Takes other sites' cookies out of what web logins saved while they stored the whole jar
    /// (3.0.3 and earlier). They were saved in the login header and, through `CookieStore`, as
    /// host-only cookies of the login page's own host — which reach the in-app browser again.
    ///
    /// A pair of 16 characters or more that the browser still holds for another site, and that
    /// the login header and the store agree on, is removed from both. A pair it no longer knows may
    /// be the source's own session, which the browser forgets at quit, so it stays and nobody is
    /// signed out — unless the header is still too large for any server: then it signs nobody in,
    /// and it keeps only the names the browser holds for the source. The store is left as it is
    /// then: other sources on the host read it, and a request with a header of its own does not.
    ///
    /// Returns false when the browser has no cookies to judge by. Can be deleted once no one
    /// updates from 3.0.3 or earlier.
    static func repair(_ logins: [SourceWebLogin], in store: WKWebsiteDataStore) async -> Bool {
        let jar = await Jar.read(from: store)
        guard !jar.cookies.isEmpty else { return false }
        let originals = jar.originals()
        // Sources can share a login host; each is judged by what the host held before the repair.
        var storedByHost: [String: [String: String]] = [:]

        for login in logins {
            // The bug wrote the header and the store together, and of a name the header repeats
            // the store has one value. A name without its stored value in the header, like a
            // source without a header, holds what the source's own script put there.
            let saved = pairs(in: LoginManager.shared.getLoginHeaders(sourceUrl: login.storageKey)["Cookie"])
            guard !saved.isEmpty, let host = login.url.host?.lowercased() else { continue }
            let stored = storedByHost[host] ?? CookieStore.shared.persistedCookies(host: host)
            storedByHost[host] = stored

            let fromLogin = Set(saved.filter { stored[$0.name] == $0.value }.map(\.name))

            let hosts = login.cookiePages.compactMap { $0.host?.lowercased() }
            let foreign = Set(saved.filter {
                fromLogin.contains($0.name) && jar.isForeign($0, to: hosts, originals)
            })
            var kept = saved.filter { !foreign.contains($0) }
            if header(kept).utf8.count > largestUsableHeader {
                let own = Set(login.cookiePages.flatMap { page in
                    jar.cookies.filter { !isStoreCopy($0) && $0.isSent(to: page) }.map(\.name)
                })
                kept = kept.filter { !fromLogin.contains($0.name) || own.contains($0.name) }
            }
            guard kept.count < saved.count else { continue }

            // Scripts run meanwhile: each step takes `removed` out of what is there by then.
            let removed = Set(saved).subtracting(kept)
            LoginManager.shared.updateLoginHeaders(sourceUrl: login.storageKey) { headers in
                let left = pairs(in: headers["Cookie"]).filter { !removed.contains($0) }
                headers["Cookie"] = left.isEmpty ? nil : header(left)
            }
            CookieStore.shared.removeCopies(host: host) { foreign.contains(Pair(name: $0, value: $1)) }
            // Read again: a page may have renewed one since the repair began.
            for cookie in await store.httpCookieStore.allCookies()
            where isStoreCopy(cookie) && cookie.domain.lowercased() == host && foreign.contains(Pair(cookie)) {
                await store.httpCookieStore.deleteCookie(cookie)
            }
            AppLogger.parse("⟐ web login: other sites' cookies removed", context: [
                "source": login.name, "removed": saved.count - kept.count, "kept": kept.count,
                "headerBytes": header(kept).utf8.count,
            ])
        }
        return true
    }

    /// The shape `CookieStore` gives a cookie it writes: host-only, session, path `/`, no flags.
    static func isStoreCopy(_ cookie: HTTPCookie) -> Bool {
        !cookie.domain.hasPrefix(".") && cookie.path == "/" && cookie.expiresDate == nil
            && !cookie.isSecure && !cookie.isHTTPOnly
    }

    // MARK: - Helpers

    fileprivate struct Pair: Hashable, Sendable {
        let name: String
        let value: String

        init(name: String, value: String) { (self.name, self.value) = (name, value) }
        init(_ cookie: HTTPCookie) { self.init(name: cookie.name, value: cookie.value) }
    }

    /// `host` is `site` or one of its subdomains.
    fileprivate static func host(_ host: String, isWithin site: String) -> Bool {
        host == site || host.hasSuffix("." + site)
    }

    fileprivate static func bareDomain(_ cookie: HTTPCookie) -> String {
        let domain = cookie.domain.lowercased()
        return domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
    }

    fileprivate static func firstOfEachName(_ cookies: [HTTPCookie]) -> [HTTPCookie] {
        var names: Set<String> = []
        return cookies.filter { names.insert($0.name).inserted }
    }

    private static func header(_ cookies: [HTTPCookie]) -> String {
        cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    private static func header(_ pairs: [Pair]) -> String {
        pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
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
