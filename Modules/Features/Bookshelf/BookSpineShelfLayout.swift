import CoreGraphics
import Foundation

// MARK: - Sizes

/// How large a book stands on the 書脊 shelf. From the book alone, so it keeps its size from one
/// launch, sort order and page to the next.
enum BookSpineSize {
    /// - `chapterCount`: how long the book is, when the shelf knows it. A longer book is thicker,
    ///   on a log scale: a serial of 2 000 chapters is not forty times a book of 50.
    /// - `scale`: the shelf's own (`bookshelfSpineRegularScale` on an iPad).
    /// - `typeScale`: Dynamic Type's, which widens a spine with its lettering and, by half as
    ///   much, makes it taller.
    static func book(title: String, chapterCount: Int?, scale: CGFloat, typeScale: CGFloat) -> CGSize {
        let share: CGFloat
        if let chapterCount, chapterCount > 0 {
            share = CGFloat(min(max(log2(Double(chapterCount) / 50) / log2(2_000 / 50), 0), 1))
        } else {
            // Unknown length: thin to middling, so the row still varies.
            share = CGFloat(StableSeedHash.index(for: title, count: 9)) / 12
        }
        let heightSteps = 10
        let tall = CGFloat(StableSeedHash.index(for: title + "|height", count: heightSteps)) / CGFloat(heightSteps - 1)
        return scaled(
            width: lerp(DSLayout.bookshelfSpineMinWidth, DSLayout.bookshelfSpineMaxWidth, share),
            height: lerp(DSLayout.bookshelfSpineMinHeight, DSLayout.bookshelfSpineMaxHeight, tall),
            scale: scale, typeScale: typeScale
        )
    }

    static func slipcase(scale: CGFloat, typeScale: CGFloat) -> CGSize {
        scaled(
            width: DSLayout.bookshelfSpineCaseWidth, height: DSLayout.bookshelfSpineCaseHeight,
            scale: scale, typeScale: typeScale
        )
    }

    /// Dynamic Type's scale as the spines follow it: never thinner than a touch target, and no
    /// wider than the largest lettering needs.
    static func typeScale(_ scale: CGFloat) -> CGFloat {
        min(max(scale, 1), DSLayout.bookshelfSpineMaxTypeScale)
    }

    private static func scaled(width: CGFloat, height: CGFloat, scale: CGFloat, typeScale: CGFloat) -> CGSize {
        CGSize(
            width: (width * scale * typeScale).rounded(),
            height: (height * scale * (1 + (typeScale - 1) / 2)).rounded()
        )
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
}

// MARK: - Rows

/// Places the spines in rows. A full row's spines widen a little so it reaches both margins; the
/// last row keeps its sizes. Where a row's end leaves room, its last book leans on the one
/// beside it — not in two rows running, so the shelf does not read as a pattern.
enum BookSpineShelfLayout {
    struct Item: Equatable {
        let id: String
        let size: CGSize
        /// A group's slipcase stands straight.
        var isCase = false
    }

    struct Slot: Identifiable, Equatable {
        let id: String
        /// The item's place in the list the rows were made from.
        let index: Int
        let size: CGSize
        /// Degrees, about the bottom-left corner; 0 for a book that stands straight.
        let lean: Double
        /// Room before the spine for its top to lean into.
        let leading: CGFloat
    }

    struct Row: Identifiable, Equatable {
        /// The row's place on the shelf: a book moving re-fills the rows, not replaces them.
        let id: Int
        var slots: [Slot]
    }

    static let leanDegrees: Double = -7

    static func rows(_ items: [Item], width: CGFloat, spacing: CGFloat) -> [Row] {
        guard width > 0 else { return [] }
        var broken: [[(index: Int, item: Item)]] = []
        var current: [(index: Int, item: Item)] = []
        var used: CGFloat = 0
        for (index, item) in items.enumerated() {
            let next = used + (current.isEmpty ? 0 : spacing) + item.size.width
            if next > width, !current.isEmpty {
                broken.append(current)
                current = []
                used = item.size.width
            } else {
                used = next
            }
            current.append((index, item))
        }
        if !current.isEmpty { broken.append(current) }

        var rows: [Row] = []
        var previousLeans = true
        for (number, entries) in broken.enumerated() {
            guard let end = entries.last?.item else { continue }
            let isLast = number == broken.count - 1
            let natural = entries.reduce(0) { $0 + $1.item.size.width }
            let free = width - natural - spacing * CGFloat(entries.count - 1)
            // What the top reaches back over its neighbour's side of the gap.
            let reach = end.size.height * CGFloat(sin(-leanDegrees * .pi / 180)) + 1
            // The foot of a leaning book juts out past its own width.
            let leans = entries.count > 1 && !end.isCase && free > reach + 2 && (isLast || !previousLeans)
            previousLeans = leans
            let stretch = isLast ? 1 : max(1, (width - spacing * CGFloat(entries.count - 1) - (leans ? reach : 0)) / natural)
            rows.append(Row(id: number, slots: entries.enumerated().map { position, entry in
                let leansHere = leans && position == entries.count - 1
                return Slot(
                    id: entry.item.id,
                    index: entry.index,
                    size: CGSize(width: entry.item.size.width * stretch, height: entry.item.size.height),
                    lean: leansHere ? leanDegrees : 0,
                    leading: leansHere ? reach : 0
                )
            }))
        }
        return rows
    }
}

// MARK: - Lettering

/// A spine's title set upright: one column of characters, smaller until it fits, then two columns
/// at the least size, then cut short.
struct BookSpineLettering: Equatable {
    /// Right to left, as vertical text runs.
    var columns: [[String]]
    var fontSize: CGFloat
    /// From one character to the next.
    var advance: CGFloat

    static func upright(
        _ text: String, room: CGFloat, size: CGFloat, minimumSize: CGFloat, maximumColumns: Int = 2
    ) -> BookSpineLettering {
        let characters = text.trimmingCharacters(in: .whitespacesAndNewlines).map { verticalForm(of: $0) }
        var fontSize = size
        while fontSize > minimumSize, CGFloat(characters.count) * (fontSize + 1) > room {
            fontSize = max(fontSize - 1, minimumSize)
        }
        let advance = fontSize + 1
        let perColumn = max(1, Int(room / advance))
        guard characters.count > perColumn else {
            return BookSpineLettering(columns: [characters], fontSize: fontSize, advance: advance)
        }
        let capacity = perColumn * max(maximumColumns, 1)
        let shown = characters.count > capacity
            ? Array(characters.prefix(capacity - 1)) + ["︙"]
            : characters
        let columns = stride(from: 0, to: shown.count, by: perColumn).map {
            Array(shown[$0..<min($0 + perColumn, shown.count)])
        }
        return BookSpineLettering(columns: columns, fontSize: fontSize, advance: advance)
    }

    /// Chinese, Japanese and Korean titles stand upright; any other runs down the spine, turned.
    static func isUpright(_ text: String) -> Bool {
        GeneratedCoverTextLayout.prefersVerticalLayout(text)
            || text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
    }

    /// Brackets and dashes have shapes of their own in vertical text; drawn as they are they
    /// lie across the column.
    private static func verticalForm(of character: Character) -> String {
        verticalForms[character] ?? String(character)
    }

    private static let verticalForms: [Character: String] = [
        "（": "︵", "）": "︶", "(": "︵", ")": "︶",
        "《": "︽", "》": "︾", "〈": "︿", "〉": "﹀",
        "「": "﹁", "」": "﹂", "『": "﹃", "』": "﹄",
        "【": "︻", "】": "︼", "［": "﹇", "］": "﹈", "[": "﹇", "]": "﹈",
        "—": "︱", "－": "︱", "-": "︱", "–": "︱", "ー": "丨",
        "…": "︙", "：": "︰", ":": "︰",
    ]
}
