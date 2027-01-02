import Testing
@testable import yuedu_app

/// FB-372: the controls hide a while after playback starts, not only after a touch.
@Suite("Video controls timeout")
struct VideoControlsTimeoutTests {
    private let playing = VideoControlsTimeout(interaction: 0, isShown: true, isPlaying: true, isHeld: false)

    @Test("playback starting begins the wait with no touch")
    func playbackStartBeginsTheWait() {
        var loading = playing
        loading.isPlaying = false
        #expect(!loading.runs)
        #expect(playing.runs)
        // The task waits under this identity: the same one would leave it ended.
        #expect(loading != playing)
    }

    @Test("a touch begins the wait again")
    func touchRestartsTheWait() {
        var touched = playing
        touched.interaction += 1
        #expect(touched.runs)
        #expect(touched != playing)
    }

    @Test("controls in use, or already hidden, are left as they are")
    func heldOrHiddenControlsStay() {
        var held = playing
        held.isHeld = true
        #expect(!held.runs)
        #expect(held != playing)
        var hidden = playing
        hidden.isShown = false
        #expect(!hidden.runs)
    }
}
