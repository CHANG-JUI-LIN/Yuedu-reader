import Foundation

/// Discovery 7b-1 (maintainer, 2026-10-13): where else the reader can read a work, known
/// without a request — the books their own sources already listed of it (what the home's
/// categories fetched, `ForYouCandidateStore`) and 青空文庫's catalog. 作品詳情 lists them among
/// its versions (`ShelfProvider.versions(of:aozora:)`).
///
/// A book is the work's when its title folds to the same `WorkMatchKey` and both name a
/// compatible author (the design's confidence B, `Technotes/UnifiedLibrary-2026-10-08-design.md`
/// §7). A work that names no author (none, or 「未知作者」) is matched by title when the books of
/// that title agree on an author (`WorkMatchKey.agreedAuthor`); only the agreeing ones are
/// offered.
enum WorkOffers {
    /// The tapped work's books among `books`, one per source (its first), each as its source's
    /// own version; a source not in `sources`, or turned off, offers nothing.
    ///
    /// - Parameter kind: the books' kind; the work's own unless given. Its other form (a
    ///   book's audiobook, an audiobook's book) is matched the same way, title and author.
    static func books(of work: WorkDetailRoute, in books: [OnlineBook], sources: [UUID: BookSource],
                      kind: ContentKind? = nil) -> [WorkDetailRoute] {
        var memo = Memo()
        return self.books(of: work, in: books, sources: sources, kind: kind, memo: &memo)
    }

    /// What `books(of:…)` made of the books it was given, for a caller that asks about a
    /// growing list of them again and again: 作品詳情's source search asks on every publication
    /// of its results, twice (the work's versions, its other form). One memo serves one work.
    ///
    /// Without it each call folded every book's title and made every matching book's version
    /// again — its kind from its source's stored variables, its intro through
    /// `LegadoHTMLFormatter` — for books the call before had already read: 39.8 s of main-thread
    /// CPU for 150 publications of 1800 books (simulator, `SearchSubscriberScalingTests`).
    struct Memo {
        /// Whether a title is the work's, by the title as written.
        fileprivate var titles: [String: Bool] = [:]
        /// A book's version by the book's id, with the intro and cover it was made from: a
        /// search result's book keeps its id (its origin's) while those two can still change,
        /// as an origin without them shows its result's.
        fileprivate var versions: [UUID: (intro: String, cover: String, route: WorkDetailRoute?)] = [:]

        /// Whether a book's authors are the work's: as a version's, and as its other form's.
        fileprivate var versionAuthors: [[String]: Bool] = [:]
        fileprivate var otherFormAuthors: [[String]: Bool] = [:]

        init() {}
    }

    /// `books(of:in:sources:kind:)`, remembering in `memo` what it read of each book.
    static func books(of work: WorkDetailRoute, in books: [OnlineBook], sources: [UUID: BookSource],
                      kind: ContentKind? = nil, memo: inout Memo) -> [WorkDetailRoute] {
        guard let key = Key(work.summary.title, authors: work.summary.authors) else { return [] }
        let isOtherForm = kind.map { $0 != work.record.contentKind } ?? false
        var offered = Set<UUID>()
        var offers: [WorkDetailRoute] = []
        var matched: [(witness: String, authors: [String])] = []
        for book in books where !offered.contains(book.sourceId) {
            // The title first: folding costs ICU transforms (7a-5), and most books differ there.
            guard let source = sources[book.sourceId], source.enabled else { continue }
            let titleMatches = memo.titles[book.name] ?? key.matchesTitle(book.name)
            memo.titles[book.name] = titleMatches
            guard titleMatches else { continue }
            let route: WorkDetailRoute?
            if let made = memo.versions[book.id], made.intro == book.intro, made.cover == book.coverUrl {
                route = made.route
            } else {
                route = WorkDetailRoute(.onlineBook(book, source: source))
                memo.versions[book.id] = (book.intro, book.coverUrl, route)
            }
            guard let route, route.record.contentKind == kind ?? work.record.contentKind else { continue }
            // A version may write its author longer or shorter. The work in its other form
            // is another book: the same author by name, and only of a work that names one
            // (maintainer, 2026-11-14: stricter).
            let authors = route.record.authors
            let authorMatches: Bool
            if isOtherForm {
                authorMatches = memo.otherFormAuthors[authors] ?? WorkMatchKey.authorsSame(work.summary.authors, authors)
                memo.otherFormAuthors[authors] = authorMatches
            } else {
                authorMatches = memo.versionAuthors[authors] ?? key.matchesAuthors(authors)
                memo.versionAuthors[authors] = authorMatches
            }
            guard authorMatches else { continue }
            offered.insert(book.sourceId)
            // The tapped book itself, met again, is not a witness to its own author.
            guard route.record.key != work.record.key else { continue }
            matched.append((book.sourceId.uuidString, route.record.authors))
            offers.append(route)
        }
        // Each was matched by name already; the versions of a work with no author are those
        // that agree on one.
        return isOtherForm ? offers : key.agreeing(offers, authors: matched)
    }

    /// 青空文庫's works of the tapped work's title and author.
    static func aozora(of work: WorkDetailRoute, in index: AozoraCatalogIndex) -> [WorkDetailRoute] {
        guard work.record.key.instance.type != .aozora, work.record.contentKind == .text,
              let key = Key(work.summary.title, authors: work.summary.authors) else { return [] }
        let found = index.search(work.summary.title).compactMap { found in
            let route = WorkDetailRoute(.aozora(found, index: index))
            return route.flatMap { key.matchesTitle($0.summary.title) && key.matchesAuthors($0.summary.authors) ? $0 : nil }
        }
        // One catalog: its books are one place's word.
        return key.agreeing(found, authors: found.map { ("aozora", $0.summary.authors) })
    }

    /// The tapped work's books among what the saved libraries and the modules found under its
    /// title (換源, maintainer 2026-10-26), matched as its offers are; each place witnesses the
    /// author of its own books.
    static func found(of work: WorkDetailRoute, in found: [WorkDetailRoute]) -> [WorkDetailRoute] {
        guard let key = Key(work.summary.title, authors: work.summary.authors) else { return [] }
        let matched = found.filter { route in
            route.record.key != work.record.key && route.record.contentKind == work.record.contentKind
                && key.matchesTitle(route.summary.title) && key.matchesAuthors(route.summary.authors)
        }
        return key.agreeing(matched, authors: matched.map { ($0.record.key.instance.id, $0.summary.authors) })
    }

    /// A work's title and authors, folded once.
    private struct Key {
        let title: String
        let authors: [String]

        /// Nil without a title: such a work matches nothing. With no author (none, or only
        /// 「未知作者」), the title's books are matched when they agree on an author (`agreeing`).
        init?(_ title: String, authors: [String]) {
            self.title = WorkMatchKey.title(title)
            self.authors = WorkMatchKey.knownAuthors(authors).map(WorkMatchKey.author).filter { !$0.isEmpty }
            guard !self.title.isEmpty else { return nil }
        }

        func matchesTitle(_ title: String) -> Bool {
            WorkMatchKey.title(title) == self.title
        }

        /// A work with no author takes any book here; `agreeing` decides on them together.
        func matchesAuthors(_ authors: [String]) -> Bool {
            self.authors.isEmpty || WorkMatchKey.authorKeysCompatible(self.authors, authors.map(WorkMatchKey.author))
        }

        /// The books matched that are this work's: all of them with an author, each already
        /// compared; without one, those naming the author they agree on.
        func agreeing(_ offers: [WorkDetailRoute], authors matched: [(witness: String, authors: [String])]) -> [WorkDetailRoute] {
            guard authors.isEmpty, !offers.isEmpty else { return offers }
            guard let agreed = WorkMatchKey.agreedAuthor(matched) else { return [] }
            return agreed.agreeing.map { offers[$0] }
        }
    }
}
