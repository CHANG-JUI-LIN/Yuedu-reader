import Testing
@testable import yuedu_app

/// Which chips the bar above the shelf offers (FB-381).
struct ShelfGroupBarTests {
    private let ungrouped = [""]
    private let grouped = ["", "Fantasy", "Poems"]

    @Test("a 書籍類型 filter with no group: its chip alone, no 全部 beside it")
    func filterWithoutGroups() {
        let bar = ShelfGroupBar(pages: ungrouped, category: .online)
        #expect(bar.isShown)
        #expect(bar.showsCategory)
        #expect(bar.groupPages.isEmpty)
    }

    @Test("a 書籍類型 filter with groups: its chip, then 全部 and every group")
    func filterWithGroups() {
        let bar = ShelfGroupBar(pages: grouped, category: .online)
        #expect(bar.isShown)
        #expect(bar.showsCategory)
        #expect(bar.groupPages == grouped)
    }

    @Test("groups with no filter: 全部 and every group")
    func groupsWithoutFilter() {
        let bar = ShelfGroupBar(pages: grouped, category: .all)
        #expect(bar.isShown)
        #expect(!bar.showsCategory)
        #expect(bar.groupPages == grouped)
    }

    @Test("neither: no bar")
    func neither() {
        #expect(!ShelfGroupBar(pages: ungrouped, category: .all).isShown)
    }
}
