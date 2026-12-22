import Foundation
import CoreGraphics
import Testing
import WebKit
@testable import yuedu_app

@Suite("WebFetcher persisted cookies", .serialized)
struct WebFetcherPersistedCookieTests {

    @Test("native request restores a cookie from CookieStore persistence")
    func nativeRequestRestoresPersistedCookie() async throws {
        PersistedCookieURLProtocol.reset()
        let host = "persisted-cookie-\(UUID().uuidString).example.com"
        let url = try #require(URL(string: "https://\(host)/chapter"))
        CookieStore.shared.set(url: url.absoluteString, cookie: "admin_session=session-token")
        defer { CookieStore.shared.remove(url: url.absoluteString) }

        // Model a cold native HTTP stack: the cookie remains in CookieStore's
        // on-disk snapshot but is absent from HTTPCookieStorage.
        for cookie in HTTPCookieStorage.shared.cookies(for: url) ?? [] {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PersistedCookieURLProtocol.self]
        let fetcher = WebFetcher(session: URLSession(configuration: configuration))

        _ = try await fetcher.fetchHTML(
            url: url,
            method: "GET",
            body: nil,
            headers: [:],
            baseURL: "https://\(host)"
        )

        #expect(PersistedCookieURLProtocol.cookieHeader?.contains("admin_session=session-token") == true)
    }

    /// After a cold launch the browser has forgotten the session cookie but still holds a parent
    /// domain's lasting one, which must not stand in for the whole login.
    @Test("a parent domain's browser cookie joins the saved login instead of replacing it",
          .timeLimit(.minutes(1)), arguments: [true, false])
    func browserCookieJoinsSavedLogin(inLoginHeader: Bool) async throws {
        PersistedCookieURLProtocol.reset()
        let site = "joined-\(UUID().uuidString.lowercased()).com"
        let url = try #require(URL(string: "https://www.\(site)/chapter"))
        let language = try #require(HTTPCookie(properties: [
            .name: "lang", .value: "zh", .domain: ".\(site)", .path: "/",
            .expires: Date(timeIntervalSinceNow: 3600),
        ]))
        let jar = await WKWebsiteDataStore.default().httpCookieStore
        await jar.setCookie(language)
        while await WebViewCookieMirror.shared.cookies(for: url).isEmpty { await Task.yield() }
        if !inLoginHeader { CookieStore.shared.set(url: url.absoluteString, cookie: "sid=mine; lang=old") }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PersistedCookieURLProtocol.self]
        let fetcher = WebFetcher(session: URLSession(configuration: configuration))
        _ = try await fetcher.fetchHTML(
            url: url, method: "GET", body: nil,
            headers: inLoginHeader ? ["Cookie": "sid=mine; lang=old"] : [:],
            baseURL: "https://www.\(site)"
        )

        let sent = Set((PersistedCookieURLProtocol.cookieHeader ?? "").components(separatedBy: "; "))
        #expect(sent == ["sid=mine", "lang=zh"])
        await jar.deleteCookie(language)
        CookieStore.shared.remove(url: url.absoluteString)
    }

    /// The repair of FB-312 cuts an oversized login header down but leaves the cookie store alone,
    /// and a page load copies the store into the browser: the copies must not come back from there.
    @Test("copies too large for any server do not join the request", .timeLimit(.minutes(1)))
    func oversizedCopiesStayOut() async throws {
        PersistedCookieURLProtocol.reset()
        let site = "copies-\(UUID().uuidString.lowercased()).com"
        let url = try #require(URL(string: "https://www.\(site)/chapter"))
        CookieStore.shared.set(url: url.absoluteString, cookie: "sid=mine; " + (0..<20).map {
            "bank\($0)=" + String(repeating: "x", count: 1000)
        }.joined(separator: "; "))
        let copies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        try #require(copies.count == 21)
        let jar = await WKWebsiteDataStore.default().httpCookieStore
        for copy in copies { await jar.setCookie(copy) }
        let language = try #require(HTTPCookie(properties: [
            .name: "lang", .value: "zh", .domain: ".\(site)", .path: "/",
            .expires: Date(timeIntervalSinceNow: 3600),
        ]))
        await jar.setCookie(language)
        while await !WebViewCookieMirror.shared.cookies(for: url).contains(where: { $0.name == "lang" }) {
            await Task.yield()
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PersistedCookieURLProtocol.self]
        _ = try await WebFetcher(session: URLSession(configuration: configuration)).fetchHTML(
            url: url, method: "GET", body: nil, headers: ["Cookie": "sid=mine"],
            baseURL: "https://www.\(site)"
        )

        let sent = PersistedCookieURLProtocol.cookieHeader ?? ""
        #expect(sent.utf8.count < 100, "sent \(sent.utf8.count) bytes")
        #expect(Set(sent.components(separatedBy: "; ")) == ["sid=mine", "lang=zh"])
        for copy in copies { await jar.deleteCookie(copy) }
        await jar.deleteCookie(language)
        CookieStore.shared.remove(url: url.absoluteString)
    }
}

private final class PersistedCookieURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedCookieHeader: String?

    static var cookieHeader: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedCookieHeader
    }

    static func reset() {
        lock.lock()
        storedCookieHeader = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.storedCookieHeader = request.value(forHTTPHeaderField: "Cookie")
        Self.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/html; charset=utf-8"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("<html></html>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
