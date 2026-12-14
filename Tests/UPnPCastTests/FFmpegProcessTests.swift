import XCTest
@testable import UPnPCastCore

final class FFmpegProcessTests: XCTestCase {
    func testProducesOutputAndStops() throws {
        guard let tools = FFmpegTools.detect(searchPaths: FFmpegTools.searchPaths) else {
            throw XCTSkip("ffmpeg non installé")
        }
        let process = FFmpegProcess()
        let handle = try process.start(executable: tools.ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc=duration=2:size=160x120:rate=10",
            "-f", "mpegts", "pipe:1",
        ])
        let data = handle.readData(ofLength: 188 * 20)
        XCTAssertGreaterThan(data.count, 0)
        process.stop()
        XCTAssertFalse(process.isRunning)
    }

    func testInvalidExecutableReportsFailure() {
        let process = FFmpegProcess()
        XCTAssertThrowsError(try process.start(
            executable: URL(fileURLWithPath: "/nonexistent/ffmpeg"), arguments: []))
    }
}