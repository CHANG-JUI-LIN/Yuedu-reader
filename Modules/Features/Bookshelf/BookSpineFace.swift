import SwiftUI

// MARK: - Ground

/// What a spine is made of, and the ink that reads on it.
enum BookSpineGround: Equatable {
    /// The cover is still being read: a neutral spine, not another book's.
    case pending
    /// A strip of the book's cover under a veil of the cover's own colour.
    case cover(CoverTint.RGB)
    /// A book with no cover: the paper its generated cover is drawn on.
    case paper

    /// For a picture that outlives the moment it is drawn in: a spine opened before its colour
    /// was in takes it from `cover`, or the book would come back grey to a shelf since coloured.
    func settled(with cover: PlatformImage?) -> BookSpineGround {
        guard self == .pending, let cover, let tint = CoverTint.average(of: cover) else { return self }
        return .cover(tint)
    }

    /// Above this a cover colour is pale enough to take dark lettering (at least 7:1 on it).
    private static let paleLuminance = 0.42

    private static func isPale(_ tint: CoverTint.RGB) -> Bool { CoverTint.luminance(tint) >= paleLuminance }

    /// The veil's colour: the cover's, deepened when white lettering would not reach 4.5:1 on it.
    static func veil(for tint: CoverTint.RGB) -> CoverTint.RGB {
        isPale(tint) ? tint : CoverTint.background(for: tint, minimumContrast: 4.5)
    }

    func ink(title: String, colorScheme: ColorScheme) -> Color {
        switch self {
        case .pending: DSColor.textSecondary
        case .cover(let tint): Self.isPale(tint) ? DSColor.spineInkDark : DSColor.spineInkLight
        case .paper: Color(platformColor: GeneratedCoverPalette.tone(seed: title, colorScheme: colorScheme).ink)
        }
    }
}

// MARK: - Face

/// A book's spine as the 書脊 shelf draws it, and as the open-book transition lifts it. Draws
/// what it is given: `artwork` is the book's cover, 2:3 at the spine's height, whose left strip
/// shows.
struct BookSpineFace<Artwork: View>: View {
    let book: ReadingBook
    let size: CGSize
    let ground: BookSpineGround
    var typeScale: CGFloat = 1
    /// The chapters left to read, when the shelf shows them.
    var unreadChapters: Int?
    @ViewBuilder let artwork: Artwork
    @Environment(\.colorScheme) private var colorScheme

    /// The cover the spine belongs to.
    static func coverSize(spine: CGSize) -> CGSize { CGSize(width: spine.height * 2 / 3, height: spine.height) }

    var body: some View {
        let ink = ground.ink(title: book.title, colorScheme: colorScheme)
        let cover = Self.coverSize(spine: size)
        artwork
            .frame(width: cover.width, height: cover.height)
            .frame(width: size.width, height: size.height, alignment: .leading)
            .overlay { groundLayer }
            .overlay { lettering(ink: ink) }
            .clipShape(RoundedRectangle(cornerRadius: DSLayout.bookshelfSpineCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: DSLayout.bookshelfSpineCornerRadius)
                    .strokeBorder(DSColor.spineRim, lineWidth: 0.5)
            }
    }

    @ViewBuilder
    private var groundLayer: some View {
        switch ground {
        case .pending:
            Rectangle().fill(DSColor.neutralControlFill)
        case .cover(let tint):
            // Thinner at the edges, where the cover shows and the spine rounds away. Dense under
            // the lettering: the cover's own title, half of it on the strip, would show through.
            let veil = BookSpineGround.veil(for: tint).color
            LinearGradient(
                stops: [
                    .init(color: veil.opacity(0.82), location: 0),
                    .init(color: veil.opacity(0.94), location: 0.2),
                    .init(color: veil.opacity(0.94), location: 0.8),
                    .init(color: veil.opacity(0.82), location: 1),
                ],
                startPoint: .leading, endPoint: .trailing
            )
        case .paper:
            let tone = GeneratedCoverPalette.tone(seed: book.title, colorScheme: colorScheme)
            LinearGradient(
                colors: [Color(platformColor: tone.top), Color(platformColor: tone.bottom)],
                startPoint: .top, endPoint: .bottom
            )
            .overlay {
                RoundedRectangle(cornerRadius: DSLayout.bookshelfSpineCornerRadius)
                    .strokeBorder(Color(platformColor: tone.line).opacity(0.55), lineWidth: 0.5)
                    .padding(DSSpacing.xs)
            }
        }
    }

    private func lettering(ink: Color) -> some View {
        VStack(spacing: DSSpacing.xs) {
            if hasMarks { marks }
            BookSpineText(
                title: book.title,
                author: WorkMatchKey.knownAuthors([book.author]).first,
                typeScale: typeScale,
                ink: ink
            )
            if progress > 0 {
                Capsule()
                    .fill(ink.opacity(0.28))
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule().fill(ink).frame(width: max(proxy.size.width * progress, proxy.size.height))
                        }
                    }
                    .frame(height: 3)
                    .padding(.horizontal, DSSpacing.xs)
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, DSSpacing.xs)
        .padding(.vertical, DSSpacing.sm)
    }

    private var progress: Double { book.currentPosition > 0.01 ? min(book.currentPosition, 1) : 0 }

    private var hasMarks: Bool {
        book.isPinned || book.hasNewChapterUpdate || unreadChapters != nil || mediaSymbol != nil
    }

    private var mediaSymbol: String? { ContentKind(book.resolvedPipelineKind).coverBadgeSymbol }

    /// Decorative: the cell tells VoiceOver all of it in words.
    private var marks: some View {
        HStack(spacing: 2) {
            if book.isPinned { Image(systemName: "pin.fill") }
            if let mediaSymbol { Image(systemName: mediaSymbol) }
            if book.hasNewChapterUpdate { Circle().frame(width: 5, height: 5) }
            if let unreadChapters { Text("\(unreadChapters)").lineLimit(1) }
        }
        .font(DSFont.fixed(size: DSLayout.bookshelfSpineMarkSize * typeScale, weight: .semibold))
        .accessibilityHidden(true)
    }
}

extension BookSpineFace where Artwork == Color {
    /// A spine with no cover to cut from.
    init(book: ReadingBook, size: CGSize, ground: BookSpineGround, typeScale: CGFloat = 1, unreadChapters: Int? = nil) {
        self.init(
            book: book, size: size, ground: ground, typeScale: typeScale, unreadChapters: unreadChapters
        ) { Color.clear }
    }
}

// MARK: - Text

/// The title from the top and the author at the foot, in one drawing: a shelf of spines is
/// hundreds of characters, which as views of their own would each be laid out while scrolling.
struct BookSpineText: View {
    let title: String
    var author: String?
    /// Drawn at the foot in the author's place: a slipcase's count, which reads across.
    var footnote: String?
    let typeScale: CGFloat
    let ink: Color

    var body: some View {
        Canvas { context, size in
            var foot: CGFloat = 0
            if let footnote {
                let text = context.resolve(styled(footnote, DSLayout.bookshelfSpineAuthorSize * typeScale))
                let height = text.measure(in: size).height
                context.draw(text, at: CGPoint(x: size.width / 2, y: size.height), anchor: .bottom)
                foot = height + DSSpacing.sm
            } else if let author {
                foot = drawAuthor(author, in: context, size: size) + DSSpacing.sm
            }
            drawTitle(in: context, size: size, room: size.height - foot)
        }
        .accessibilityHidden(true)
    }

    private func styled(_ string: String, _ size: CGFloat, weight: Font.Weight = .regular) -> Text {
        Text(string).font(DSFont.fixed(size: size, weight: weight)).foregroundStyle(ink)
    }

    /// Returns the height it took.
    private func drawAuthor(_ author: String, in context: GraphicsContext, size: CGSize) -> CGFloat {
        let fontSize = DSLayout.bookshelfSpineAuthorSize * typeScale
        let room = size.height * 0.34
        if BookSpineLettering.isUpright(author) {
            let lettering = BookSpineLettering.upright(
                author, room: room, size: fontSize, minimumSize: fontSize, maximumColumns: 1
            )
            let height = CGFloat(lettering.columns[0].count) * lettering.advance
            draw(lettering, weight: .regular, in: context, centerX: size.width / 2, top: size.height - height)
            return height
        }
        let text = context.resolve(styled(author, fontSize))
        let measured = text.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: size.width))
        let length = min(measured.width, room)
        drawTurned(text, in: context, centerX: size.width / 2, top: size.height - length,
                   extent: CGSize(width: length, height: measured.height))
        return length
    }

    private func drawTitle(in context: GraphicsContext, size: CGSize, room: CGFloat) {
        guard room > 0 else { return }
        let full = DSLayout.bookshelfSpineTitleSize * typeScale
        let least = DSLayout.bookshelfSpineTitleMinSize * typeScale
        if BookSpineLettering.isUpright(title) {
            let lettering = BookSpineLettering.upright(title, room: room, size: full, minimumSize: least)
            let step = lettering.fontSize + 2
            let firstX = size.width / 2 + step * CGFloat(lettering.columns.count - 1) / 2
            for (column, characters) in lettering.columns.enumerated() {
                draw(
                    BookSpineLettering(columns: [characters], fontSize: lettering.fontSize, advance: lettering.advance),
                    weight: .semibold, in: context, centerX: firstX - CGFloat(column) * step, top: 0
                )
            }
            return
        }
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        var fontSize = full
        var text = context.resolve(styled(title, fontSize, weight: .semibold))
        while fontSize > least, text.measure(in: unbounded).width > room {
            fontSize = max(fontSize - 1, least)
            text = context.resolve(styled(title, fontSize, weight: .semibold))
        }
        // One line when it fits, else as many as the spine is wide for, the last one cut short.
        let lineHeight = text.measure(in: unbounded).height
        let wrapped = text.measure(in: CGSize(width: room, height: CGFloat.greatestFiniteMagnitude)).height
        let lines = max(1, min((wrapped / lineHeight).rounded(), (size.width / lineHeight).rounded(.down)))
        drawTurned(text, in: context, centerX: size.width / 2, top: 0,
                   extent: CGSize(width: room, height: lineHeight * lines + 0.5))
    }

    private func draw(
        _ lettering: BookSpineLettering, weight: Font.Weight, in context: GraphicsContext, centerX: CGFloat, top: CGFloat
    ) {
        for (index, character) in lettering.columns[0].enumerated() {
            context.draw(
                styled(character, lettering.fontSize, weight: weight),
                at: CGPoint(x: centerX, y: top + (CGFloat(index) + 0.5) * lettering.advance)
            )
        }
    }

    /// A line running down the spine, its top to the right, as a Western book's does.
    private func drawTurned(
        _ text: GraphicsContext.ResolvedText, in context: GraphicsContext, centerX: CGFloat, top: CGFloat, extent: CGSize
    ) {
        var turned = context
        turned.translateBy(x: centerX, y: top)
        turned.rotate(by: .degrees(90))
        turned.draw(text, in: CGRect(x: 0, y: -extent.height / 2, width: extent.width, height: extent.height))
    }
}

// MARK: - Slipcase

/// A group among the spines: a slipcase with its first books' spines showing at the top, its
/// name down the front and how many books it holds at the foot.
struct BookSpineCase: View {
    let name: String
    let books: [ReadingBook]
    let size: CGSize
    var typeScale: CGFloat = 1
    @Environment(\.colorScheme) private var colorScheme

    private static let shownBooks = 5

    var body: some View {
        let peek = (size.height * 0.1).rounded()
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(books.prefix(Self.shownBooks)) { book in
                    strip(of: book, height: peek)
                }
            }
            .padding(.horizontal, DSSpacing.xs)
            BookSpineText(
                title: name,
                footnote: BookshelfFolderLabel.count(books.count),
                typeScale: typeScale,
                ink: DSColor.textPrimary
            )
            .padding(.horizontal, DSSpacing.xs)
            .padding(.vertical, DSSpacing.sm)
            .background(DSColor.surfaceTertiary)
            .background(DSColor.neutralControlFill)
            .clipShape(RoundedRectangle(cornerRadius: DSLayout.bookshelfSpineCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: DSLayout.bookshelfSpineCornerRadius)
                    .strokeBorder(DSColor.spineRim, lineWidth: 0.5)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// The top of a member's cover, a few points of each at heights of their own.
    private func strip(of book: ReadingBook, height: CGFloat) -> some View {
        let cover = CGSize(width: size.width * 0.5, height: size.width * 0.75)
        let drop = CGFloat(StableSeedHash.index(for: book.title, count: 4)) * 1.5
        return Color.clear
            .frame(height: max(height - drop, 4))
            .overlay(alignment: .topLeading) {
                BookshelfCoverStyle.artwork(for: book, colorScheme: colorScheme, displaySize: cover)
                    .frame(width: cover.width, height: cover.height)
            }
            .clipped()
    }
}

// MARK: - Ledge

/// The shelf a row of spines stands on.
struct BookSpineLedge: View {
    var body: some View {
        RoundedRectangle(cornerRadius: DSLayout.bookshelfSpineCornerRadius)
            .fill(DSColor.neutralControlFill)
            .frame(height: DSLayout.bookshelfSpineLedgeHeight)
            .shadow(color: DSColor.shadow, radius: 4, x: 0, y: 5)
            .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("書脊") {
    let book: (String, String, Double) -> ReadingBook = { title, author, position in
        var book = ReadingBook(title: title, author: author, contentFilename: "")
        book.currentPosition = position
        return book
    }
    let size = CGSize(width: 50, height: 172)
    VStack(spacing: 0) {
        HStack(alignment: .bottom, spacing: DSLayout.bookshelfSpineSpacing) {
            BookSpineFace(book: book("聊齋誌異", "蒲松齡", 0.9), size: size, ground: .paper)
            BookSpineFace(book: book("穿越大唐之我在長安城開了一家深夜書店", "佚名", 0.1), size: size,
                          ground: .cover(.init(red: 0.11, green: 0.16, blue: 0.29)), unreadChapters: 128)
            BookSpineFace(book: book("Pride and Prejudice", "Austen", 0.4), size: size,
                          ground: .cover(.init(red: 0.94, green: 0.88, blue: 0.86)))
            BookSpineCase(name: "推理小說", books: [book("四簽名", "", 0), book("羅蘋探案", "", 0)],
                          size: CGSize(width: 72, height: 184))
            BookSpineFace(book: book("道德經", "老子", 1), size: size, ground: .pending)
        }
        BookSpineLedge()
    }
    .padding()
    .background(DSColor.groupedBackground)
}
#endif
