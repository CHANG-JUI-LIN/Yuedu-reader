import Foundation
import os

/// What a lenient decode had to leave out: a value that was in the file and did not decode,
/// read as its default instead.
///
/// A record read that way and saved again writes the loss in — the value is gone from the
/// file, and from every device the file syncs to. A store that reads its file hands a
/// `DecodeLosses` to its decoder (`JSONDecoder.recordingLosses(into:)`), and when anything
/// was left out it keeps the file's bytes aside (`StoredFile.keepAside`) before it writes.
/// Decoders without one — a sync payload, a backup — only log.
final class DecodeLosses: Sendable {
    static let userInfoKey = CodingUserInfoKey(rawValue: "yuedu.decodeLosses")!

    private let fields = OSAllocatedUnfairLock<[String]>(initialState: [])

    /// `Type.field` of every value left out, in the order they were met.
    var all: [String] { fields.withLock { $0 } }
    var isEmpty: Bool { fields.withLock { $0.isEmpty } }

    func record(_ field: String) {
        fields.withLock { $0.append(field) }
    }
}

extension JSONDecoder {
    /// This decoder, telling `losses` what the lenient decoders left out.
    func recordingLosses(into losses: DecodeLosses) -> JSONDecoder {
        userInfo[DecodeLosses.userInfoKey] = losses
        return self
    }
}

extension KeyedDecodingContainer {
    /// The value at `key`; nil when the key is absent or null. One that is there and does not
    /// decode is logged, recorded in the decoder's `DecodeLosses`, and read as nil.
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key, in decoder: Decoder) -> T? {
        do {
            return try decodeIfPresent(type, forKey: key)
        } catch {
            Self.noteLoss(of: key, in: decoder, error: error)
            return nil
        }
    }

    /// The array at `key`, element by element: one element that does not decode is left out
    /// (logged and recorded), not the whole array. Nil when the key is absent or null.
    func lenientElements<T: Decodable>(_ type: T.Type, forKey key: Key, in decoder: Decoder) -> [T]? {
        let elements: [LenientElement<T>]?
        do {
            elements = try decodeIfPresent([LenientElement<T>].self, forKey: key)
        } catch {
            // Not an array at all.
            Self.noteLoss(of: key, in: decoder, error: error)
            return nil
        }
        guard let elements else { return nil }
        var kept: [T] = []
        kept.reserveCapacity(elements.count)
        for (index, element) in elements.enumerated() {
            switch element.result {
            case .success(let value):
                kept.append(value)
            case .failure(let error):
                Self.noteLoss(of: key, element: index, in: decoder, error: error)
            }
        }
        return kept
    }

    private static func noteLoss(of key: Key, element: Int? = nil, in decoder: Decoder, error: Error) {
        let owner = decoder.codingPath.last?.stringValue ?? ""
        let field = element.map { "\(key.stringValue)[\($0)]" } ?? key.stringValue
        (decoder.userInfo[DecodeLosses.userInfoKey] as? DecodeLosses)?.record("\(owner).\(field)")
        AppLogger.error("A stored value could not be decoded and was left out", error: error,
                        context: ["field": field, "at": decoder.codingPath.map(\.stringValue).joined(separator: ".")])
    }
}

/// One element of an array decoded on its own, so a bad element does not fail the array.
private struct LenientElement<T: Decodable>: Decodable {
    let result: Result<T, Error>

    init(from decoder: Decoder) throws {
        do {
            result = .success(try T(from: decoder))
        } catch {
            result = .failure(error)
        }
    }
}
