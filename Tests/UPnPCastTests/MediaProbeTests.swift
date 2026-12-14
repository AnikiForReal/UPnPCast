import XCTest
@testable import UPnPCastCore

final class MediaProbeTests: XCTestCase {
    private let json = """
    {"streams":[
      {"index":0,"codec_name":"h264","codec_type":"video","width":1920,"height":1080},
      {"index":1,"codec_name":"ac3","codec_type":"audio","channels":6,"tags":{"language":"fre","title":"Français"}},
      {"index":2,"codec_name":"aac","codec_type":"audio","channels":2,"tags":{"language":"eng"}},
      {"index":3,"codec_name":"subrip","codec_type":"subtitle","tags":{"language":"eng"}},
      {"index":4,"codec_name":"hdmv_pgs_subtitle","codec_type":"subtitle","tags":{"language":"fre"}},
      {"index":5,"codec_name":"dvb_subtitle","codec_type":"subtitle","tags":{"language":"deu"}}
    ],"format":{"duration":"2667.200000","size":"1413559969"}}
    """

    func testParsesTracks() throws {
        let media = try MediaProbe.parse(json: Data(json.utf8), url: URL(fileURLWithPath: "/tmp/a.mkv"))
        XCTAssertEqual(media.videoCodec, "h264")
        XCTAssertEqual(media.width, 1920)
        XCTAssertEqual(media.duration, 2667.2, accuracy: 0.001)
        XCTAssertEqual(media.audioTracks.map(\.id), [1, 2])
        XCTAssertEqual(media.subtitleTracks.map(\.id), [3, 4, 5])
        XCTAssertEqual(media.audioTracks[0].displayName, "Français — AC3 5.1")
        XCTAssertTrue(media.subtitleTracks[1].isBitmap)
        XCTAssertTrue(media.subtitleTracks[1].isSupported)
        XCTAssertFalse(media.subtitleTracks[2].isSupported)
        XCTAssertTrue(media.subtitleTracks[2].displayName.contains("non supporté"))
    }

    func testMissingDurationDefaultsToZero() throws {        let data = Data(#"{"streams":[{"index":0,"codec_name":"h264","codec_type":"video","width":1,"height":1}],"format":{}}"#.utf8)
        XCTAssertEqual(try MediaProbe.parse(json: data, url: URL(fileURLWithPath: "/tmp/a.mkv")).duration, 0)
    }

    func testNoVideoThrows() {
        let data = Data(#"{"streams":[{"index":0,"codec_name":"aac","codec_type":"audio","channels":2}],"format":{}}"#.utf8)
        XCTAssertThrowsError(try MediaProbe.parse(json: data, url: URL(fileURLWithPath: "/tmp/a.mkv"))) { error in
            XCTAssertEqual(error as? MediaProbeError, .noVideoStream)
        }
    }

    func testDetectReturnsNilWithEmptySearchPaths() {
        XCTAssertNil(FFmpegTools.detect(searchPaths: []))
    }

    func testDetectsHDRFromTransfer() throws {
        let hdr = Data(#"{"streams":[{"index":0,"codec_name":"hevc","codec_type":"video","width":3840,"height":2160,"color_transfer":"smpte2084"}],"format":{}}"#.utf8)
        XCTAssertTrue(try MediaProbe.parse(json: hdr, url: URL(fileURLWithPath: "/tmp/a.mkv")).isHDR)

        let sdr = Data(#"{"streams":[{"index":0,"codec_name":"h264","codec_type":"video","width":1920,"height":1080,"color_transfer":"bt709"}],"format":{}}"#.utf8)
        XCTAssertFalse(try MediaProbe.parse(json: sdr, url: URL(fileURLWithPath: "/tmp/a.mkv")).isHDR)
    }
}