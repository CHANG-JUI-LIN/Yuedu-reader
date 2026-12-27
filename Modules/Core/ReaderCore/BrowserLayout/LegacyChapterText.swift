import Foundation

/// A chapter laid out by a browser engine of its own, with the legacy engine's string over it: for
/// a place the legacy engine saved, which moves before the reader restores or jumps to it.
enum LegacyChapterText {
    /// Lays out, publishes and keeps nothing. Nil for a chapter not at hand, or a string that
    /// cannot be rebuilt (logged). `bindSettings` hands the engine's settings to `resource`.
    @MainActor
    static func rebuilt(
        resource: any BrowserLayoutResourceProviding & LegacyTextRebuilding, renderSize: CGSize,
        settings: ReaderRenderSettings, spine: Int, bindSettings: (BrowserLayoutPageEngine) -> Void
    ) async -> (legacy: LegacyText, engineText: String)? {
        guard renderSize.width > 0, renderSize.height > 0 else { return nil }
        let engine = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        bindSettings(engine)
        defer { engine.cancelPendingWork() }
        guard let source = await engine.chapterSource(forSpine: spine, renderSize: renderSize) else { return nil }
        do {
            return try resource.legacyText(forChapter: spine, engineText: source.text).map { ($0, source.text) }
        } catch {
            AppLogger.render("[LegacyText] legacy string not rebuilt", context: ["spine": spine, "error": "\(error)"])
            return nil
        }
    }
}
