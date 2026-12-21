import Testing
@testable import yuedu_app

@MainActor
struct ReaderEngineContractTests {
    @Test("paged engines expose explicit capability contracts")
    func pagedEnginesExposeExplicitCapabilityContracts() {
        assertPagedReaderEngine(BrowserLayoutPageEngine.self)
        assertPagedReaderEngine(FixedLayoutPageEngine.self)
    }

    @Test("scroll engine exposes the scroll capability contract")
    func scrollEngineExposesScrollCapabilityContract() {
        assertScrollReaderEngine(CoreTextScrollEngine.self)
    }

    private func assertPagedReaderEngine<T: PagedReaderEngine>(_ type: T.Type) {
        _ = type
    }

    private func assertScrollReaderEngine<T: ScrollReaderEngine>(_ type: T.Type) {
        _ = type
    }
}
