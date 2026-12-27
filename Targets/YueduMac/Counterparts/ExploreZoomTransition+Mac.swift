import SwiftUI

// 探索's 拼貼卡片 open their pages with a zoom on iOS (`ExploreZoomTransition.swift`). SwiftUI has no
// zoom on the Mac, where a page takes the last one's place.

@MainActor
final class ExploreZoomTransitions {
    func prepare(_ push: ExplorePush, from sourceID: String) {}
}

struct ExploreZoomContext: Equatable {
    let transitions: ExploreZoomTransitions
    let namespace: Namespace.ID

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.transitions === rhs.transitions && lhs.namespace == rhs.namespace
    }
}

extension EnvironmentValues {
    @Entry var exploreZoom: ExploreZoomContext? = nil
}

extension View {
    func exploreZoomSource(id: String) -> some View { self }
    func exploreZoomDestination(_ route: some Hashable, zoom: ExploreZoomContext?) -> some View { self }
}
