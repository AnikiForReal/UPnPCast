import XCTest
@testable import UPnPCastCore

final class DependenciesTests: XCTestCase {
    private let ffmpeg = URL(fileURLWithPath: "/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg")

    private func tools(libass: Bool) -> FFmpegTools {
        FFmpegTools(ffmpeg: ffmpeg,
                    ffprobe: ffmpeg.deletingLastPathComponent().appendingPathComponent("ffprobe"),
                    supportsTextSubtitles: libass)
    }

    func testReadyWhenFFmpegHasLibass() {
        let status = Dependencies.classify(tools: tools(libass: true), hasBrew: true)
        XCTAssertEqual(status, .ok(ffmpeg: ffmpeg))
        XCTAssertFalse(status.needsAttention)
        XCTAssertFalse(status.isBlocking)
    }

    func testMissingLibassIsAWarningNotABlocker() {
        let status = Dependencies.classify(tools: tools(libass: false), hasBrew: true)
        XCTAssertEqual(status, .missingLibass(ffmpeg: ffmpeg))
        XCTAssertTrue(status.needsAttention)
        XCTAssertFalse(status.isBlocking)
    }

    func testMissingFFmpegWithHomebrew() {
        let status = Dependencies.classify(tools: nil, hasBrew: true)
        XCTAssertEqual(status, .missingFFmpeg)
        XCTAssertTrue(status.isBlocking)
    }

    func testMissingHomebrew() {
        let status = Dependencies.classify(tools: nil, hasBrew: false)
        XCTAssertEqual(status, .missingHomebrew)
        XCTAssertTrue(status.isBlocking)
    }

    func testInstallScriptIsValidShell() throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("install.sh")
        XCTAssertTrue(FileManager.default.fileExists(atPath: script.path))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-n", script.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
