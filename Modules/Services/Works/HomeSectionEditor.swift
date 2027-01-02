import Combine
import Foundation

/// Unified library 5d-5: one section's form, for 新增欄目 and for a section already on the home
/// (design §13.3, Rex's 「設定資料來源」; Phase 5 plan, decision 23).
///
/// - 新增欄目 keeps its section here until 新增: a form left with 取消 changes nothing. Its
///   section has no binding until 選擇內容來源 gives it one.
/// - A section already on the home keeps its changes here until 儲存, which writes it in its
///   place (`save`): one left with 取消 stays as it was (FB-292; until then every change was
///   written at once, and a source picked by mistake could not be taken back). 刪除 asks by itself
///   and is done at once.
/// - 大圖卡片's photos are picked into a folder of the form's own and go to the home's with the
///   section, so 取消 leaves those too.
/// - The preview is a home of its own (`preview`) with the one section, so it loads one real
///   page of it as the home would, without touching the home's rows.
@MainActor
final class HomeSectionEditor: ObservableObject {
    /// The section as the form shows it.
    struct Draft: Equatable {
        var id: UUID
        var layout: HomeSectionLayout
        /// Empty reads the binding's own.
        var title: String
        /// Empty reads the binding's own, if it has one.
        var subtitle: String
        var binding: HomeSectionBinding?
        var isEnabled: Bool
        var parameters: [String: String]

        var section: HomeSection? {
            binding.map {
                HomeSection(id: id, layout: layout, title: title, subtitle: subtitle, binding: $0, isEnabled: isEnabled,
                            parameters: parameters)
            }
        }
    }

    @Published private(set) var draft: Draft
    /// 新增欄目's form, not yet on the home.
    let isNew: Bool
    let preview: HomeModel
    private let store: HomePageStore
    private let aggregation: AggregationSettingsStore
    /// The section as the form opened on it.
    private let original: Draft
    /// 顯示在最新 as the form changed it, written on 新增 or 儲存.
    @Published private var pendingLatest: [SourceInstanceKey: Bool] = [:]
    /// The section's card photos as the form shows them, in `cardPhotosFolder`.
    let cardPhotos: HomeListCardPhotos
    private let cardPhotosFolder: URL
    /// The photos the form opened on.
    private let originalPhotos: [HomeListCardPhotoID: PlatformImage]
    @Published private var hasPhotoChanges = false

    /// 新增欄目: `layout` chosen first (Rex's order, decision 23).
    convenience init(newSectionIn store: HomePageStore? = nil, layout: HomeSectionLayout,
                     aggregation: AggregationSettingsStore? = nil, preview: HomeModel) {
        self.init(draft: Draft(id: UUID(), layout: layout, title: "", subtitle: "", binding: nil, isEnabled: true,
                               parameters: [:]),
                  isNew: true, store: store ?? .shared, aggregation: aggregation ?? .shared, preview: preview)
    }

    convenience init(section: HomeSection, store: HomePageStore? = nil, aggregation: AggregationSettingsStore? = nil,
                     preview: HomeModel) {
        self.init(draft: Draft(id: section.id, layout: section.layout, title: section.title, subtitle: section.subtitle,
                               binding: section.binding, isEnabled: section.isEnabled, parameters: section.parameters),
                  isNew: false, store: store ?? .shared, aggregation: aggregation ?? .shared, preview: preview)
    }

    private init(draft: Draft, isNew: Bool, store: HomePageStore, aggregation: AggregationSettingsStore,
                 preview: HomeModel) {
        self.draft = draft
        original = draft
        self.isNew = isNew
        self.store = store
        self.aggregation = aggregation
        self.preview = preview
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("HomeSectionEditor-\(UUID().uuidString)", isDirectory: true)
        let photos = HomeListCardPhotos(directory: folder, pixelSize: store.cardPhotos.pixelSize)
        store.cardPhotos.copyPhotos(to: photos) { $0.belongs(toSection: draft.id) }
        photos.loadIfNeeded()
        let originalPhotos = photos.images
        cardPhotosFolder = folder
        cardPhotos = photos
        self.originalPhotos = originalPhotos
        photos.$images.map { $0 != originalPhotos }.removeDuplicates().assign(to: &$hasPhotoChanges)
    }

    deinit {
        do {
            try FileManager.default.removeItem(at: cardPhotosFolder)
        } catch CocoaError.fileNoSuchFile {
            // The section had no photos.
        } catch {
            AppLogger.cache("⟐ a section form's photos could not be removed", error: error,
                            context: ["folder": cardPhotosFolder.lastPathComponent])
        }
    }

    /// The form holds something 儲存 would write: undone by hand, it holds nothing.
    var hasChanges: Bool {
        draft != original || hasPhotoChanges || !changedLatest.isEmpty
    }

    /// What the preview draws: the section, shown, whatever 在首頁顯示 says.
    var previewPage: HomePage? {
        guard var section = draft.section else { return nil }
        section.isEnabled = true
        return HomePage(sections: [section])
    }

    // MARK: Changing

    func setLayout(_ layout: HomeSectionLayout) {
        change { $0.layout = layout }
    }

    func setTitle(_ title: String) {
        change { $0.title = title }
    }

    func setSubtitle(_ subtitle: String) {
        change { $0.subtitle = subtitle }
    }

    func setEnabled(_ isEnabled: Bool) {
        change { $0.isEnabled = isEnabled }
    }

    /// 選擇內容來源's choice, with the parameters that go with it; those of the binding it
    /// replaces go.
    /// - Parameter itemTitle: the choice's name, for a binding that cannot name itself (a
    ///   feed): it becomes the title (design §13.3: 「預設帶入子項目名稱」). A binding that names
    ///   itself leaves the title empty, to follow it. Either way the title the section had goes,
    ///   the reader's too: it named what the section showed before (maintainer, 2026-11-24,
    ///   FB-252: a row changed to 青空文庫's 新上架作品 kept the title of the Gutenberg list it was).
    func choose(_ binding: HomeSectionBinding, parameters: [String: String] = [:], itemTitle: String = "") {
        let ownName = HomeSection(layout: draft.layout, binding: binding).displayTitle(sourceName: "")
        change {
            $0.binding = binding
            $0.parameters = parameters
            $0.title = ownName.isEmpty ? itemTitle : ""
            // What is lists alone is drawn only by the layouts of lists (`HomeLayoutStyle.choices`).
            if !HomeLayoutStyle.choices(for: binding).contains($0.layout.style) { $0.layout = .collection }
        }
    }

    /// A module list's parameter (Phase 6f), by its name; nil goes back to the module's default.
    func setParameter(_ name: String, to value: String?) {
        change { $0.parameters[name] = value }
    }

    // MARK: 最新's categories

    /// The categories picked for 最新, one per book source (design §13.3: a book source's 最新 is
    /// the discover category the reader picks for it), by source URL.
    var latestCategories: [ExploreCategoryReference] {
        guard let section = draft.section, section.binding == .latest else { return [] }
        let prefix = HomeSection.latestCategoryKey(sourceURL: "")
        return section.parameters.keys.filter { $0.hasPrefix(prefix) }.sorted()
            .compactMap { section.latestCategory(forSourceURL: String($0.dropFirst(prefix.count))) }
    }

    /// Picks the category that stands for a book source in 最新, with the discover filter values
    /// it was picked under; nil takes the source out of it.
    func setLatestCategory(_ reference: ExploreCategoryReference?, filterValues: [String: String] = [:],
                           forSourceURL sourceURL: String) {
        guard var section = draft.section, section.binding == .latest else { return }
        section.setLatestCategory(reference, forSourceURL: sourceURL)
        if reference != nil { section.setFilterValues(filterValues, forSourceURL: sourceURL) }
        change { $0.parameters = section.parameters }
    }

    /// The discover filter values the section's category of `sourceURL` was picked under
    /// (`HomeSection.filtersKey`).
    func filterValues(forSourceURL sourceURL: String) -> [String: String] {
        HomeSection.filterValues(in: draft.parameters, sourceURL: sourceURL)
    }

    // MARK: A section of lists

    /// The cards the section draws in a layout of lists (`HomeSection.listCards`), in this order.
    var listCards: [HomeListCard] {
        draft.section?.listCards ?? []
    }

    var canAddCard: Bool {
        listCards.count < HomeSection.listCardLimit
    }

    /// 加入清單: `cards` after the ones there, each once, up to `HomeSection.listCardLimit`.
    /// The place of the first of them among the cards, there already or added, so the form can
    /// open its page; nil when none of them is among the cards (the section is full).
    @discardableResult
    func addCards(_ cards: [HomeListCard]) -> Int? {
        var kept = listCards
        // Once by its list, whatever the card there is named: the photo is the list's.
        for card in cards.flatMap(\.expanded) where kept.count < HomeSection.listCardLimit && !kept.contains(where: card.showsSameList) {
            kept.append(card)
        }
        setCards(kept)
        return cards.first?.expanded.first.flatMap { added in listCards.firstIndex(where: added.showsSameList) }
    }

    /// The last card stays: without it the section would show nothing.
    func removeCard(at index: Int) {
        var cards = listCards
        guard cards.count > 1, cards.indices.contains(index) else { return }
        cards.remove(at: index)
        setCards(cards)
    }

    /// Moves cards as `List.onMove` reports it.
    func moveCards(fromOffsets source: IndexSet, toOffset destination: Int) {
        var cards = listCards
        guard source.allSatisfy(cards.indices.contains), (0...cards.count).contains(destination) else { return }
        let moving = source.sorted().map { cards[$0] }
        let insertion = destination - source.filter { $0 < destination }.count
        for offset in source.sorted(by: >) { cards.remove(at: offset) }
        cards.insert(contentsOf: moving, at: insertion)
        setCards(cards)
    }

    /// A card's own parameter (趨勢's 地區, maintainer 2026-10-27); nil goes back to its list's default.
    func setCardParameter(at index: Int, _ name: String, to value: String?) {
        var cards = listCards
        guard cards.indices.contains(index) else { return }
        cards[index].parameters[name] = value
        moveCardPhoto(from: listCards[index], to: cards[index])
        setCards(cards)
    }

    /// A card's own name (maintainer, 2026-11-15: 「大圖卡片的分類也要可以更改名字」), in place of
    /// its list's; empty goes back to the list's. A list with no name of its own (a feed) keeps
    /// the one it has rather than none. The photo is the list's, so it stays.
    func setCardTitle(at index: Int, to title: String) {
        var cards = listCards
        guard cards.indices.contains(index) else { return }
        // As it is typed: trimmed at every key, the field lost the space between two words. Only
        // a name of nothing but spaces is none.
        let isBlank = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !isBlank || cards[index].binding.namesItsList else { return }
        cards[index].title = isBlank ? "" : title
        setCards(cards)
    }

    /// A card's list picked again: a category under other filters.
    func replaceCard(at index: Int, with card: HomeListCard) {
        var cards = listCards
        guard cards.indices.contains(index),
              !cards.enumerated().contains(where: { $0.offset != index && card.showsSameList(as: $0.element) }) else { return }
        cards[index] = card
        moveCardPhoto(from: listCards[index], to: card)
        setCards(cards)
    }

    /// The photo `card` has in this section (`HomeListCardPhotoID`).
    func photoID(of card: HomeListCard) -> HomeListCardPhotoID? {
        HomeListCardPhotoID(section: draft.id, binding: card.binding, parameters: card.parameters)
    }

    /// A card named anew keeps its photo. One removed loses it when the store next reads the
    /// home (`HomePageStore.init`).
    private func moveCardPhoto(from old: HomeListCard, to new: HomeListCard) {
        guard let from = photoID(of: old), let to = photoID(of: new) else { return }
        cardPhotos.movePhoto(from: from, to: to)
    }

    /// The cards written as the section (`HomeSection.settingCards`), and after them those the
    /// form does not show, kept as they were: a later build's lists, and any past the limit. One
    /// card of a list that cannot name itself titles the section as 選擇內容來源's choice does;
    /// more cards take that title back, so the section follows its source.
    private func setCards(_ cards: [HomeListCard]) {
        guard !cards.isEmpty else { return }
        var kept = cards
        if case .lists(let stored) = draft.binding {
            kept += stored.filter(\.isDrawable).flatMap(\.expanded).dropFirst(HomeSection.listCardLimit)
                + stored.filter { !$0.isDrawable }
        }
        // The title follows the cards while it is the one they give, read from the cards the
        // section has, so a section opened again follows them as the one just chosen does
        // (FB-252: a title kept only for the form's life was the reader's once the form closed).
        let followsChoice = draft.title.isEmpty || draft.title == Self.title(givenBy: listCards)
        let title = Self.title(givenBy: cards)
        // Titled first: a feed's one card is written as the section only when the section's
        // title is the card's name (`HomeSection.settingCards`).
        let base = HomeSection(id: draft.id, layout: draft.layout, title: followsChoice ? title : draft.title,
                               subtitle: draft.subtitle, binding: draft.binding ?? .lists([]), isEnabled: draft.isEnabled,
                               parameters: draft.parameters)
        let written = base.settingCards(kept)
        change {
            $0.binding = written.binding
            $0.parameters = written.parameters
            if followsChoice { $0.title = title }
        }
    }

    /// The title cards give the section: only a list with no name of its own titles it, and only
    /// alone; a name the reader gave a card is the card's, not the header's.
    private static func title(givenBy cards: [HomeListCard]) -> String {
        cards.count == 1 && !cards[0].binding.namesItsList ? cards[0].title : ""
    }

    // MARK: 最新's libraries

    /// 顯示在最新, set in 最新's form as Emby 4.10 sets a section's libraries (decision 36). It
    /// stays 聚合設定's one value (`AggregationSettingsStore.hiddenFromLatest`), which every 最新
    /// section shares; the form keeps the reader's choice until 新增 or 儲存.
    func isShownInLatest(_ key: SourceInstanceKey) -> Bool {
        pendingLatest[key] ?? aggregation.isShownInLatest(key)
    }

    func setShownInLatest(_ shown: Bool, for key: SourceInstanceKey) {
        pendingLatest[key] = shown
    }

    /// The choices that differ from 聚合設定, while the section is 最新: another binding's form
    /// shows none of them.
    private var changedLatest: [SourceInstanceKey: Bool] {
        guard draft.binding == .latest else { return [:] }
        return pendingLatest.filter { aggregation.isShownInLatest($0.key) != $0.value }
    }

    /// The libraries 最新 leaves out, with the form's choices: what the preview loads without.
    var hiddenFromLatest: Set<SourceInstanceKey> {
        var hidden = Set(aggregation.settings.hiddenFromLatest ?? [])
        for (key, shown) in pendingLatest {
            if shown { hidden.remove(key) } else { hidden.insert(key) }
        }
        return hidden
    }

    /// 新增: the section at the end of the selected 首頁配置, and, for 最新, its libraries' choices.
    /// False when it has no binding yet.
    @discardableResult
    func add() -> Bool {
        guard isNew, let section = draft.section else { return false }
        writePhotosAndLatest()
        store.edit { $0.appendSection(section) }
        return true
    }

    /// 儲存: the section written in its place, with its photos and, for 最新, its libraries' choices.
    func save() {
        guard !isNew, hasChanges, let section = draft.section else { return }
        writePhotosAndLatest()
        if draft != original { store.edit { $0.replaceSection(section) } }
    }

    private func writePhotosAndLatest() {
        store.cardPhotos.adoptPhotos(from: cardPhotos, changedFrom: originalPhotos)
        for (key, shown) in changedLatest.sorted(by: { $0.key.id < $1.key.id }) {
            aggregation.setShownInLatest(shown, for: key)
        }
    }

    func delete() {
        guard !isNew else { return }
        store.edit { $0.removeSection(draft.id) }
    }

    private func change(_ apply: (inout Draft) -> Void) {
        var changed = draft
        apply(&changed)
        guard changed != draft else { return }
        draft = changed
    }
}
