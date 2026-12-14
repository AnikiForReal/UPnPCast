import XCTest
@testable import UPnPCastCore

@MainActor
final class CastViewModelTests: XCTestCase {
    func testInitialState() {
        let model = CastViewModel()
        XCTAssertEqual(model.status, .idle)
        XCTAssertNil(model.media)
        XCTAssertFalse(model.canCast)
    }

    func testUnsupportedSubtitleCannotBeSelected() {
        let model = CastViewModel()
        model.selectSubtitle(id: 5)
        XCTAssertNil(model.selectedSubtitleID)
    }

    func testParsesConversionProgress() {
        XCTAssertEqual(CastViewModel.progressMicros("frame=1\nout_time_us=2500000\nprogress=continue"),
                       2_500_000)
        XCTAssertNil(CastViewModel.progressMicros("frame=1"))
    }
}