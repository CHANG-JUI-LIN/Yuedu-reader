import SwiftUI

/// What a tab root sets on its stack for the pages pushed there. iOS hands it to them by itself.
/// On macOS the split view draws a stack's pushed pages, and they get only what is set around the
/// split view: a list's books did nothing when clicked, `explorePush` being nil there. So each
/// modifier that registers a stack's pages reads these values at the root and passes them on.
struct StackPageEnvironment: DynamicProperty {
    #if os(macOS)
    @Environment(\.explorePush) fileprivate var explorePush
    @Environment(\.openPublicLibraryBooks) fileprivate var openPublicLibraryBooks
    @Environment(\.detailReaderStack) fileprivate var detailReaderStack
    @Environment(\.exploreZoom) fileprivate var exploreZoom
    @Environment(\.homeDefaults) fileprivate var homeDefaults
    @Environment(\.offersPageSearch) fileprivate var offersPageSearch
    #endif
}

extension View {
    /// On a page a stack's destination makes: the values its root reads.
    func stackPage(_ values: StackPageEnvironment) -> some View {
        #if os(macOS)
        environment(\.explorePush, values.explorePush)
            .environment(\.openPublicLibraryBooks, values.openPublicLibraryBooks)
            .environment(\.detailReaderStack, values.detailReaderStack)
            .environment(\.exploreZoom, values.exploreZoom)
            .environment(\.homeDefaults, values.homeDefaults)
            .environment(\.offersPageSearch, values.offersPageSearch)
        #else
        self
        #endif
    }
}
