import XCTest
@testable import Echo

final class DlnaCastTests: XCTestCase {

    // MARK: SSDP response parsing

    func testParseSsdpResponse() throws {
        let raw = "HTTP/1.1 200 OK\r\n" +
            "CACHE-CONTROL: max-age=1800\r\n" +
            "LOCATION: http://192.168.1.20:49152/description.xml\r\n" +
            "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n" +
            "USN: uuid:1234::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        let response = try XCTUnwrap(DlnaParsing.parseSsdpResponse(Data(raw.utf8)))
        XCTAssertEqual(response.location.absoluteString, "http://192.168.1.20:49152/description.xml")
        XCTAssertEqual(response.searchTarget, "urn:schemas-upnp-org:device:MediaRenderer:1")
        XCTAssertEqual(response.usn, "uuid:1234::urn:schemas-upnp-org:device:MediaRenderer:1")
    }

    func testParseSsdpResponseRejectsMissingLocation() {
        let raw = "HTTP/1.1 200 OK\r\nST: ssdp:all\r\n\r\n"
        XCTAssertNil(DlnaParsing.parseSsdpResponse(Data(raw.utf8)))
    }

    func testMSearchRequest() {
        let request = DlnaParsing.mSearchRequest(
            host: "239.255.255.250",
            searchTarget: "urn:schemas-upnp-org:device:MediaRenderer:1")
        XCTAssertTrue(request.hasPrefix("M-SEARCH * HTTP/1.1\r\n"))
        XCTAssertTrue(request.contains("HOST: 239.255.255.250:1900"))
        XCTAssertTrue(request.contains("MAN: \"ssdp:discover\""))
        XCTAssertTrue(request.hasSuffix("\r\n\r\n"))
    }

    // MARK: Description XML + controlURL resolution

    private let descriptionXML = """
    <?xml version="1.0"?>
    <root xmlns="urn:schemas-upnp-org:device-1-0">
      <URLBase>http://192.168.1.20:49152/</URLBase>
      <device>
        <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
        <friendlyName>客厅电视</friendlyName>
        <manufacturer>Acme</manufacturer>
        <modelName>Acme TV 55</modelName>
        <UDN>uuid:abcd-1234</UDN>
        <serviceList>
          <service>
            <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
            <controlURL>/upnp/control/AVTransport</controlURL>
          </service>
          <service>
            <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
            <controlURL>upnp/control/RenderingControl</controlURL>
          </service>
        </serviceList>
      </device>
    </root>
    """

    func testParseDescriptionAndResolveControlURLs() throws {
        let description = try XCTUnwrap(DlnaDescriptionParser.parse(Data(descriptionXML.utf8)))
        XCTAssertEqual(description.friendlyName, "客厅电视")
        XCTAssertEqual(description.manufacturer, "Acme")
        let location = try XCTUnwrap(URL(string: "http://192.168.1.20:49152/description.xml"))
        let device = try XCTUnwrap(description.device(location: location, isManual: false))
        XCTAssertEqual(device.id, "uuid:abcd-1234")
        XCTAssertEqual(device.name, "客厅电视")
        XCTAssertEqual(device.avTransportControlURL.absoluteString,
                       "http://192.168.1.20:49152/upnp/control/AVTransport")
        XCTAssertEqual(device.renderingControlURL?.absoluteString,
                       "http://192.168.1.20:49152/upnp/control/RenderingControl")
        XCTAssertEqual(device.host, "192.168.1.20")
        XCTAssertEqual(device.avTransportServiceType,
                       "urn:schemas-upnp-org:service:AVTransport:1")
        XCTAssertEqual(device.renderingControlServiceType,
                       "urn:schemas-upnp-org:service:RenderingControl:1")
    }

    func testDescriptionPreservesServiceTypeVersion() throws {
        // AVTransport:2 / RenderingControl:2 must be echoed verbatim in
        // SOAPACTION, not downgraded to :1.
        let xml = """
        <root><device><friendlyName>音箱</friendlyName><UDN>uuid:v2</UDN>
        <serviceList>
          <service>
            <serviceType>urn:schemas-upnp-org:service:AVTransport:2</serviceType>
            <controlURL>/ctl/avt</controlURL>
          </service>
          <service>
            <serviceType>urn:schemas-upnp-org:service:RenderingControl:2</serviceType>
            <controlURL>/ctl/rc</controlURL>
          </service>
        </serviceList></device></root>
        """
        let description = try XCTUnwrap(DlnaDescriptionParser.parse(Data(xml.utf8)))
        let location = try XCTUnwrap(URL(string: "http://192.168.1.30/desc.xml"))
        let device = try XCTUnwrap(description.device(location: location, isManual: true))
        XCTAssertEqual(device.avTransportServiceType,
                       "urn:schemas-upnp-org:service:AVTransport:2")
        XCTAssertEqual(device.renderingControlServiceType,
                       "urn:schemas-upnp-org:service:RenderingControl:2")
    }

    func testDescriptionWithoutAVTransportIsNotARenderer() throws {
        let xml = """
        <root><device><friendlyName>路由器</friendlyName>
        <serviceList><service>
          <serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
          <controlURL>/ctl</controlURL>
        </service></serviceList></device></root>
        """
        let description = try XCTUnwrap(DlnaDescriptionParser.parse(Data(xml.utf8)))
        let location = try XCTUnwrap(URL(string: "http://192.168.1.1:1900/rootDesc.xml"))
        XCTAssertNil(description.device(location: location, isManual: false))
    }

    func testResolveControlURLVariants() throws {
        let location = try XCTUnwrap(URL(string: "http://10.0.0.5:1400/xml/device_description.xml"))
        XCTAssertEqual(
            DlnaParsing.resolveControlURL("http://10.0.0.5:1400/MediaRenderer/AVTransport/Control",
                                          urlBase: nil, location: location)?.absoluteString,
            "http://10.0.0.5:1400/MediaRenderer/AVTransport/Control")
        XCTAssertEqual(
            DlnaParsing.resolveControlURL("/MediaRenderer/AVTransport/Control",
                                          urlBase: nil, location: location)?.absoluteString,
            "http://10.0.0.5:1400/MediaRenderer/AVTransport/Control")
        XCTAssertNil(DlnaParsing.resolveControlURL("  ", urlBase: nil, location: location))
    }

    // MARK: DIDL-Lite + SOAP envelope

    func testDidlLiteEscapesAndIncludesMetadata() throws {
        let metadata = DlnaCastMetadata(
            title: "A & B <Live>", artist: "歌手\"甲\"", album: "专辑",
            coverURL: URL(string: "https://example.com/cover.jpg?a=1&b=2"),
            duration: 245, mimeType: "audio/flac")
        let stream = try XCTUnwrap(URL(string: "http://192.168.1.5:50000/dlna/abc/stream.flac"))
        let didl = DlnaSoap.didlLite(metadata: metadata, streamURL: stream, mimeType: "audio/flac")
        XCTAssertTrue(didl.contains("<dc:title>A &amp; B &lt;Live&gt;</dc:title>"))
        XCTAssertTrue(didl.contains("<upnp:artist>歌手&quot;甲&quot;</upnp:artist>"))
        XCTAssertTrue(didl.contains("<upnp:album>专辑</upnp:album>"))
        XCTAssertTrue(didl.contains("cover.jpg?a=1&amp;b=2"))
        XCTAssertTrue(didl.contains("protocolInfo=\"http-get:*:audio/flac:"))
        XCTAssertTrue(didl.contains("duration=\"0:04:05\""))
        XCTAssertTrue(didl.contains(">http://192.168.1.5:50000/dlna/abc/stream.flac</res>"))
    }

    func testSoapEnvelopeEscapesArguments() {
        let envelope = DlnaSoap.envelope(
            serviceType: DlnaSoap.avTransportType, action: "SetAVTransportURI",
            arguments: [("InstanceID", "0"), ("CurrentURIMetaData", "<DIDL-Lite/>")])
        XCTAssertTrue(envelope.contains("<u:SetAVTransportURI xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\">"))
        XCTAssertTrue(envelope.contains("<CurrentURIMetaData>&lt;DIDL-Lite/&gt;</CurrentURIMetaData>"))
    }

    func testParseSoapResponseValues() {
        let xml = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>
        <u:GetPositionInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
        <Track>1</Track><TrackDuration>0:04:05</TrackDuration><RelTime>0:01:30</RelTime>
        </u:GetPositionInfoResponse></s:Body></s:Envelope>
        """
        let values = DlnaSoap.parseResponseValues(Data(xml.utf8))
        XCTAssertEqual(values["TrackDuration"], "0:04:05")
        XCTAssertEqual(values["RelTime"], "0:01:30")
    }

    // MARK: Time format/parse

    func testTimeFormatAndParse() {
        XCTAssertEqual(DlnaSoap.formatTime(0), "0:00:00")
        XCTAssertEqual(DlnaSoap.formatTime(245), "0:04:05")
        XCTAssertEqual(DlnaSoap.formatTime(3723), "1:02:03")
        XCTAssertEqual(DlnaSoap.parseTime("0:04:05"), 245)
        XCTAssertEqual(DlnaSoap.parseTime("04:05"), 245)
        XCTAssertEqual(DlnaSoap.parseTime("1:02:03.5"), 3723.5)
        XCTAssertNil(DlnaSoap.parseTime("NOT_IMPLEMENTED"))
        XCTAssertNil(DlnaSoap.parseTime(nil))
        XCTAssertNil(DlnaSoap.parseTime("abc"))
        XCTAssertNil(DlnaSoap.parseTime("inf:00"))
        XCTAssertNil(DlnaSoap.parseTime("0:nan"))
        XCTAssertEqual(DlnaSoap.formatTime(.infinity), "0:00:00")
        XCTAssertEqual(DlnaSoap.formatTime(.nan), "0:00:00")
    }

    // MARK: Range header parsing

    func testRangeHeaderParsing() {
        XCTAssertEqual(DlnaHttp.parseRangeHeader("bytes=0-1023", totalLength: 5000),
                       HttpByteRange(start: 0, end: 1023))
        XCTAssertEqual(DlnaHttp.parseRangeHeader("bytes=1024-", totalLength: 5000),
                       HttpByteRange(start: 1024, end: nil))
        XCTAssertEqual(DlnaHttp.parseRangeHeader("bytes=-500", totalLength: 5000),
                       HttpByteRange(start: 4500, end: 4999))
        XCTAssertNil(DlnaHttp.parseRangeHeader("bytes=-500", totalLength: nil))
        XCTAssertNil(DlnaHttp.parseRangeHeader("bytes=0-100,200-300", totalLength: 5000))
        XCTAssertNil(DlnaHttp.parseRangeHeader("bytes=300-100", totalLength: 5000))
        XCTAssertNil(DlnaHttp.parseRangeHeader(nil, totalLength: 5000))
        XCTAssertNil(DlnaHttp.parseRangeHeader("items=0-10", totalLength: 5000))
    }

    func testMimeMapping() {
        XCTAssertEqual(DlnaHttp.mimeType(forExtension: "flac"), "audio/flac")
        XCTAssertEqual(DlnaHttp.mimeType(forExtension: "MP3"), "audio/mpeg")
        XCTAssertEqual(DlnaHttp.mimeType(forExtension: "m4s"), "audio/mp4")
        XCTAssertNil(DlnaHttp.mimeType(forExtension: "bin"))
        XCTAssertEqual(DlnaHttp.fileExtension(forMimeType: "audio/flac"), "flac")
        XCTAssertEqual(DlnaHttp.fileExtension(forMimeType: "audio/mp4"), "m4a")
        XCTAssertEqual(DlnaHttp.fileExtension(forMimeType: "audio/ape"), "ape")
        XCTAssertEqual(DlnaHttp.fileExtension(forMimeType: "audio/x-ms-wma"), "wma")
        XCTAssertEqual(DlnaHttp.fileExtension(forMimeType: "audio/aiff"), "aiff")
        XCTAssertEqual(DlnaHttp.fileExtension(forMimeType: "audio/x-dsf"), "dsf")
    }
}
