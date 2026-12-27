import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

protocol ScrollFragmentMeasuring {
    var chapterIndex: Int { get }
    var charRange: CFRange { get }
}

/// One chapter's scroll items as fragments: the character range each covers and its extent
/// along the scroll axis (`Technotes/ViewportScrollArchitecture.md` §4).
struct ChapterOutline: Equatable {

    let chapterIndex: Int
    private(set) var fragments: [FragmentDescriptor]

    var totalEstimatedHeight: CGFloat {
        fragments.reduce(0) { $0 + $1.height }
    }

    /// Whether any fragment is still carrying an estimate rather than a measured height.
    var hasEstimates: Bool {
        fragments.contains(where: \.isEstimate)
    }

    // MARK: - Building

    /// Builds an outline from chunks that have already been laid out.
    ///
    /// Stage 1 of the migration (§7): the chunk list is still what the collection view scrolls,
    /// so the geometry store has to report exactly the heights those chunks already have. Every
    /// descriptor therefore lands in `.laidOut` carrying its measured extent — **no estimate can
    /// reach the screen at this stage**, which is what makes "heights identical to before" true
    /// by construction rather than by luck.
    static func measured<Item: ScrollFragmentMeasuring>(
        chapterIndex: Int,
        chunks: ArraySlice<Item>,
        extent: (Item) -> CGFloat
    ) -> ChapterOutline {
        let fragments = chunks.map { chunk -> FragmentDescriptor in
            let height = extent(chunk)
            var descriptor = FragmentDescriptor(
                charRange: chunk.charRange,
                estimatedHeight: height
            )
            descriptor.recordActualHeight(height, laidOut: true)
            return descriptor
        }
        return ChapterOutline(chapterIndex: chapterIndex, fragments: fragments)
    }

    /// Splits a flat chunk list into one outline per chapter, in scroll order.
    ///
    /// Grouping comes from each chunk's own `chapterIndex` — deliberately **not** from a separate
    /// chapter→range map. Deriving it from a second, independently updated structure means the
    /// two can be read out of step, and any chunk the map fails to cover silently drops off the
    /// flat index and reports zero extent. Reading one source makes the mapping total by
    /// construction: every chunk lands in exactly one outline, and flat index `i` is `chunks[i]`.
    static func grouped<Item: ScrollFragmentMeasuring>(
        chunks: [Item],
        extent: (Item) -> CGFloat
    ) -> [ChapterOutline] {
        var result: [ChapterOutline] = []
        var index = 0
        // A chapter's chunks are contiguous, so a single pass over runs is enough.
        while index < chunks.count {
            let chapter = chunks[index].chapterIndex
            var end = index
            while end < chunks.count, chunks[end].chapterIndex == chapter {
                end += 1
            }
            result.append(measured(chapterIndex: chapter, chunks: chunks[index..<end], extent: extent))
            index = end
        }
        return result
    }

    // MARK: - Mutation

    /// Records a measured height for the fragment at `index`.
    mutating func recordActualHeight(_ height: CGFloat, at index: Int, laidOut: Bool) {
        guard fragments.indices.contains(index) else { return }
        fragments[index].recordActualHeight(height, laidOut: laidOut)
    }

    /// Index of the fragment containing `location`, or `nil` when it falls outside the chapter.
    ///
    /// Binary search: this runs per scroll event once the viewport controller is driving layout.
    func fragmentIndex(containing location: CFIndex) -> Int? {
        var low = 0
        var high = fragments.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = fragments[mid].charRange
            if location < range.location {
                high = mid - 1
            } else if location >= range.location + range.length {
                low = mid + 1
            } else {
                return mid
            }
        }
        return nil
    }
}
