import SwiftUI
import UniformTypeIdentifiers

// MARK: - Edit Book Info Sheet

/// How 書籍資訊 is being shown. On iOS 17 the bookshelf pushes it so its image
/// pickers are first-level presentations — see `BookInfoEditPresentationPolicy`.
enum BookInfoEditPresentation {
    case sheet
    case push
}

struct EditBookSheet: View {
    let book: ReadingBook
    var presentation: BookInfoEditPresentation = .sheet
    /// Title, author, group and the reader's own description (`ReadingBook.customIntro`).
    let onSave: (String, String, String, String) -> Void

    @State private var titleInput: String
    @State private var introInput: String
    @State private var authorInput: String
    @State private var groupInput: String
    @State private var coverUrlInput: String
    @State private var isApplyingCover = false
    @State private var coverErrorMessage: String?
    /// Who gave the description and cover the filler filled in, when either is in effect
    /// (unified library 3a-2): the sheet offers to remove them. Read from the sidecar once.
    @State private var filledIntroOrigin: String?
    @State private var filledCoverOrigin: String?
    @Environment(\.presentationMode) var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @EnvironmentObject private var store: BookStore

    init(
        book: ReadingBook,
        presentation: BookInfoEditPresentation = .sheet,
        onSave: @escaping (String, String, String, String) -> Void
    ) {
        self.book = book
        self.presentation = presentation
        self.onSave = onSave
        _titleInput = State(initialValue: book.title)
        _authorInput = State(initialValue: book.author)
        _groupInput = State(initialValue: book.group)
        // Only the reader's own: empty, the page shows the book's or its source's.
        _introInput = State(initialValue: book.customIntro ?? "")
        // The remote address currently in effect: the user's own if they set one,
        // otherwise whatever the source gave us, so the field starts truthful.
        let customUrl = book.customCoverUrl == ReadingBook.localCustomCoverMarker
            ? nil
            : book.customCoverUrl
        _coverUrlInput = State(initialValue: customUrl ?? book.coverUrl ?? "")
    }

    /// The book as the store currently has it — `book` is the snapshot the sheet
    /// was opened with, and every cover action writes through the store.
    private var liveBook: ReadingBook {
        store.books.first { $0.id == book.id } ?? book
    }

    var body: some View {
        switch presentation {
        case .sheet:
            NavigationStack {
                editorContent
                    .toolbarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                dismiss.wrappedValue.dismiss()
                            } label: {
                                BarButtonLabel(localized("關閉"), systemImage: "xmark")
                            }
                            .accessibilityLabel(localized("關閉"))
                        }
                        saveToolbarItem
                    }
            }
        case .push:
            // Pushed from the shelf: the back button is the way out, so no 關閉.
            editorContent
                .toolbarTitleDisplayMode(.inline)
                .toolbar { saveToolbarItem }
        }
    }

    private var saveToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                onSave(titleInput, authorInput, groupInput, introInput)
                // Pushed, the presenter closes the page by clearing its item: on iOS 17.5
                // `dismiss()` from a page a group's page pushed does nothing.
                if presentation == .sheet { dismiss.wrappedValue.dismiss() }
            } label: {
                BarButtonLabel(localized("完成"), systemImage: "checkmark")
            }
            .accessibilityLabel(localized("完成"))
            .disabled(titleInput.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var editorContent: some View {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                Form {
                    coverSection

                    Section(header: Text(localized("基本資訊")).foregroundStyle(DSColor.textSecondary)) {
                        HStack {
                            Text(localized("書名"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            TextField(localized("書名"), text: $titleInput)
                                .multilineTextAlignment(.trailing)
                        }
                        HStack {
                            Text(localized("作者"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            TextField(localized("作者"), text: $authorInput)
                                .multilineTextAlignment(.trailing)
                        }
                        HStack {
                            Text(localized("分組"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            TextField(localized("未分組"), text: $groupInput)
                                .multilineTextAlignment(.trailing)
                        }
                        if !store.allGroups.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(store.allGroups, id: \.self) { g in
                                        Button(g) { groupInput = g }
                                            .font(DSFont.caption)
                                            .padding(.horizontal, 10).padding(.vertical, 4)
                                            .background(groupInput == g ? DSColor.accent.opacity(0.2) : Color.secondary.opacity(0.1))
                                            .foregroundColor(groupInput == g ? DSColor.accent : DSColor.textSecondary)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                    }
                    .interfaceSectionSurface()
                    Section {
                        TextField(localized("簡介"), text: $introInput, axis: .vertical)
                            .lineLimit(3...10)
                            .accessibilityIdentifier("bookInfo.intro")
                        if let origin = filledIntroOrigin, introInput.isEmpty {
                            removeFilledButton(localized("移除自動補上的簡介"), origin: origin) {
                                store.removeFilledValue(.intro, of: book.id)
                                filledIntroOrigin = nil
                            }
                        }
                    } header: {
                        Text(localized("簡介")).foregroundStyle(DSColor.textSecondary)
                    } footer: {
                        // The field holds only the reader's own text, so it is empty for a book
                        // whose page does show a description; this says where that one comes from.
                        Text(localized("留空時顯示書本或來源提供的簡介。"))
                            .dsSectionFooter()
                    }
                    .interfaceSectionSurface()
                    Section(header: Text(localized("閱讀進度")).foregroundStyle(DSColor.textSecondary)) {
                        HStack {
                            Text(localized("目前進度"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            Text("\(Int(book.currentPosition * 100))%")
                                .foregroundStyle(DSColor.textSecondary)
                        }
                        HStack {
                            Text(localized("加入時間"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            Text(book.addedDate, style: .date)
                                .foregroundStyle(DSColor.textSecondary)
                        }
                        HStack {
                            Text(localized("來源"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            Text(SourceLabel.text(for: book, record: .derived(from: book, context: .live()),
                                                 moduleTitle: { RuleModuleLibrary.shared.installed(id: $0)?.module.title }))
                                .foregroundStyle(DSColor.textSecondary)
                        }
                    }
                    .interfaceSectionSurface()
                }
                .softScrollEdges()
                .task { loadFilledOrigins() }
                .navigationTitle(localized("書籍資訊"))
                .themedAppSurface(for: .bookshelf)
                .alert(
                    localized("封面設定失敗"),
                    isPresented: Binding(
                        get: { coverErrorMessage != nil },
                        set: { if !$0 { coverErrorMessage = nil } }
                    )
                ) {
                    Button(localized("確定"), role: .cancel) {}
                } message: {
                    Text(coverErrorMessage ?? "")
                }
        }
    }

    // MARK: - Cover

    /// Legado's 换封面 block: the cover as the page's hero, a cross-source cover
    /// search, a local pick, a reset, and the raw address.
    @ViewBuilder
    private var coverSection: some View {
        // Full-bleed and card-less: the hero paints its own backdrop, so it takes
        // the row edge to edge and hands back a clear row instead of a surface.
        Section {
            coverHero
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }

        Section {
            // Pushed, not presented: a nested sheet is the shape iOS 17 drops
            // (Technotes/iOS17MenuModalPresentation.md), and internal navigation
            // inside a sheet is the sanctioned pattern anyway.
            NavigationLink {
                OnlineCoverSearchView(
                    title: liveBook.title,
                    author: liveBook.author
                ) { candidate in
                    applyCover(url: candidate.coverUrl, sourceId: candidate.sourceId)
                }
            } label: {
                SettingsRowLabel(localized("封面搜索"), systemImage: "globe")
            }
            .disabled(isApplyingCover)

            NavigationLink {
                ChangeCoverView(
                    bookId: book.id,
                    title: liveBook.title,
                    author: liveBook.author
                ) { candidate in
                    applyCover(url: candidate.coverUrl, sourceId: candidate.sourceId)
                }
            } label: {
                SettingsRowLabel(localized("換封面"), systemImage: "books.vertical")
            }
            .disabled(isApplyingCover)

            ImageSourcePickerButton(
                accessibilityTitle: localized("選擇封面圖片"),
                onPick: handleCoverPick
            ) {
                Label(localized("選擇圖片"), systemImage: "photo")
            }
            .disabled(isApplyingCover)

            if liveBook.hasCustomCover {
                Button(role: .destructive) {
                    store.resetCover(bookId: book.id)
                    coverUrlInput = liveBook.coverUrl ?? ""
                } label: {
                    Label(localized("重設封面"), systemImage: "arrow.uturn.backward")
                }
                .disabled(isApplyingCover)
            }
            if let origin = filledCoverOrigin, store.filledCovers.path(for: liveBook) != nil {
                removeFilledButton(localized("移除自動補上的封面"), origin: origin) {
                    store.removeFilledValue(.cover, of: book.id)
                    filledCoverOrigin = nil
                }
            }
        } header: {
            Text(localized("封面"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("封面搜索會上網找封面；換封面則在你已加入的來源配置裡，尋找同書名同作者的封面。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()

        Section {
            TextField(localized("封面網址"), text: $coverUrlInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .accessibilityLabel(localized("封面網址"))

            Button {
                applyCover(url: coverUrlInput, sourceId: liveBook.bookSourceId)
            } label: {
                Label(localized("套用網址"), systemImage: "arrow.down.circle")
            }
            .disabled(isApplyingCover || !canApplyCoverUrl)
        } footer: {
            Text(localized("貼上圖片網址後，點「套用網址」下載為封面。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    /// A filled value's 移除, naming where it came from.
    private func removeFilledButton(_ title: String, origin: String, action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            Label {
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    Text(title)
                    Text(String(format: localized("自動補上・%@"), origin))
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
            } icon: {
                Image(systemName: "trash")
            }
        }
    }

    private func loadFilledOrigins() {
        filledIntroOrigin = store.filledValue(.intro, of: liveBook).map { FilledMetadata.providerName($0.provider) }
        filledCoverOrigin = store.filledValue(.cover, of: liveBook).map { FilledMetadata.providerName($0.provider) }
    }

    private var canApplyCoverUrl: Bool {
        let trimmed = coverUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return false }
        return url.scheme?.hasPrefix("http") == true
    }

    /// The artwork itself, filling whatever frame the caller gives it: the user's
    /// own image when they set one, otherwise the source's cover. Loaded like a
    /// shelf card, off the main thread, at the hero's size.
    private var coverArtwork: some View {
        BookshelfCoverArtwork(
            book: liveBook,
            plan: .bookInfo(for: liveBook, filledCover: store.filledCovers.path(for: liveBook)),
            displaySize: CGSize(width: DSLayout.bookCoverHeroWidth, height: DSLayout.bookCoverHeroHeight)
        )
    }

    /// 書籍資訊 opens on the cover: the artwork at a size worth looking at, lifted
    /// off a blurred wash of itself that melts into the page background.
    ///
    /// Both layers render one `coverArtwork` value. They request the same size, so
    /// the pipeline decodes the file once for both.
    private var coverHero: some View {
        let artwork = coverArtwork
        let shape = RoundedRectangle(cornerRadius: DSRadius.xl, style: .continuous)

        return ZStack {
            artwork

            if isApplyingCover {
                Color.black.opacity(0.35)
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(width: DSLayout.bookCoverHeroWidth, height: DSLayout.bookCoverHeroHeight)
        .clipShape(shape)
        .overlay(shape.stroke(DSColor.textSecondary.opacity(0.2), lineWidth: 0.5))
        .shadow(
            color: DSColor.coverHeroShadow,
            radius: DSLayout.bookCoverHeroShadowRadius,
            y: DSLayout.bookCoverHeroShadowOffsetY
        )
        .padding(.vertical, DSSpacing.xl)
        .frame(maxWidth: .infinity)
        .background { coverHeroBackdrop(artwork) }
        // One image, not an interactive element; the buttons below act on it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isApplyingCover ? localized("正在套用封面") : localized("目前封面")
        )
    }

    /// The same artwork blurred out into a colour wash behind the hero. Purely
    /// decorative and carrying no state, so Reduce Transparency drops it entirely
    /// and the cover sits on the plain page background instead.
    @ViewBuilder
    private func coverHeroBackdrop<Artwork: View>(_ artwork: Artwork) -> some View {
        if !reduceTransparency {
            GeometryReader { proxy in
                artwork
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    // `opaque: true` samples the edge pixels instead of the
                    // transparency outside the frame, so the wash keeps its
                    // strength at the edges rather than fading into a halo.
                    .blur(radius: DSLayout.bookCoverHeroBackdropBlur, opaque: true)
                    .clipped()
            }
            .saturation(DSLayout.bookCoverHeroBackdropSaturation)
            .opacity(DSLayout.bookCoverHeroBackdropOpacity)
            .mask { coverHeroBackdropFade }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Soft top and bottom edges so the wash reads as light coming off the cover,
    /// not a band pasted across the top of the form. The form's own inset above
    /// the first section means a hard top edge would show as a seam.
    private var coverHeroBackdropFade: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.16),
                .init(color: .black, location: 0.58),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func applyCover(url: String, sourceId: UUID?) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isApplyingCover = true
        Task {
            let applied = await store.applyCustomCover(
                bookId: book.id, coverUrl: trimmed, sourceId: sourceId
            )
            isApplyingCover = false
            if applied {
                coverUrlInput = trimmed
            } else {
                coverErrorMessage = localized("無法下載這張封面，請換一張或檢查網路。")
            }
        }
    }

    private func handleCoverPick(_ result: Result<PickedImageSource, PickedImageError>) {
        switch result {
        case .success(.data(let data)):
            storePickedCover(data)
        case .success(.file(let url)):
            do {
                storePickedCover(try Data(contentsOf: url))
            } catch {
                AppLogger.error("[Cover] picked image file unreadable", error: error)
                coverErrorMessage = localized("無法讀取圖片。")
            }
        case .failure(let error):
            coverErrorMessage = localized(error.messageKey)
        }
    }

    private func storePickedCover(_ data: Data) {
        guard store.applyCustomCover(bookId: book.id, imageData: data) else {
            coverErrorMessage = localized("無法讀取圖片。")
            return
        }
        coverUrlInput = ""
    }
}
