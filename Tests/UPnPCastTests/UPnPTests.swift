import XCTest
@testable import UPnPCastCore

final class UPnPTests: XCTestCase {
    func testSearchMessageIsWellFormed() {
        XCTAssertTrue(SSDP.searchMessage.hasPrefix("M-SEARCH * HTTP/1.1\r\n"))
        XCTAssertTrue(SSDP.searchMessage.contains("ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n"))
        XCTAssertTrue(SSDP.searchMessage.hasSuffix("\r\n\r\n"))
    }

    func testParsesSSDPResponse() {
        let text = "HTTP/1.1 200 OK\r\n" +
            "LOCATION: http://192.168.49.1:49153/nmrDescription.xml\r\n" +
            "USN: uuid:550e8400-e29b-41d4-a716-446655440000::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        let parsed = SSDP.parseResponse(text)
        XCTAssertEqual(parsed?.uuid, "550e8400-e29b-41d4-a716-446655440000")
        XCTAssertEqual(parsed?.location.absoluteString, "http://192.168.49.1:49153/nmrDescription.xml")
    }

    func testParsesDescriptionAndResolvesRelativeControlURL() {
        let xml = """
        <root><device>
          <friendlyName>PhilipsTv</friendlyName>
          <serviceList>
            <service><serviceType>urn:schemas-upnp-org:service:AVTransport:3</serviceType>
            <controlURL>upnp/control/AVTransport1</controlURL></service>
          </serviceList>
        </device></root>
        """
        let parsed = DeviceDescription.parse(xml: xml, location: URL(string: "http://192.168.49.1:49153/nmrDescription.xml")!)
        XCTAssertEqual(parsed?.name, "PhilipsTv")
        XCTAssertEqual(parsed?.avTransport?.url.absoluteString, "http://192.168.49.1:49153/upnp/control/AVTransport1")
    }

    func testDIDLEscapesTitleAndContainsSize() {
        let didl = DIDL.metadata(title: "Tom & Jerry <2>", url: "http://mac:8791/video.mkv",
                                 mime: "video/x-matroska", size: 1234, duration: "0:44:27",
                                 audioCodec: "ac3")
        XCTAssertTrue(didl.contains("Tom &amp; Jerry &lt;2&gt;"))
        XCTAssertTrue(didl.contains("size=\"1234\""))
        XCTAssertTrue(didl.contains("duration=\"0:44:27\""))
        XCTAssertTrue(didl.contains("AVC_MKV_HP_HD_AC3"))
    }

    func testDIDLOmitsSizeAndProfileForTranscode() {
        let didl = DIDL.metadata(title: "Film", url: "http://mac:8791/stream.ts",
                                 mime: "video/MP2T", size: nil, duration: "0:05:00",
                                 audioCodec: "aac")
        XCTAssertFalse(didl.contains("size="))
        XCTAssertFalse(didl.contains("DLNA.ORG_PN"))
    }

    func testResolvesControlURLUnderDescriptionPath() {
        let xml = """
        <root><device><friendlyName>Salon &amp; Cuisine</friendlyName><serviceList>
        <service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>control/AVTransport</controlURL></service></serviceList></device></root>
        """
        let parsed = DeviceDescription.parse(
            xml: xml, location: URL(string: "http://192.168.49.1:49153/dmr/desc.xml")!)
        XCTAssertEqual(parsed?.name, "Salon & Cuisine")
        XCTAssertEqual(parsed?.avTransport?.url.absoluteString,
                       "http://192.168.49.1:49153/dmr/control/AVTransport")
    }

    func testEnvelopeContainsActionAndBody() {
        let env = AVTransport.envelope(action: "Play",
                                       serviceType: "urn:schemas-upnp-org:service:AVTransport:3",
                                       body: "<Speed>1</Speed>")
        XCTAssertTrue(env.contains("<u:Play"))
        XCTAssertTrue(env.contains("<Speed>1</Speed>"))
        XCTAssertTrue(env.contains("AVTransport:3"))
        XCTAssertTrue(env.contains("<InstanceID>0</InstanceID>"))
    }

    func testConnectionManagerEnvelopeHasNoInstanceID() {
        let env = SOAP.envelope(action: "GetProtocolInfo",
                                serviceType: "urn:schemas-upnp-org:service:ConnectionManager:3",
                                body: "", instanceID: false)
        XCTAssertTrue(env.contains("<u:GetProtocolInfo"))
        XCTAssertFalse(env.contains("InstanceID"))
    }

    func testParsesPositionTime() {
        XCTAssertEqual(AVTransport.seconds(from: "00:07:33"), 453)
        XCTAssertEqual(AVTransport.seconds(from: "0:00:01.500"), 1.5, accuracy: 0.001)
        XCTAssertEqual(AVTransport.seconds(from: "NOT_IMPLEMENTED"), 0)
        XCTAssertEqual(AVTransport.seconds(from: nil), 0)
        XCTAssertEqual(AVTransport.timeString(453), "0:07:33")
    }
}