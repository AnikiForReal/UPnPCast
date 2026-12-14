import XCTest
@testable import UPnPCastCore

final class PlaybackDecisionTests: XCTestCase {
    private let planner = PlaybackPlanner()

    private func media(ext: String = "mkv", video: String = "h264", height: Int = 1080,
                       audio: [AudioTrack] = [AudioTrack(id: 1, codec: "ac3", channels: 6, language: "fre", title: "FR")],
                       subtitles: [SubtitleTrack] = [], hdr: Bool = false) -> MediaFile {
        MediaFile(url: URL(fileURLWithPath: "/tmp/film.\(ext)"), duration: 10, size: 1000,
                  videoCodec: video, width: 1920, height: height,
                  audioTracks: audio, subtitleTracks: subtitles, isHDR: hdr)
    }

    private let philipsSink = "http-get:*:video/x-matroska:DLNA.ORG_PN=AVC_MKV_HP_HD_AC3;DLNA.ORG_FLAGS=8d70," +
        "http-get:*:video/x-matroska:DLNA.ORG_PN=AVC_MKV_HP_HD_AAC_MULT5;DLNA.ORG_FLAGS=8d70," +
        "http-get:*:video/mp4:DLNA.ORG_PN=AVC_MP4_MP_HD_720p_AAC;DLNA.ORG_FLAGS=8d70," +
        "http-get:*:video/mp4:DLNA.ORG_PN=AVC_MP4_MP_HD_1080i_AAC;DLNA.ORG_FLAGS=8d70"

    func testParsesSink() {
        let caps = DeviceCapabilities.parse(sink: philipsSink)
        XCTAssertEqual(caps.entries.count, 4)
        XCTAssertEqual(caps.entries.first?.mime, "video/x-matroska")
        XCTAssertEqual(caps.entries.first?.profile, "AVC_MKV_HP_HD_AC3")
    }

    func testCapabilitiesAllowMkvAc3() {
        let caps = DeviceCapabilities.parse(sink: philipsSink)
        XCTAssertTrue(caps.supports(mime: "video/x-matroska", video: "h264", audio: "ac3", height: 1080))
        XCTAssertFalse(caps.supports(mime: "video/x-matroska", video: "h264", audio: "dts", height: 1080))
        XCTAssertFalse(caps.supports(mime: "video/x-matroska", video: "hevc", audio: "ac3", height: 1080))
    }

    func testCapabilitiesReject4KWhenOnlyHD() {
        let caps = DeviceCapabilities.parse(sink: philipsSink)
        XCTAssertFalse(caps.supports(mime: "video/x-matroska", video: "h264", audio: "ac3", height: 2160))
    }

    func testWildcardEntryFallsBackToConservativeRules() {
        let caps = DeviceCapabilities.parse(sink: "http-get:*:video/x-matroska:*")
        XCTAssertTrue(caps.supports(mime: "video/x-matroska", video: "h264", audio: "ac3", height: 1080))
        XCTAssertFalse(caps.supports(mime: "video/x-matroska", video: "h264", audio: "dts", height: 1080))
        XCTAssertFalse(caps.supports(mime: "video/x-matroska", video: "h264", audio: "ac3", height: 2160))
    }

    func testHEVCDirectPlayWhenTVSupportsIt() {
        let caps = DeviceCapabilities.parse(
            sink: "http-get:*:video/x-matroska:DLNA.ORG_PN=HEVC_MKV_HP_HD_AC3;DLNA.ORG_FLAGS=8d70")
        let m = media(video: "hevc")
        guard case .direct = planner.decide(media: m, audio: m.audioTracks[0],
                                            subtitle: nil, capabilities: caps).plan else {
            return XCTFail("attendu lecture directe")
        }
    }

    func testHEVCTranscodedWhenTVDoesNotAdvertiseIt() {
        let caps = DeviceCapabilities.parse(sink: philipsSink)
        let m = media(video: "hevc")
        let decision = planner.decide(media: m, audio: m.audioTracks[0],
                                      subtitle: nil, capabilities: caps)
        guard case .ffmpeg = decision.plan else { return XCTFail("attendu ffmpeg") }
        XCTAssertTrue(decision.reason.contains("HEVC"))
    }

    func testHDRIsTonemappedAndNeverDirect() {
        let m = media(height: 2160, hdr: true)
        let decision = planner.decide(media: m, audio: m.audioTracks[0],
                                      subtitle: nil, capabilities: nil)
        guard case .ffmpeg(let args, _, _) = decision.plan else { return XCTFail("attendu ffmpeg") }
        let filter = args.first { $0.contains("tonemap") } ?? ""
        XCTAssertTrue(filter.contains("zscale=t=linear"))
        XCTAssertTrue(filter.contains("scale=-2:1080"))
        XCTAssertTrue(decision.reason.contains("HDR"))
    }

    func testTranscodeTargetsFragmentedMP4() {
        let m = media(subtitles: [SubtitleTrack(id: 3, codec: "subrip", language: "fre", title: "FR")])
        let decision = planner.decide(media: m, audio: m.audioTracks[0],
                                      subtitle: m.subtitleTracks[0], capabilities: nil)
        guard case .ffmpeg(let args, let mime, let size) = decision.plan
        else { return XCTFail("attendu ffmpeg") }
        XCTAssertEqual(mime, "video/mp4")
        XCTAssertTrue(args.contains("+frag_keyframe+empty_moov+default_base_moof"))
        XCTAssertTrue(args.contains("mp4"))
        XCTAssertGreaterThan(size, 0)
    }

    func testDirectReasonMentionsDirectPlay() {
        let m = media()
        let decision = planner.decide(media: m, audio: m.audioTracks[0],
                                      subtitle: nil, capabilities: nil)
        XCTAssertTrue(decision.reason.contains("Lecture directe"))
    }

    private func longMedia(subtitles: [SubtitleTrack] = []) -> MediaFile {
        MediaFile(url: URL(fileURLWithPath: "/tmp/film.mkv"), duration: 3600,
                  size: 4_000_000_000, videoCodec: "h264", width: 1920, height: 1080,
                  audioTracks: [AudioTrack(id: 1, codec: "ac3", channels: 6,
                                           language: "fre", title: "FR")],
                  subtitleTracks: subtitles, isHDR: false)
    }

    func testStartAtSeeksBeforeInputAndShiftsTextSubtitles() {
        let sub = SubtitleTrack(id: 3, codec: "subrip", language: "fre", title: "FR")
        let m = longMedia(subtitles: [sub])
        let decision = planner.decide(media: m, audio: m.audioTracks[0], subtitle: sub,
                                      capabilities: nil, startAt: 600)
        guard case .ffmpeg(let args, _, let size) = decision.plan
        else { return XCTFail("attendu ffmpeg") }
        guard let ss = args.firstIndex(of: "-ss"), let input = args.firstIndex(of: "-i")
        else { return XCTFail("attendu -ss et -i") }
        XCTAssertEqual(args[ss + 1], "600.0")
        XCTAssertLessThan(ss, input)
        let filter = args.first { $0.contains("setpts") } ?? ""
        XCTAssertTrue(filter.contains("setpts=PTS+600.0/TB"))
        XCTAssertTrue(filter.contains("setpts=PTS-600.0/TB"))
        XCTAssertLessThan(size, Int64(3600 * 0.85 * 1_048_576))
    }

    func testStartAtForcesTranscodeEvenWhenDirectWouldWork() {
        let m = longMedia()
        guard case .ffmpeg = planner.decide(media: m, audio: m.audioTracks[0],
                                            subtitle: nil, capabilities: nil,
                                            startAt: 60).plan
        else { return XCTFail("attendu ffmpeg") }
    }

    func testStartAtWithoutSubtitleHasNoSetpts() {
        let m = longMedia()
        let decision = planner.decide(media: m, audio: m.audioTracks[0], subtitle: nil,
                                      capabilities: nil, startAt: 60)
        guard case .ffmpeg(let args, _, _) = decision.plan else { return XCTFail("attendu ffmpeg") }
        XCTAssertFalse(args.contains { $0.contains("setpts") })
        XCTAssertTrue(args.contains("make_zero"))
    }
}
