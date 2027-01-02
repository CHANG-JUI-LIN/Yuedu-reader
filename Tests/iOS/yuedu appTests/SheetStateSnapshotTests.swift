import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

/// The root cause behind 「開始驗證」 not responding the first time 書源驗證 opened.
///
/// 書源管理 set `pendingCheckSources` and `showCheckOptions = true` in one action, and the
/// `.sheet(isPresented:)` content read `pendingCheckSources.count` — state that `body`
/// never read. The probe below is that exact shape, next to the `.sheet(item:)` shape the
/// screen uses now. The reader's 搜尋書籍 from a selection had it too (FB-394).
@Suite(.serialized)
@MainActor
struct SheetStateSnapshotTests {
    @Test("sheet content that reads state body never reads sees the stale value first")
    func isPresentedSheetReadsStaleState() throws {
        let recorder = SheetProbeRecorder()
        let host = try WindowHost(IsPresentedSheetProbe(recorder: recorder))
        defer { host.tearDown() }

        try presentAndRecord(host: host, recorder: recorder)
        // The first presentation is built from the previous render: an empty payload —
        // 「將對 0 個書源」, and `.disabled(sourceCount == 0)` on 開始驗證.
        #expect(recorder.seenCounts.first == 0)
    }

    @Test("an item sheet receives the payload it was presented with")
    func itemSheetReadsItsPayload() throws {
        let recorder = SheetProbeRecorder()
        let host = try WindowHost(ItemSheetProbe(recorder: recorder))
        defer { host.tearDown() }

        try presentAndRecord(host: host, recorder: recorder)
        #expect(recorder.seenCounts.first == 3)
    }

    /// AI 助手's sheet counts on this: the selection it opened with is replaced once it is found in
    /// the gathered source text, while the sheet is up.
    @Test("an item changed under the same id reaches the open sheet, which stays the same sheet")
    func itemSheetFollowsItsPayload() throws {
        let recorder = SheetProbeRecorder()
        let host = try WindowHost(ItemSheetProbe(recorder: recorder))
        defer { host.tearDown() }

        try presentAndRecord(host: host, recorder: recorder)
        let sheet = try #require(host.controller.presentedViewController)
        let change = try #require(recorder.change)
        change()
        let deadline = Date(timeIntervalSinceNow: 5)
        while recorder.seenCounts.count < 2, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        #expect(recorder.seenCounts == [3, 4])
        #expect(host.controller.presentedViewController === sheet)
        #expect(!sheet.isBeingDismissed)
    }

    private func presentAndRecord(host: WindowHost, recorder: SheetProbeRecorder) throws {
        host.pump(seconds: 0.2)
        let trigger = try #require(recorder.trigger)
        // What the menu button's action did: set the payload and present, in one action.
        trigger()
        let deadline = Date(timeIntervalSinceNow: 5)
        while recorder.seenCounts.isEmpty, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }
}

@MainActor
final class SheetProbeRecorder {
    var trigger: (() -> Void)?
    /// Changes the presented payload without giving it a new id.
    var change: (() -> Void)?
    var seenCounts: [Int] = []
}

/// 書源管理's old shape.
private struct IsPresentedSheetProbe: View {
    let recorder: SheetProbeRecorder
    @State private var showSheet = false
    @State private var pendingSources: [Int] = []

    var body: some View {
        Color.clear
            .onAppear {
                recorder.trigger = {
                    pendingSources = [1, 2, 3]
                    showSheet = true
                }
            }
            .sheet(isPresented: $showSheet) {
                SheetProbeContent(count: pendingSources.count, recorder: recorder)
            }
    }
}

/// The shape 書源管理 uses now.
private struct ItemSheetProbe: View {
    private struct Payload: Identifiable {
        let id = UUID()
        var sources: [Int]
    }

    let recorder: SheetProbeRecorder
    @State private var pending: Payload?

    var body: some View {
        Color.clear
            .onAppear {
                recorder.trigger = {
                    pending = Payload(sources: [1, 2, 3])
                }
                recorder.change = { pending?.sources.append(4) }
            }
            .sheet(item: $pending) { payload in
                SheetProbeContent(count: payload.sources.count, recorder: recorder)
            }
    }
}

private struct SheetProbeContent: View {
    let count: Int
    let recorder: SheetProbeRecorder

    var body: some View {
        Text("\(count)")
            .onAppear { recorder.seenCounts.append(count) }
            .onChange(of: count) { _, count in recorder.seenCounts.append(count) }
    }
}
