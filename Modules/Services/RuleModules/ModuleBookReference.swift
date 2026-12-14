import Foundation

/// The module a shelf copy is read through (module ecosystem M5b, `ReadingBook.module`): the
/// module's id and the book's page, the item's own `bookUrl` as its list gave it, so the copy's
/// source record (`SourceRecord.derived`) is the item's.
struct ModuleBookReference: Codable, Equatable, Hashable, Sendable {
    var moduleID: String
    var bookURL: String
}
