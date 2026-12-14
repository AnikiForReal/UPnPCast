import XCTest
@testable import UPnPCastCore

final class PlaybackPlannerTests: XCTestCase {
    private func media(ext: String = "mkv", video: String = "h264", height: Int = 1080,
                       audio: [AudioTrack] = [AudioTrack(id: 1, codec: "ac3", channels: 6, language: "fre", title: "FR")],
                       subtitles: [SubtitleTrack] = []) -> MediaFile {
        MediaFile(url: URL(fileURLWithPath: "/tmp/film.\(ext)"), duration: 10, size: 1000,
                  videoCodec: video, width: 1920, height: height,
                  audioTracks: audio, subtitleTracks: subtitles)
    }
    private let planner = PlaybackPlanner()

    func testDirectPlayForCompatibleMKV() {
        let m = media()
        XCTAssertEqual(planner.plan(media: m, audio: m.audioTracks[0], subtitle: nil),
                       .direct(fileURL: m.url, mime: "video/x-matroska"))
    }

    func testSubtitleForcesTranscode() {
        let first = SubtitleTrack(id: 3, codec: "subrip", language: "fre", title: "FR")
        let second = SubtitleTrack(id: 5, codec: "subrip", language: "eng", title: "EN")
        let m = media(subtitles: [first, second])
        guard case .ffmpeg(let args, _, _) = planner.plan(media: m, audio: m.audioTracks[0], subtitle: second) else {
            return XCTFail("attendu ffmpeg")
        }
        XCTAssertTrue(args.contains("libx264"))
        XCTAssertTrue(args.contains { $0.contains("subtitles=") && $0.contains("si=1") })
    }

    func testNonDefaultAudioForcesTranscodeAndMap() {
        let audio = [AudioTrack(id: 1, codec: "ac3", channels: 6, language: "fre", title: "FR"),
                     AudioTrack(id: 2, codec: "aac", channels: 2, language: "eng", title: "EN")]
        let m = media(audio: audio)
        guard case .ffmpeg(let args, _, _) = planner.plan(media: m, audio: audio[1], subtitle: nil) else {
            return XCTFail("attendu ffmpeg")
        }
        XCTAssertTrue(args.contains("0:2"))
        XCTAssertTrue(args.contains("copy"))
    }

    func testBitmapSubtitleUsesOverlayAndScaleFor4K() {
        let sub = SubtitleTrack(id: 4, codec: "hdmv_pgs_subtitle", language: "fre", title: "FR")
        let m = media(height: 2160, subtitles: [sub])
        guard case .ffmpeg(let args, _, _) = planner.plan(media: m, audio: m.audioTracks[0], subtitle: sub) else {
            return XCTFail("attendu ffmpeg")
        }
        let graph = args.first { $0.contains("overlay") } ?? ""
        XCTAssertTrue(graph.contains("[0:v:0]scale=-2:1080[base]"))
        XCTAssertTrue(graph.contains("[0:4]scale=-2:1080[sub]"))
    }

    func testAudioLessFileUsesAn() {
        let m = media(audio: [])
        guard case .ffmpeg(let args, _, _) = planner.plan(media: m, audio: nil, subtitle: nil) else {
            return XCTFail("attendu ffmpeg")
        }
        XCTAssertTrue(args.contains("-an"))
    }

    func testNonH264IsReencodedNotCopied() {
        let m = media(video: "hevc", height: 2160)
        guard case .ffmpeg(let args, _, _) = planner.plan(media: m, audio: m.audioTracks[0], subtitle: nil) else {
            return XCTFail("attendu ffmpeg")
        }
        XCTAssertTrue(args.contains("libx264"))
        XCTAssertFalse(args.contains("copy"))
        XCTAssertTrue(args.contains("scale=-2:1080"))
    }

    func testExternalSubtitleUsesItsOwnFileWithoutSi() {
        let external = SubtitleTrack(id: -1, codec: "ass", language: "", title: "film.fr",
                                     externalURL: URL(fileURLWithPath: "/tmp/abc.ass"))
        let m = media(subtitles: [])
        guard case .ffmpeg(let args, _, _) = planner.plan(media: m, audio: m.audioTracks[0], subtitle: external) else {
            return XCTFail("attendu ffmpeg")
        }
        let filter = args.first { $0.contains("subtitles=") } ?? ""
        XCTAssertTrue(filter.contains("/tmp/abc.ass"))
        XCTAssertFalse(filter.contains("si="))
        XCTAssertTrue(args.contains("libx264"))
    }

    func testExternalSubtitleScales4K() {
        let external = SubtitleTrack(id: -1, codec: "ass", language: "", title: "film.fr",
                                     externalURL: URL(fileURLWithPath: "/tmp/abc.ass"))
        let m = media(height: 2160, subtitles: [])
        guard case .ffmpeg(let args, _, _) = planner.plan(media: m, audio: m.audioTracks[0], subtitle: external) else {
            return XCTFail("attendu ffmpeg")
        }
        let filter = args.first { $0.contains("subtitles=") } ?? ""
        XCTAssertTrue(filter.hasPrefix("scale=-2:1080,"))
    }

    func testFilterPathEscaping() {
        XCTAssertEqual(PlaybackPlanner.escapeFilterPath("/Vidéos/l'été: 1.mkv"),
                       "/Vidéos/l\\\\\\'été\\\\: 1.mkv")
        XCTAssertEqual(PlaybackPlanner.escapeFilterPath("/tmp/Film [1080p], x;y.mkv"),
                       "/tmp/Film \\[1080p\\]\\, x\\;y.mkv")
        XCTAssertEqual(PlaybackPlanner.escapeFilterPath("/tmp/a\\b.mkv"),
                       "/tmp/a\\\\\\\\b.mkv")
    }
}