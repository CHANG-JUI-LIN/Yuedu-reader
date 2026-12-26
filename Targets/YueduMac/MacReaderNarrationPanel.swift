//
//  MacReaderNarrationPanel.swift
//  Yuedu Mac
//

import SwiftUI

/// 語音朗讀's controls, from the toolbar while the book is read aloud: the iPhone's own panel.
struct MacReaderNarrationPanel: View {
    let reader: MacReaderSession
    let narrator: MacReaderNarrator

    private static let size = CGSize(width: 400, height: 520)

    var body: some View {
        let assistant = reader.assistant
        let current = narrator.chapter ?? reader.position.spineIndex
        TTSPanelView(
            tts: narrator.tts,
            chapters: reader.contents,
            currentChapterID: reader.contentsEntry(at: narrator.spoken?.start ?? .chapterStart(current))?.id,
            currentReaderChapterIndex: reader.position.spineIndex,
            activeTTSChapterIndex: narrator.chapter,
            canGoNextChapter: narrator.hasNextChapter,
            activeChapterTitle: narrator.chapterTitle,
            coverImage: BookCoverLoader.localImage(filename: reader.book?.coverImagePath),
            bookTitle: reader.title,
            bookAuthor: reader.book?.author ?? "",
            onPlayPause: narrator.playOrPause,
            onPreviousChapter: { narrator.readChapter(by: -1) },
            onNextChapter: { narrator.readChapter(by: 1) },
            onSelectChapter: { reader.readAloud(from: $0) },
            bookID: reader.sourceIdentity.bookID,
            castContext: narrator.cast,
            aiAdapter: assistant.adapter(),
            aiProgress: assistant.progress,
            onPreAnalyze: narrator.analyseAhead(count:),
            onCastChanged: narrator.castChanged
        )
        .frame(width: Self.size.width, height: Self.size.height)
        .task(id: narrator.castKey) { await narrator.loadCast() }
        .task { await assistant.prepare() }
    }
}

/// What the toolbar has while the book is read aloud: play or pause, and the panel.
struct MacReaderNarrationButton: View {
    let narrator: MacReaderNarrator

    var body: some View {
        let isPlaying = narrator.state == .playing
        Button(action: narrator.playOrPause) {
            Label(localized(isPlaying ? "暫停" : "播放"), systemImage: isPlaying ? "pause.fill" : "play.fill")
        }
        .help(localized(isPlaying ? "暫停" : "播放"))
    }
}

/// Over the page while the narration is elsewhere: back to it, or on from here.
struct MacReaderNarrationReturn: View {
    let reader: MacReaderSession
    let narrator: MacReaderNarrator

    var body: some View {
        if narrator.isActive, !narrator.isFollowed {
            HStack(spacing: DSSpacing.sm) {
                Button(action: narrator.goToSpoken) {
                    Label(localized("原進度"), systemImage: "arrow.uturn.backward")
                }
                .macPageChip()
                Button { narrator.read(reader.position) } label: {
                    Label(localized("從本章開始聽"), systemImage: "headphones")
                }
                .macPageChip()
            }
        }
    }
}
