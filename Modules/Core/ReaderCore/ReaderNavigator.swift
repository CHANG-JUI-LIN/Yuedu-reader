import Combine
import CoreGraphics
import Foundation

// MARK: - Page Direction

enum PageDirection {
    case prev
    case next
}

// MARK: - Page Turn Command

/// Explicit page-turn intent (tap zones, volume keys). Carried as a SwiftUI value
/// into the paged representable, which executes it exactly once (tracked by
/// `version`). This replaces the old implicit channel where the executor compared
/// the `currentPage` binding against the visible page and issued "correction"
/// transitions — the mechanism behind the oscillation bug family. The binding is
/// display output only; commands and the Navigator-owned external target are the
/// only inputs that move pages.
///
/// A turn is one step — a page, or a spread — not a destination. The executor takes
/// it from where the reader really is: the page on screen, or the page a turn still
/// playing is headed for, numbered by the pagination live when it runs. A destination
/// computed at the tap could disagree with the page on screen — the binding lags a
/// swipe, a chapter landing renumbers every page after it — and the executor set a
/// target that was not the visible page's neighbour without animation: the 仿真 curl
/// lost its animation, or the reader jumped to a page it never asked for. Jumps
/// (目錄, the progress slider) are the external target's path, never a command.
struct ReaderPageTurnCommand: Equatable {
    enum Step: Equatable {
        case forward
        case backward
    }

    let step: Step
    let animated: Bool
    let version: UInt
    /// 自動閱讀 asked for this turn and is holding its reveal over the page until the
    /// executor answers that the turn landed or was refused (`AutoReadController`).
    var isAutoRead = false
}

// MARK: - TransitionToken

@MainActor
final class TransitionToken: Identifiable {
    let id = UUID()
    let createdAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private(set) var isSettled = false

    private static let watchdogTimeout: CFAbsoluteTime = 2.5

    func settle() {
        isSettled = true
    }

    var hasTimedOut: Bool {
        !isSettled && (CFAbsoluteTimeGetCurrent() - createdAt) >= Self.watchdogTimeout
    }
}

// MARK: - ReaderNavigator

@MainActor
final class ReaderNavigator: ObservableObject {
    @Published private(set) var sessionStore: ReaderSessionStore

    private let positionStore: (any ReadingPositionStore)?
    private let bookId: String
    private var saveTask: Task<Void, Never>?
    /// How the reader came to what is not saved yet: the next save says so, whichever
    /// position it carries by then. A choice outlasts the pages settled after it.
    private var unsavedArrival = ReadingPositionArrival.resting
    private let debounceInterval: UInt64 = 300_000_000

    // In-flight transition tracking
    private(set) var externalTargetPosition: CoreTextReadingPosition?
    /// The offset space every place saved for this book is stamped with
    /// (`ReadingBook.currentOffsetSpace`), set once the reader knows how the book is laid out.
    var offsetSpace: Int?
    private(set) var inFlightToken: TransitionToken?
    private var pendingTarget: CoreTextReadingPosition?

    init(
        initialState: ReaderPresentationState,
        positionStore: (any ReadingPositionStore)? = nil,
        bookId: String
    ) {
        self.sessionStore = ReaderSessionStore(initialState: initialState)
        self.positionStore = positionStore
        self.bookId = bookId
    }

    var state: ReaderPresentationState {
        sessionStore.state
    }

    var currentLocation: CoreTextReadingPosition {
        state.location.coreTextPosition
    }

    // MARK: - Unified Navigation API

    /// The single entry point for all programmatic navigation.
    /// Sets the external target and triggers the caller to execute the transition.
    func go(to position: CoreTextReadingPosition) {
        issueToken()
        externalTargetPosition = position
    }

    /// Page turn intent. Stores the target; the UI layer executes the PVC transition.
    func turnPage(_ direction: PageDirection) {
        // Direction is resolved into a concrete page by the PVC layer.
        // Navigator tracks the in-flight token so the coordinator can match events.
        issueToken()
    }

    /// Called when the user begins an interactive gesture (drag/pan on PVC).
    func handleGestureWillBegin() {
        issueToken()
    }

    /// Called when an interactive gesture settles on a page.
    func handleGestureSettled(at position: CoreTextReadingPosition) {
        settleCurrentToken()
        externalTargetPosition = nil
        move(to: ReaderLocation(position, source: .settledPage))
    }

    /// Called when a programmatic transition completes.
    func notifyTransitionCompleted(at position: CoreTextReadingPosition) {
        settleCurrentToken()
        if externalTargetPosition != nil,
           position.spineIndex == externalTargetPosition?.spineIndex,
           position.charOffset == externalTargetPosition?.charOffset {
            externalTargetPosition = nil
        }
        move(to: ReaderLocation(position, source: .settledPage))
    }

    /// Check watchdog and force-settle if the current token has timed out.
    /// Returns true if a forced settle occurred.
    func checkWatchdog() -> Bool {
        guard let token = inFlightToken, token.hasTimedOut else { return false }
        AppLogger.render("⟐ pageTurn watchdog navigator token=\(token.id) timeout — forcing settle")
        settleCurrentToken()
        externalTargetPosition = nil
        return true
    }

    // MARK: - Existing APIs (delegated to sessionStore)

    @discardableResult
    func restore() async -> ReaderLocation {
        guard let positionStore,
              let saved = await positionStore.load(for: bookId) else {
            return state.location
        }
        let location = ReaderLocation(saved, source: .restored)
        sessionStore.move(to: location)
        return location
    }

    @discardableResult
    func restoreSync() -> ReaderLocation {
        guard let positionStore,
              let saved = positionStore.loadSync(for: bookId) else {
            return state.location
        }
        let location = ReaderLocation(saved, source: .restored)
        sessionStore.move(to: location)
        return location
    }

    func settle(
        at position: CoreTextReadingPosition,
        pageIndex: Int?,
        totalPages: Int?,
        persist: Bool = true
    ) {
        move(
            to: location(
                for: position,
                source: .settledPage,
                pageIndex: pageIndex,
                totalPages: totalPages
            ),
            persist: persist
        )
    }

    func jump(
        to position: CoreTextReadingPosition,
        pageIndex: Int? = nil,
        totalPages: Int? = nil,
        isEstimated: Bool = false
    ) {
        move(
            to: location(
                for: position,
                source: .jump,
                pageIndex: pageIndex,
                totalPages: totalPages,
                isEstimated: isEstimated
            )
        )
    }

    func switchMode(to position: CoreTextReadingPosition) {
        move(to: ReaderLocation(position, source: .modeSwitch))
    }

    func scrollCommit(to position: CoreTextReadingPosition) {
        move(to: ReaderLocation(position, source: .scrollCommit))
    }

    func internalLink(to position: CoreTextReadingPosition, pageIndex: Int?, totalPages: Int?) {
        move(
            to: location(
                for: position,
                source: .internalLink,
                pageIndex: pageIndex,
                totalPages: totalPages
            )
        )
    }

    func restore(to position: CoreTextReadingPosition, pageIndex: Int? = nil, totalPages: Int? = nil, isEstimated: Bool = false) {
        move(
            to: location(
                for: position,
                source: .restored,
                pageIndex: pageIndex,
                totalPages: totalPages,
                isEstimated: isEstimated
            ),
            persist: false
        )
    }

    func updateAppearance(_ appearance: ReaderAppearance) {
        sessionStore.updateAppearance(appearance)
    }

    func updateViewport(_ size: CGSize) {
        sessionStore.updateViewport(size)
    }

    func updateDirection(_ direction: ReaderReadingDirection) {
        sessionStore.updateDirection(direction)
    }

    func switchPagingStyle(_ style: ReaderPagingStyle) {
        sessionStore.switchPagingStyle(style)
    }

    func updateSpreadMode(_ spreadMode: ReaderSpreadMode) {
        sessionStore.updateSpreadMode(spreadMode)
    }

    func flush() async {
        saveTask?.cancel()
        guard let positionStore else { return }
        // With the arrival the moves since the last save left, not one read off the
        // location: a page laid out again reports itself settled, and nobody turned it.
        await save(state.location.coreTextPosition, to: positionStore)
        await positionStore.flush(for: bookId)
    }

    func clearExternalTarget() {
        externalTargetPosition = nil
    }

    // MARK: - Private

    private func issueToken() {
        if let token = inFlightToken, !token.isSettled {
            // Previous transition still in-flight. Let the old token be;
            // the new token takes over. If the old one times out, watchdog
            // will ignore it since it's no longer current.
        }
        inFlightToken = TransitionToken()
        pendingTarget = nil
    }

    private func settleCurrentToken() {
        inFlightToken?.settle()
        inFlightToken = nil
        pendingTarget = nil
    }

    private func move(to location: ReaderLocation, persist: Bool = true) {
        sessionStore.move(to: location)
        guard persist, let positionStore else { return }
        saveTask?.cancel()
        note(location.source)
        let position = location.coreTextPosition
        saveTask = Task {
            // convention-allow: timing-wait debounce: coalesces position saves while the reader moves
            try? await Task.sleep(nanoseconds: debounceInterval)
            guard !Task.isCancelled else { return }
            await save(position, to: positionStore)
        }
    }

    /// A restore and a mode switch put the reader where they already were.
    private func note(_ source: ReaderLocation.Source?) {
        switch source {
        case .jump, .internalLink, .placeholder: unsavedArrival = .chosen
        case .settledPage, .scrollCommit: if unsavedArrival == .resting { unsavedArrival = .read }
        // No source: the location the session was made with.
        case .restored, .modeSwitch, nil: break
        }
    }

    private func save(_ position: CoreTextReadingPosition, to positionStore: any ReadingPositionStore) async {
        let arrival = unsavedArrival
        unsavedArrival = .resting
        await positionStore.save(position, for: bookId, arrival: arrival, offsetSpace: offsetSpace)
    }

    private func location(
        for position: CoreTextReadingPosition,
        source: ReaderLocation.Source,
        pageIndex: Int?,
        totalPages: Int?,
        isEstimated: Bool = false
    ) -> ReaderLocation {
        let fraction: Double?
        if let pageIndex, let totalPages, totalPages > 1 {
            fraction = Double(pageIndex) / Double(totalPages - 1)
        } else {
            fraction = nil
        }
        return ReaderLocation(
            position,
            source: source,
            isEstimated: isEstimated,
            progression: ReaderLocation.Progression(
                pageIndex: pageIndex,
                totalPages: totalPages,
                fraction: fraction
            )
        )
    }
}
