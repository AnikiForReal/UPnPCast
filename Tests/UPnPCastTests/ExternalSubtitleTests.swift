import XCTest
@testable import UPnPCastCore

final class ExternalSubtitleTests: XCTestCase {
    func testDetectsUTF8() {
        let data = Data("1\n00:00:01,000 --> 00:00:02,000\nBonjour\n".utf8)
        XCTAssertEqual(ExternalSubtitle.detectEncoding(data), "UTF-8")
    }

    func testDetectsUTF8BOM() {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data("Bonjour".utf8))
        XCTAssertEqual(ExternalSubtitle.detectEncoding(data), "UTF-8")
    }

    func testDetectsUTF16() {
        XCTAssertEqual(ExternalSubtitle.detectEncoding(Data([0xFF, 0xFE, 0x41, 0x00])), "UTF-16LE")
        XCTAssertEqual(ExternalSubtitle.detectEncoding(Data([0xFE, 0xFF, 0x00, 0x41])), "UTF-16BE")
    }

    func testFallsBackToWindows1252() {
        // « Deuxième » en ISO-8859-1 : 0xE8 n'est pas de l'UTF-8 valide.
        let data = Data([0x44, 0x65, 0x75, 0x78, 0x69, 0xE8, 0x6D, 0x65])
        XCTAssertEqual(ExternalSubtitle.detectEncoding(data), "WINDOWS-1252")
    }

    func testExtensionFromURL() {
        let data = Data("x".utf8)
        XCTAssertEqual(ExternalSubtitle.fileExtension(for: URL(string: "https://a/b.srt")!, data: data), "srt")
        XCTAssertEqual(ExternalSubtitle.fileExtension(for: URL(string: "https://a/b.ASS")!, data: data), "ass")
    }

    func testExtensionSniffedFromContent() {
        let srt = Data("1\n00:00:01,000 --> 00:00:02,000\nBonjour\n".utf8)
        XCTAssertEqual(ExternalSubtitle.fileExtension(for: URL(string: "https://a/download")!, data: srt), "srt")

        let ass = Data("[Script Info]\nTitle: x\n".utf8)
        XCTAssertEqual(ExternalSubtitle.fileExtension(for: URL(string: "https://a/download")!, data: ass), "ass")

        let vtt = Data("WEBVTT\n\n00:00.000 --> 00:02.000\nBonjour\n".utf8)
        XCTAssertEqual(ExternalSubtitle.fileExtension(for: URL(string: "https://a/download")!, data: vtt), "vtt")
    }

    func testUnknownContentIsRejected() {
        let data = Data("pas un sous-titre".utf8)
        XCTAssertNil(ExternalSubtitle.fileExtension(for: URL(string: "https://a/download")!, data: data))
    }

    func testNormalizeAppliesOffsetAndConvertsToUTF8() throws {        guard let tools = FFmpegTools.detect(searchPaths: FFmpegTools.searchPaths) else {
            throw XCTSkip("ffmpeg absent")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UPnPCastTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // « Deuxième » en Windows-1252, sous-titre à 1 s.
        var source = Data("1\n00:00:01,000 --> 00:00:03,000\nDeuxi".utf8)
        source.append(0xE8)
        source.append(Data("me\n\n".utf8))
        let input = directory.appendingPathComponent("in.srt")
        try source.write(to: input)

        let output = try ExternalSubtitle.normalize(
            source: input, encoding: "WINDOWS-1252", offset: 2,
            ffmpeg: tools.ffmpeg, directory: directory)
        let ass = try String(contentsOf: output, encoding: .utf8)
        XCTAssertTrue(ass.contains("0:00:03.00"), "décalage de +2 s attendu")
        XCTAssertTrue(ass.contains("Deuxième"), "conversion UTF-8 attendue")
    }

    @MainActor
    func testAddingExternalSubtitleSelectsIt() async throws {
        guard let tools = FFmpegTools.detect(searchPaths: FFmpegTools.searchPaths) else {
            throw XCTSkip("ffmpeg absent")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UPnPCastTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let video = directory.appendingPathComponent("video.mkv")
        let generate = Process()
        generate.executableURL = tools.ffmpeg
        generate.arguments = ["-hide_banner", "-loglevel", "error",
                              "-f", "lavfi", "-i", "testsrc=size=320x180:rate=25",
                              "-t", "1", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-y", video.path]
        try generate.run()
        generate.waitUntilExit()
        XCTAssertEqual(generate.terminationStatus, 0)

        let subtitle = directory.appendingPathComponent("film.fr.srt")
        try Data("1\n00:00:00,100 --> 00:00:00,900\nBonjour\n\n".utf8).write(to: subtitle)

        let model = CastViewModel()
        model.load(url: video)
        for _ in 0..<50 {
            if case .ready = model.status { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard case .ready = model.status else {
            return XCTFail("analyse non terminée : \(model.status)")
        }

        model.addExternalSubtitle(fileURL: subtitle)
        XCTAssertEqual(model.externalSubtitles.count, 1)
        XCTAssertEqual(model.selectedSubtitleID, -1)
        XCTAssertTrue(model.selectedSubtitleIsExternal)
        XCTAssertTrue(model.availableSubtitles.contains { $0.isExternal })
    }
}
