import AVFoundation
import AVKit
import SwiftUI

/// The video player, laid out as Swiftfin and plezy lay theirs out (maintainer, 2026-11-01:
/// 「照開源的emby player」, 「plezy 這個也算吧」): the picture full screen, and over it a top
/// bar (close, title, actions), previous / play-pause / next in the centre (plezy), and the
/// timeline at the bottom. A tap shows and hides them; the episodes open in a sheet.
///
/// On an iPhone it opens in landscape and turns to portrait for a portrait picture, as the
/// picture reports its size (maintainer, 2026-11-01: 「依影片比例」). A button turns it the other way
/// by hand — a short drama framed in a landscape picture is still watched upright, filling the
/// screen (FB-163) — and the choice holds over the episodes after it.
struct VideoPlayerView: View {
    enum Content {
        /// A shelf book: its position is saved to the shelf.
        case shelf(UUID)
        /// A book played from its detail page without being shelved: position in memory only.
        case transient(ReadingBook)
        /// A source script's one link (`java.openVideoPlayer`).
        case link(VideoStream, title: String)
    }

    let content: Content
    let onClose: () -> Void

    @EnvironmentObject private var store: BookStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var controller: VideoPlaybackController?
    @State private var showsControls = true
    /// Bumped by every interaction; each one starts the controls' wait to hide again.
    @State private var interaction = 0
    @State private var showsEpisodes = false
    /// The time under the finger while the timeline is dragged.
    @State private var scrubTime: Double?
    /// A drag on the picture in progress.
    @State private var pan: VideoPan?
    @GestureState private var isDraggingPicture = false
    @State private var dragStart = Date.distantPast
    @State private var fillsScreen = false
    @State private var showsRotationControl = false
    /// Set once the person turns the window themselves: the picture's size no longer turns it.
    @State private var turnedByHand = false
    #if os(iOS)
    @State private var window = ReaderWindowReference()
    #endif

    var body: some View {
        ZStack {
            DSColor.videoPlayerBackground.ignoresSafeArea()
            if let controller {
                VideoPlayerLayerView(player: controller.player, fillsScreen: fillsScreen,
                                     onLayer: controller.attachPictureInPicture(to:))
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                GeometryReader { geometry in
                    ZStack {
                        gestureSurface(controller)
                        if showsControls {
                            controls(controller, isLandscape: geometry.size.width > geometry.size.height)
                                .transition(.opacity)
                        }
                        if controller.isLongPressing {
                            longPressBadge(controller.effectiveRate)
                        }
                        if let pan, pan.kind == .seek, let range = controller.seekableRange {
                            VideoSeekBadge(time: pan.value, end: range.upperBound, delta: pan.value - pan.origin)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .simultaneousGesture(pictureDrag(controller, size: geometry.size))
                    .overlay(alignment: .bottom) {
                        if showsControls {
                            bottomBar(controller)
                                .foregroundStyle(DSColor.textOnFixedFill)
                                .padding(.horizontal, DSSpacing.lg)
                                .padding(.vertical, DSSpacing.sm)
                        }
                    }
                }
            } else {
                ProgressView()
                    .tint(DSColor.textOnFixedFill)
            }
        }
        #if os(iOS)
        .readerWindowProbe(window)
        #endif
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(.hidden)
        .environment(\.colorScheme, .dark)
        .animation(DSAnimation.fast, value: showsControls)
        .task {
            guard controller == nil, let controller = makeController() else { return }
            self.controller = controller
            turn(to: .landscape)
            controller.start()
        }
        .onChange(of: controller?.pictureSize) { _, size in
            guard let size, !turnedByHand else { return }
            turn(to: size.height > size.width ? .portrait : .landscape)
        }
        // An inactivity timeout, not a wait for state: the controls get out of the picture's
        // way, as every video player's do.
        .task(id: controlsTimeout) {
            guard controlsTimeout.runs else { return }
            // convention-allow: timing-wait inactivity timeout that hides the controls
            try? await Task.sleep(for: DSAnimation.videoControlsAutoHide)
            guard !Task.isCancelled else { return }
            showsControls = false
        }
        // The video stopped by itself, over controls that may have hidden since: why it stopped,
        // and the button that plays it again, are on them.
        .onChange(of: controller?.phase) { _, phase in
            switch phase {
            case .failed, .ended: showsControls = true
            case .loading, .playing, .paused, nil: break
            }
        }
        .onChange(of: isDraggingPicture) { _, active in
            if !active, pan != nil {
                pan = nil
                scrubTime = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { controller?.saveProgress(force: true) }
        }
        // The picture's gesture surface is hidden from VoiceOver; the controls are all it can
        // reach, so they come back when it turns on over hidden ones.
        .onChange(of: voiceOverEnabled) { _, enabled in
            if enabled { showsControls = true }
        }
        .onDisappear {
            controller?.close()
            #if os(iOS)
            if turnsWindow { ReaderOrientationController.shared.restoreDefault(in: window.windowScene) }
            #endif
        }
        .sheet(isPresented: $showsEpisodes) {
            if let controller {
                VideoEpisodeSheet(
                    guide: controller.guide,
                    current: controller.chapterIndex,
                    title: controller.title(of:),
                    onSelect: { chapterIndex in
                        showsEpisodes = false
                        controller.play(chapterIndex: chapterIndex)
                    }
                )
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func makeController() -> VideoPlaybackController? {
        switch content {
        case .shelf(let id):
            store.readingBook(id: id).map { VideoPlaybackController(book: $0, store: store, persists: true) }
        case .transient(let book):
            VideoPlaybackController(book: book, store: store, persists: false)
        case .link(let stream, let title):
            VideoPlaybackController(link: stream, title: title)
        }
    }

    #if os(iOS)
    /// Whether the player turns its window: an iPhone's only. An iPad's window is the size the
    /// person made it, and turning the device is theirs.
    private var turnsWindow: Bool {
        window.windowScene?.traitCollection.userInterfaceIdiom == .phone
    }

    private func turn(to orientation: FixedLayoutOrientation) {
        window.withWindow { uiWindow in
            guard let scene = uiWindow.windowScene, scene.traitCollection.userInterfaceIdiom == .phone else { return }
            ReaderOrientationController.shared.request(orientation, in: scene)
            showsRotationControl = true
        }
    }
    #else
    private func turn(to orientation: FixedLayoutOrientation) {}
    #endif

    private func touched() {
        interaction += 1
    }

    private var controlsTimeout: VideoControlsTimeout {
        VideoControlsTimeout(
            interaction: interaction,
            isShown: showsControls,
            isPlaying: controller?.phase == .playing,
            // VoiceOver keeps the controls, as it cannot find a hidden one.
            isHeld: scrubTime != nil || showsEpisodes || voiceOverEnabled
        )
    }

    // MARK: Gestures

    /// Under the controls: a tap shows or hides them, a long press plays faster while held
    /// (legado-E), a swipe across seeks (FB-144), and a swipe up opens the episodes (plezy). Each
    /// has a control too: VoiceOver, which cannot reach the surface, keeps the labeled timeline.
    private func gestureSurface(_ controller: VideoPlaybackController) -> some View {
        VideoGestureSurface(
            isLocked: false,
            onTap: {
                showsControls.toggle()
                touched()
            },
            onLongPress: { controller.setLongPressing($0) },
            // Pinching is not wired in yet (0ac5df7a's pieces); a pinch does nothing.
            onPinch: { _ in }
        )
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// The picture and its overlaid transport buttons share this gesture. The timeline
    /// owns its separate slider drag in the overlay above them.
    private func pictureDrag(_ controller: VideoPlaybackController, size: CGSize) -> some Gesture {
        DragGesture()
            .updating($isDraggingPicture) { _, active, _ in active = true }
            .onChanged { drag in
                guard !controller.isLongPressing else { return }
                if pan == nil {
                    let kind = VideoPanKind(start: drag.startLocation, translation: drag.translation, in: size)
                    guard kind != .seek || controller.seekableRange != nil else { return }
                    dragStart = drag.time
                    pan = VideoPan(kind: kind, origin: controller.currentTime, value: controller.currentTime)
                    touched()
                }
                if var current = pan, current.kind == .seek, let range = controller.seekableRange {
                    current.value = VideoPan.seekTime(origin: current.origin, translation: drag.translation.width,
                                                      width: size.width, in: range)
                    pan = current
                    scrubTime = current.value
                }
            }
            .onEnded { drag in
                guard let finished = pan else { return }
                if finished.kind == .seek, let range = controller.seekableRange {
                    controller.seek(to: VideoPan.releaseTime(origin: finished.origin, translation: drag.translation.width,
                        width: size.width, elapsed: drag.time.timeIntervalSince(dragStart), in: range))
                } else if finished.kind != .seek, hasEpisodes(controller), drag.translation.height < -DSLayout.videoSwipeThreshold {
                    showsEpisodes = true
                }
                pan = nil
                scrubTime = nil
                touched()
            }
    }

    /// The speed the long press actually plays at: 2× on a stream (`VideoPlaybackRate`).
    private func longPressBadge(_ rate: Float) -> some View {
        VStack {
            Label(VideoPlayerFormat.rate(rate), systemImage: "forward.fill")
                .font(DSFont.subheadline.weight(.semibold))
                .foregroundStyle(DSColor.textOnFixedFill)
                .padding(.horizontal, DSSpacing.md)
                .padding(.vertical, DSSpacing.xs)
                .background(DSColor.videoControlScrim, in: Capsule())
                .padding(.top, DSSpacing.xl)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(localized("倍速"))
                .accessibilityValue(VideoPlayerFormat.rate(rate))
            Spacer()
        }
        .allowsHitTesting(false)
    }

    // MARK: Controls

    private func controls(_ controller: VideoPlaybackController, isLandscape: Bool) -> some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: DSColor.videoControlScrim, location: 0),
                    .init(color: .clear, location: 0.3),
                    .init(color: .clear, location: 0.7),
                    .init(color: DSColor.videoControlScrim, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar(controller, isLandscape: isLandscape)
                Spacer()
            }
            .padding(.horizontal, DSSpacing.lg)
            .padding(.vertical, DSSpacing.sm)
            // A swipe across puts its time badge where the transport row sits.
            if pan?.kind != .seek {
                centerControls(controller)
            }
        }
        .foregroundStyle(DSColor.textOnFixedFill)
    }

    private func topBar(_ controller: VideoPlaybackController, isLandscape: Bool) -> some View {
        HStack(spacing: DSSpacing.md) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(DSFont.toolbarIconLarge)
                    .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
            }
            .accessibilityLabel(localized("關閉"))
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(controller.book.title)
                    .font(DSFont.headline)
                    .lineLimit(1)
                Text(subtitle(controller))
                    .font(DSFont.caption)
                    .opacity(DSLayout.cardSecondaryTextOpacity)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            speedMenu(controller)
            // The system's button names itself to VoiceOver.
            AirPlayButton()
                .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
            Button {
                fillsScreen.toggle()
                touched()
            } label: {
                Image(systemName: fillsScreen
                      ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(DSFont.toolbarIcon)
                    .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
            }
            .accessibilityLabel(fillsScreen ? localized("完整畫面") : localized("填滿螢幕"))
            if showsRotationControl {
                rotateButton(toPortrait: isLandscape)
            }
            if hasEpisodes(controller) {
                Button {
                    showsEpisodes = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(DSFont.toolbarIcon)
                        .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
                }
                .accessibilityLabel(localized("選集"))
            }
        }
    }

    /// Turns an iPhone's window the other way and keeps it there (FB-163).
    private func rotateButton(toPortrait: Bool) -> some View {
        return Button {
            turnedByHand = true
            turn(to: toPortrait ? .portrait : .landscape)
            touched()
        } label: {
            Image(systemName: toPortrait ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
                .font(DSFont.toolbarIcon)
                .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
        }
        .accessibilityLabel(toPortrait ? localized("轉為直向") : localized("轉為橫向"))
    }

    /// A script's single link has no episodes to choose from.
    private func hasEpisodes(_ controller: VideoPlaybackController) -> Bool {
        controller.hasNext || controller.hasPrevious
    }

    private func subtitle(_ controller: VideoPlaybackController) -> String {
        let episode = controller.episodeTitle
        guard let route = controller.route?.title, controller.guide.routes.count > 1 else { return episode }
        return "\(route) · \(episode)"
    }

    private func speedMenu(_ controller: VideoPlaybackController) -> some View {
        Menu {
            Section {
                Picker(localized("倍速"), selection: Binding(
                    get: { controller.playingRate },
                    set: { controller.setRate($0); touched() }
                )) {
                    ForEach(controller.offeredRates, id: \.self) { rate in
                        Text(VideoPlayerFormat.rate(rate)).tag(rate)
                    }
                }
            } header: {
                if controller.isStream != false {
                    Text(localized("串流影片最快 2×，再快會沒有聲音"))
                }
            }
        } label: {
            Text(VideoPlayerFormat.rate(controller.playingRate))
                .font(DSFont.subheadline.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: DSLayout.minimumTapTarget, minHeight: DSLayout.minimumTapTarget)
        }
        .accessibilityLabel(localized("倍速"))
        .accessibilityValue(VideoPlayerFormat.rate(controller.playingRate))
    }

    private func centerControls(_ controller: VideoPlaybackController) -> some View {
        HStack(spacing: DSSpacing.xxl) {
            Button(action: { controller.playPrevious(); touched() }) {
                Image(systemName: "backward.end.fill")
                    .font(DSFont.title2)
                    .frame(width: DSLayout.videoCenterControlSide, height: DSLayout.videoCenterControlSide)
            }
            .disabled(!controller.hasPrevious)
            .accessibilityLabel(localized("上一集"))
            playPauseButton(controller)
            Button(action: { controller.playNext(); touched() }) {
                Image(systemName: "forward.end.fill")
                    .font(DSFont.title2)
                    .frame(width: DSLayout.videoCenterControlSide, height: DSLayout.videoCenterControlSide)
            }
            .disabled(!controller.hasNext)
            .accessibilityLabel(localized("下一集"))
        }
    }

    @ViewBuilder
    private func playPauseButton(_ controller: VideoPlaybackController) -> some View {
        switch controller.phase {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .tint(DSColor.textOnFixedFill)
                .frame(width: DSLayout.videoCenterControlSide, height: DSLayout.videoCenterControlSide)
        case .failed(let message):
            VStack(spacing: DSSpacing.sm) {
                Text(message)
                    .font(DSFont.subheadline)
                    .multilineTextAlignment(.center)
                Button(localized("重試")) { controller.retry() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: DSLayout.readableListWidth)
        default:
            Button(action: { controller.togglePlayPause(); touched() }) {
                Image(systemName: playSymbol(controller.phase))
                    .font(DSFont.largeTitle)
                    .frame(width: DSLayout.videoCenterControlSide, height: DSLayout.videoCenterControlSide)
            }
            .accessibilityLabel(controller.phase == .playing ? localized("暫停") : localized("播放"))
        }
    }

    private func playSymbol(_ phase: VideoPlaybackController.Phase) -> String {
        switch phase {
        case .playing: "pause.fill"
        case .ended: "arrow.counterclockwise"
        default: "play.fill"
        }
    }

    private func bottomBar(_ controller: VideoPlaybackController) -> some View {
        VideoTimelineBar(
            shown: scrubTime ?? controller.currentTime,
            end: controller.seekableRange?.upperBound ?? controller.duration,
            range: controller.seekableRange,
            onScrub: { time in
                if scrubTime == nil || time == nil { touched() }
                scrubTime = time
            },
            onSeek: { time in
                controller.seek(to: time)
                scrubTime = nil
                touched()
            },
            onSkip: { seconds in
                controller.skip(by: seconds)
                touched()
            }
        )
    }
}

// MARK: - Hiding the controls

/// What the controls' wait to hide depends on, and the identity of the task that waits: a change to
/// any of it starts the wait again. Playback starting is one, so a video nobody touches — just
/// opened, or on to its next episode — loses its controls as one that was touched does (FB-372).
struct VideoControlsTimeout: Equatable {
    /// Counts the touches.
    var interaction: Int
    var isShown: Bool
    var isPlaying: Bool
    /// Something still needs the controls: a drag on the timeline, 選集 open over them, VoiceOver.
    var isHeld: Bool

    /// Whether the controls hide once the wait is over.
    var runs: Bool { isShown && isPlaying && !isHeld }
}

// MARK: - Timeline

/// 播放進度 under the picture: the timeline and its two times.
///
/// A `ScrubSlider`, not SwiftUI's `Slider` (FB-175): on iOS 27.2 the `Slider` opened one editing
/// session on the first drag and never closed it, so `onEditingChanged(false)` never came and no
/// drag ever sought — the times showed the finger's while the picture played on.
struct VideoTimelineBar: View {
    /// The thumb's time: the finger's while it drags, the player's otherwise.
    let shown: Double
    let end: Double
    /// Where the timeline can seek; nil while nothing is seekable.
    let range: ClosedRange<Double>?
    /// The time under the finger; nil once the drag is cancelled.
    let onScrub: (Double?) -> Void
    /// The time the finger was lifted at.
    let onSeek: (Double) -> Void
    /// VoiceOver's swipe up / down: seconds to move by.
    let onSkip: (Double) -> Void

    var body: some View {
        VStack(spacing: DSSpacing.xxs) {
            HStack(spacing: DSSpacing.sm) {
                skipButton(forward: false)
                ScrubSlider(
                    value: shown,
                    bounds: range ?? 0...max(shown, 1),
                    tint: DSColor.accent,
                    onScrub: onScrub,
                    onCommit: onSeek,
                    onIncrement: { onSkip(VideoPan.jumpSeconds) },
                    onDecrement: { onSkip(-VideoPan.jumpSeconds) }
                )
                // Disabled only while nothing is seekable — a live stream with no window, or one
                // still loading. A playlist with no duration still seeks in its seekable ranges.
                .disabled(range == nil)
                .accessibilityLabel(localized("播放進度"))
                .accessibilityValue(VideoPlayerFormat.position(shown, of: end))
                skipButton(forward: true)
            }
            HStack {
                Text(VideoPlayerFormat.time(shown))
                Spacer()
                Text(VideoPlayerFormat.time(end))
            }
            .font(DSFont.caption.monospacedDigit())
            .opacity(DSLayout.cardSecondaryTextOpacity)
            .accessibilityHidden(true)
        }
    }
    private func skipButton(forward: Bool) -> some View {
        Button {
            onSkip(forward ? VideoPan.jumpSeconds : -VideoPan.jumpSeconds)
        } label: {
            Image(systemName: forward ? "goforward.10" : "gobackward.10")
                .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
        }
        .disabled(range == nil)
        .accessibilityLabel(forward ? localized("快轉 10 秒") : localized("倒退 10 秒"))
    }

}

#Preview {
    var book = ReadingBook(title: "示範短劇", author: "", contentFilename: "")
    book.isOnline = true
    book.contentPipelineKind = .video
    book.onlineChapters = [
        OnlineChapterRef(index: 0, title: "第1集", url: "https://example.com/1.m3u8"),
        OnlineChapterRef(index: 1, title: "第2集", url: "https://example.com/2.m3u8"),
    ]
    return VideoPlayerView(content: .transient(book), onClose: {})
        .environmentObject(BookStore())
}

#Preview("Timeline") {
    @Previewable @State var time = 93.0
    @Previewable @State var scrub: Double?
    ZStack {
        DSColor.videoPlayerBackground.ignoresSafeArea()
        VideoTimelineBar(
            shown: scrub ?? time, end: 531, range: 0...531,
            onScrub: { scrub = $0 },
            onSeek: { time = $0; scrub = nil },
            onSkip: { time = min(531, max(0, time + $0)) }
        )
        .foregroundStyle(DSColor.textOnFixedFill)
        .padding(DSSpacing.lg)
    }
}

#Preview("Seek badge") {
    ZStack {
        DSColor.videoPlayerBackground.ignoresSafeArea()
        VideoSeekBadge(time: 754, end: 2700, delta: 65)
    }
}

// MARK: - Seek badge

/// Where a swipe across the picture will land: 「12:34 / 45:00」 over how far it moves.
struct VideoSeekBadge: View {
    let time: Double
    let end: Double
    let delta: Double

    var body: some View {
        VStack(spacing: DSSpacing.xxs) {
            Text("\(VideoPlayerFormat.time(time)) / \(VideoPlayerFormat.time(end))")
                .font(DSFont.title3.weight(.semibold))
            Text(VideoPlayerFormat.delta(delta))
                .font(DSFont.subheadline)
                .opacity(DSLayout.cardSecondaryTextOpacity)
        }
        .monospacedDigit()
        .foregroundStyle(DSColor.textOnFixedFill)
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.sm)
        .background(DSColor.videoControlScrim, in: RoundedRectangle(cornerRadius: DSRadius.md))
        .allowsHitTesting(false)
        // The surface that drives it is hidden from VoiceOver, whose timeline announces itself.
        .accessibilityHidden(true)
    }
}

// MARK: - Formatting

@MainActor
enum VideoPlayerFormat {
    static func time(_ seconds: Double) -> String {
        AudiobookReaderView.formatTime(seconds)
    }

    /// How far a swipe moves: 「+1:05」, 「−0:30」.
    static func delta(_ seconds: Double) -> String {
        (seconds < 0 ? "−" : "+") + time(abs(seconds))
    }

    static func rate(_ rate: Float) -> String {
        AudiobookReaderView.rateLabel(rate)
    }

    /// The timeline's VoiceOver value: where it is, of how long.
    static func position(_ seconds: Double, of duration: Double) -> String {
        guard duration > 0 else { return time(seconds) }
        return String(format: localized("%1$@，共 %2$@"), time(seconds), time(duration))
    }
}

// MARK: - Picture

/// The picture: an `AVPlayerLayer`, so the controls over it are ours (彈幕 and the episode
/// list have no place in `AVPlayerViewController`).
#if os(iOS)
struct VideoPlayerLayerView: PlatformViewRepresentable {
    let player: AVPlayer
    let fillsScreen: Bool
    /// Hands over the layer once, for Picture in Picture.
    var onLayer: @MainActor (AVPlayerLayer) -> Void = { _ in }

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.backgroundColor = PlatformColor(DSColor.videoPlayerBackground)
        view.playerLayer.player = player
        onLayer(view.playerLayer)
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        view.playerLayer.videoGravity = fillsScreen ? .resizeAspectFill : .resizeAspect
    }
}

#else
struct VideoPlayerLayerView: PlatformViewRepresentable {
    let player: AVPlayer
    let fillsScreen: Bool
    /// Hands over the layer once, for Picture in Picture.
    var onLayer: @MainActor (AVPlayerLayer) -> Void = { _ in }

    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()

        override func makeBackingLayer() -> CALayer { playerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.wantsLayer = true
        view.playerLayer.backgroundColor = PlatformColor(DSColor.videoPlayerBackground).cgColor
        view.playerLayer.player = player
        onLayer(view.playerLayer)
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        view.playerLayer.videoGravity = fillsScreen ? .resizeAspectFill : .resizeAspect
    }
}
#endif

/// The system's AirPlay route button.
private struct AirPlayButton: PlatformViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        #if os(iOS)
        view.tintColor = PlatformColor(DSColor.textOnFixedFill)
        view.prioritizesVideoDevices = true
        #else
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(PlatformColor(DSColor.textOnFixedFill), for: .normal)
        #endif
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
