//
//  MacSidebar.swift
//  Yuedu Mac
//
//  The main window's sidebar (Technotes/MacLayout-2026-12-16.md §4.2): 探索; the shelf's
//  書籍類型 (only the kinds it holds; 全部類型 always) and its 分組; 資源庫's sections (only the
//  ones with something in them); and at the bottom what plays and 帳號. Books dragged off the
//  shelf onto a group join it; a group's right-click renames or dissolves it, as its ••• does on
//  iOS.
//

import SwiftUI

struct MacSidebar: View {
    @EnvironmentObject private var library: BookStore
    @Environment(MacMainModel.self) private var model
    @ObservedObject private var connections = RemoteLibraryConnectionStore.shared
    @ObservedObject private var exploreTab = ExploreTabModel.shared
    @ObservedObject private var rss = RSSStore.shared
    @State private var groupToRename: String?
    @State private var newName = ""
    @State private var groupToDissolve: String?

    var body: some View {
        let shelf = library.books
        List(selection: selection) {
            Label(localized("探索"), systemImage: "safari")
                .tag(MacSidebarItem.explore)
            Section(localized("書架")) {
                ForEach(BookshelfScope.categories(for: shelf)) { category in
                    Label(category.title, systemImage: category.systemImage)
                        .tag(MacSidebarItem.shelf(.category(category)))
                }
            }
            groupSection
            librarySection
        }
        .navigationSplitViewColumnWidth(min: DSLayout.macSidebarMinWidth, ideal: DSLayout.macSidebarIdealWidth)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                MacNowPlayingBar()
                if MacFirebase.hasProject {
                    Divider()
                    MacAccountButton()
                }
            }
        }
        // The row's last book went, or its last library: the sidebar no longer lists it.
        .onChange(of: listed, initial: true) { _, listed in
            if listed != model.selection { model.selection = listed }
        }
        .alert(
            localized("重命名分組"),
            isPresented: Binding(get: { groupToRename != nil }, set: { if !$0 { groupToRename = nil } })
        ) {
            TextField(localized("分組名稱"), text: $newName)
            Button(localized("確定")) { rename() }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(localized("取消"), role: .cancel) {}
        }
        .confirmationDialog(
            String(format: localized("解散「%@」？"), groupToDissolve ?? ""),
            isPresented: Binding(get: { groupToDissolve != nil }, set: { if !$0 { groupToDissolve = nil } }),
            titleVisibility: .visible
        ) {
            Button(localized("解散分組"), role: .destructive) {
                if let group = groupToDissolve { library.dissolveGroup(group) }
            }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            Text(localized("書會留在書架上，不再屬於任何分組。"))
        }
    }

    /// The row lit up: none while the search page is up. A click on the sidebar's empty space
    /// keeps the row it had; one on the lit row while searching leaves the search.
    private var selection: Binding<MacSidebarItem?> {
        Binding(
            get: { model.showsSearch || !model.search.text.isEmpty ? nil : model.selection },
            set: { if let item = $0 { model.select(item) } }
        )
    }

    /// The selection while the sidebar lists it, else the row that takes its place.
    private var listed: MacSidebarItem {
        switch model.selection {
        case .shelf(let scope): .shelf(scope.stillListed(in: library.books))
        case .library(.remoteLibraries) where connections.connections.isEmpty: .explore
        case .library(.sources) where exploreTab.isLoaded && !exploreTab.hasSources: .explore
        default: model.selection
        }
    }

    @ViewBuilder
    private var groupSection: some View {
        let groups = library.allGroups
        if !groups.isEmpty {
            Section(localized("分組")) {
                ForEach(groups, id: \.self) { group in
                    Label(group, systemImage: "folder")
                        .tag(MacSidebarItem.shelf(.group(group)))
                        .dropDestination(for: String.self) { items, _ in
                            let books = MacShelfDrag.books(in: items)
                            guard !books.isEmpty else { return false }
                            library.setGroups(Dictionary(books.map { ($0, group) }, uniquingKeysWith: { first, _ in first }))
                            return true
                        }
                        .contextMenu {
                            Button(localized("重命名分組")) {
                                newName = group
                                groupToRename = group
                            }
                            Button(localized("解散分組"), role: .destructive) { groupToDissolve = group }
                        }
                }
            }
        }
    }

    private var librarySection: some View {
        Section(localized("資源庫")) {
            if exploreTab.hasSources {
                Label(LibraryTabRoot.Part.sources.title, systemImage: "books.vertical.fill")
                    .tag(MacSidebarItem.library(.sources))
            }
            Label(LibraryTabRoot.Part.modules.title, systemImage: "puzzlepiece.extension")
                .tag(MacSidebarItem.library(.modules))
            Label(localized("RSS 訂閱"), systemImage: "newspaper")
                .badge(rss.totalUnreadCount())
                .tag(MacSidebarItem.subscriptions)
            if !connections.connections.isEmpty {
                Label(LibraryTabRoot.Part.remoteLibraries.title, systemImage: "server.rack")
                    .tag(MacSidebarItem.library(.remoteLibraries))
            }
        }
    }

    /// The group keeps its row in the sidebar under its new name: a name another group has merges
    /// the two (`BookStore.renameGroup`).
    private func rename() {
        guard let group = groupToRename else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        library.renameGroup(group, to: name)
        if model.selection == .shelf(.group(group)) { model.selection = .shelf(.group(name)) }
    }
}

/// 帳號 at the sidebar's bottom left, where Apple Books has it.
private struct MacAccountButton: View {
    @Environment(MacMainModel.self) private var model
    @Bindable private var gs = GlobalSettings.shared

    var body: some View {
        Button { model.showsAccount = true } label: {
            HStack(spacing: DSSpacing.sm) {
                AccountAvatarView(size: DSLayout.macSidebarAvatarSize)
                Text(name)
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DSSpacing.md)
            .padding(.vertical, DSSpacing.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(gs.isLoggedIn ? "\(localized("帳號")), \(name)" : name)
    }

    private var name: String {
        guard gs.isLoggedIn else { return localized("登入") }
        return gs.accountDisplayName.isEmpty ? localized("已登入") : gs.accountDisplayName
    }
}

/// What plays on with its page closed: an audiobook, or the narration of a book whose window is
/// closed. A click opens the player, or the book where it is being read.
private struct MacNowPlayingBar: View {
    @ObservedObject private var hub = NowPlayingHub.shared

    var body: some View {
        if isShown {
            Divider()
            HStack(spacing: DSSpacing.sm) {
                Button(action: open) {
                    HStack(spacing: DSSpacing.sm) {
                        cover
                        VStack(alignment: .leading, spacing: 0) {
                            Text(hub.coverTitle.isEmpty ? hub.title : hub.coverTitle)
                                .font(DSFont.subheadline)
                                .foregroundStyle(DSColor.textPrimary)
                            if !hub.title.isEmpty, hub.title != hub.coverTitle {
                                Text(hub.title)
                                    .font(DSFont.caption)
                                    .foregroundStyle(DSColor.textSecondary)
                            }
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(localized(hub.source == .tts ? "打開這本書到正在朗讀的地方" : "打開播放控制面板"))
                Button { hub.togglePlayback() } label: {
                    Image(systemName: hub.playbackState == .playing ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(localized(hub.playbackState == .playing ? "暫停" : "播放"))
                Button { hub.stop() } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(localized("停止"))
            }
            .padding(.horizontal, DSSpacing.md)
            .padding(.vertical, DSSpacing.sm)
        }
    }

    /// The book read aloud comes forward in its window, on the sentence being spoken.
    private func open() {
        if hub.source == .tts, let id = MacReaderNarrator.bookBeingRead {
            MacWindows.shared.openBook(id)
        } else {
            hub.openFromRootBar()
        }
    }

    /// Unlike the iPhone's bar it shows with the reader open too: that is a window of its own.
    private var isShown: Bool {
        if hub.source == .tts { return hub.playbackState != .stopped }
        return NowPlayingHub.showsMiniPlayer(
            inReader: false, readerTTSVisible: false, audiobookLoaded: hub.showsGlobalBar,
            narrationOutlivesReader: hub.holdsNarrationPastReader, readerHostsPlayer: hub.readerHostsPlayer
        )
    }

    private var cover: some View {
        Group {
            if let image = hub.coverImage {
                Image(platformImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: hub.source == .audiobook ? "headphones" : "waveform")
                    .foregroundStyle(DSColor.textSecondary)
            }
        }
        .frame(width: DSLayout.macSidebarAvatarSize, height: DSLayout.macSidebarAvatarSize)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.sm))
        .accessibilityHidden(true)
    }
}

#Preview {
    MacSidebar()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-sidebar-preview.json")))
        .environment(MacMainModel())
        .frame(width: 220, height: 400)
}
