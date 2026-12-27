import Foundation
import YueduCoreText

/// Something in the text that plays in place once tapped: a video, or an `<iframe>` page.
enum InlineLiveContent {
    case video(EPUBMediaAttachment)
    case web(ReaderWebEmbed)

    /// One live view per piece of content.
    var key: String {
        switch self {
        case .video(let media): return "video:" + media.sourceHref
        case .web(let embed): return "web:" + embed.key
        }
    }

    /// Started by the reader and still held by its manager, so its view comes back on screen.
    @MainActor var isActive: Bool {
        switch self {
        case .video(let media): return EPUBVideoPlaybackManager.shared.isActive(media)
        case .web(let embed): return ReaderWebEmbedManager.shared.isActive(embed)
        }
    }

    /// Shows live as soon as it is on screen, without a tap: a page the book source built
    /// (`ReaderWebEmbed.isSourceBuiltPage`) is the chapter's own content, its player with cover and
    /// 弹幕 (user's choice, 2026-10-10). A web address still waits for the reader's tap.
    var showsWithoutTap: Bool {
        if case .web(let embed) = self { return embed.isSourceBuiltPage }
        return false
    }

    /// The live content a browser-engine card stands for: a video, or a frame's page. An
    /// audio card has none: it opens the player sheet (`EPUBMediaPlayerView.sheet`).
    init?(media: EPUBMediaAttachment) {
        switch media.kind {
        case .video: self = .video(media)
        case .webPage: self = .web(ReaderWebEmbed(src: media.sourceHref, title: media.title, referer: nil))
        case .audio: return nil
        }
    }

    /// The VoiceOver action that starts it — the page itself is one drawn element.
    var accessibilityActionName: String {
        switch self {
        case .video(let media):
            let title = media.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.isEmpty ? localized("播放影片") : String(format: localized("播放影片：%@"), title)
        case .web(let embed):
            let title = embed.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = title.isEmpty ? embed.host : title
            return name.isEmpty ? localized("內嵌網頁") : String(format: localized("載入內嵌網頁：%@"), name)
        }
    }
}
