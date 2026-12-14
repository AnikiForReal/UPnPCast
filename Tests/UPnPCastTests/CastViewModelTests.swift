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
}