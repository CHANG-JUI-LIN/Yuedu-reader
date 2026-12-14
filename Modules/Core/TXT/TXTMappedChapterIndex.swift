import Foundation

struct TXTMappedChapterIndex: Equatable, Sendable, Codable {
    let index: Int
    let title: String
    let byteRange: Range<Int>

    var sourceHref: String { String(index) }
}
