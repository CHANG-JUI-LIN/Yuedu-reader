//
//  MacReaderLiveViews.swift
//  Yuedu Mac
//

import AVKit
import SwiftUI
import WebKit
import YueduCoreText

/// The videos and web pages that play in the text, each over the card drawn for it, as
/// `InlineLiveViewHost` puts them on iOS. What plays lives in its manager
/// (`EPUBVideoPlaybackManager`, `ReaderWebEmbedManager`): a view goes when its page does, and comes
/// back without starting again.
@MainActor
final class MacReaderLiveViews {
    private unowned let owner: MacReaderTextView
    private var views: [String: (content: InlineLiveContent, view: NSView)] = [:]
    private var stopObserver: (any NSObjectProtocol)?

    init(in owner: MacReaderTextView) {
        self.owner = owner
        stopObserver = NotificationCenter.default.addObserver(forName: .readerWebEmbedDidStop, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeStopped() }
        }
    }

    isolated deinit {
        if let stopObserver { NotificationCenter.default.removeObserver(stopObserver) }
    }

    /// Whether `view` is one of these, or in one.
    func holds(_ view: NSView) -> Bool { views.values.contains { view.isDescendant(of: $0.view) } }

    /// Keeps the views in step with what is on screen: one whose card has left goes, and content
    /// already started has its view back.
    func reconcile(_ shown: [(content: InlineLiveContent, frame: CGRect)]) {
        let keys = Set(shown.map(\.content.key))
        for key in Array(views.keys) where !keys.contains(key) { remove(key) }
        removeStopped()
        for (content, frame) in shown where content.isActive || content.showsWithoutTap { place(content, at: frame) }
    }

    /// The reader clicked `content`'s card.
    func start(_ content: InlineLiveContent, frame: CGRect) {
        place(content, at: frame)
        // Starting a page closes the one that was open.
        removeStopped()
    }

    private func place(_ content: InlineLiveContent, at frame: CGRect) {
        if let view = views[content.key]?.view {
            view.frame = frame
            return
        }
        let view: NSView
        switch content {
        case .video(let media):
            let player = AVPlayerView()
            player.controlsStyle = .inline
            player.showsFullScreenToggleButton = true
            player.allowsPictureInPicturePlayback = true
            let startsNow = !EPUBVideoPlaybackManager.shared.isActive(media)
            Task { [weak self, weak player] in
                guard let playing = await EPUBVideoPlaybackManager.shared.player(for: media) else {
                    self?.remove(content.key)
                    return
                }
                player?.player = playing
                if startsNow { playing.play() }
            }
            view = player
        case .web(let embed):
            let page = ReaderWebEmbedManager.shared.webView(for: embed)
            let box = NSView(frame: frame)
            box.wantsLayer = true
            box.layer?.cornerRadius = DSRadius.md
            box.layer?.masksToBounds = true
            page.removeFromSuperview()
            page.frame = box.bounds
            page.autoresizingMask = [.width, .height]
            box.addSubview(page)
            view = box
        }
        view.frame = frame
        owner.addSubview(view)
        views[content.key] = (content, view)
        owner.reader?.playing[content.key] = content
    }

    /// A page its manager closed leaves no empty frame over its card.
    private func removeStopped() {
        for (key, item) in views {
            if case .web = item.content, !item.content.isActive { remove(key) }
        }
    }

    /// Only the view goes: the player plays on in its manager, and the page stays loaded.
    private func remove(_ key: String) {
        guard let view = views.removeValue(forKey: key)?.view else { return }
        (view as? AVPlayerView)?.player = nil
        view.removeFromSuperview()
    }
}

extension MacReaderSession {
    /// The book is closed: nothing of it plays on. Another window's book is left alone.
    func stopPlaying() {
        for content in playing.values {
            switch content {
            case .video(let media): EPUBVideoPlaybackManager.shared.stop(media)
            case .web(let embed): ReaderWebEmbedManager.shared.stop(embed)
            }
        }
        playing = [:]
    }
}

// MARK: - A picture by itself

struct MacReaderPicture {
    let image: NSImage
    let name: String?
}

/// A picture of the book over the whole window: pinched or double-clicked larger, and put away by
/// Esc, its button, or a click beside it.
struct MacReaderPictureView: View {
    let picture: MacReaderPicture
    let onClose: () -> Void

    var body: some View {
        MacZoomingPicture(image: picture.image, name: picture.name, onClickOutside: onClose)
            .background(.black.opacity(0.9))
            .overlay(alignment: .topTrailing) {
                Button(action: onClose) {
                    Label(localized("關閉"), systemImage: "xmark").labelStyle(.iconOnly).padding(DSSpacing.sm)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .background(.black.opacity(0.5), in: Circle())
                .keyboardShortcut(.cancelAction)
                .padding(DSSpacing.lg)
                .padding(.top, MacPageArrangement.toolbarHeight)
            }
    }
}

private struct MacZoomingPicture: NSViewRepresentable {
    let image: NSImage
    let name: String?
    let onClickOutside: () -> Void

    func makeNSView(context: Context) -> MacPictureScrollView { MacPictureScrollView(image: image, name: name) }

    func updateNSView(_ view: MacPictureScrollView, context: Context) { view.onClickOutside = onClickOutside }
}

private final class MacPictureScrollView: NSScrollView {
    var onClickOutside: (() -> Void)?
    private let picture = NSImageView()

    init(image: NSImage, name: String?) {
        super.init(frame: .zero)
        drawsBackground = false
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 5
        picture.image = image
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setAccessibilityLabel(name ?? localized("圖片"))
        documentView = picture
        let clicks = NSClickGestureRecognizer(target: self, action: #selector(clicked))
        let doubles = NSClickGestureRecognizer(target: self, action: #selector(zoomed))
        doubles.numberOfClicksRequired = 2
        addGestureRecognizer(clicks)
        addGestureRecognizer(doubles)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        if magnification == 1, picture.frame.size != bounds.size { picture.frame = CGRect(origin: .zero, size: bounds.size) }
    }

    /// Where the picture itself is drawn in its view.
    private var shown: CGRect {
        guard let size = picture.image?.size, size.width > 0, size.height > 0 else { return .zero }
        let scale = min(picture.bounds.width / size.width, picture.bounds.height / size.height)
        return CGRect(x: picture.bounds.midX - size.width * scale / 2, y: picture.bounds.midY - size.height * scale / 2,
                      width: size.width * scale, height: size.height * scale)
    }

    @objc private func clicked(_ click: NSClickGestureRecognizer) {
        if !shown.contains(click.location(in: picture)) { onClickOutside?() }
    }

    @objc private func zoomed(_ click: NSClickGestureRecognizer) {
        animator().setMagnification(magnification > 1 ? 1 : 2.5, centeredAt: click.location(in: picture))
    }
}

#Preview {
    MacReaderPictureView(picture: MacReaderPicture(image: NSImage(size: CGSize(width: 300, height: 400)), name: nil)) {}
        .frame(width: 800, height: 600)
}
