import Darwin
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
        let manual = try XCTUnwrap(description.device(location: location, isManual: true))
        XCTAssertTrue(manual.isManual)
        XCTAssertFalse(device.isManual)
        XCTAssertEqual(manual.id, device.id)
        XCTAssertEqual(manual.subtitle, device.subtitle)
        XCTAssertTrue(manual.subtitle.contains("Acme TV 55"))
        XCTAssertTrue(manual.subtitle.contains(device.host))
        XCTAssertEqual(manual.renderingControlURL, device.renderingControlURL)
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

extension DlnaCastTests {
    func testMixedLineEndingsDuplicateLocationsAndBadHeaders() throws {
        var bytes = Data([0xff, 0x0a])
        bytes.append(Data("LoCaTiOn : file:///tmp/bad\rLOCATION:  HTTP://TV.local:80/desc.xml  \nlocation:http://other/\r\n".utf8))
        let parsed = try XCTUnwrap(DlnaParsing.parseSsdpResponse(bytes))
        XCTAssertEqual(parsed.location.absoluteString, "http://tv.local:80/desc.xml")
        for raw in ["file:///tmp/test", "http:///a", "http://a:70000/", "http://a b/", "http://user@host/", "/relative"] {
            XCTAssertNil(DlnaParsing.parseSsdpResponse(Data("LOCATION: \(raw)\n".utf8)), raw)
        }
    }

    func testInterfacePreferenceRoundsAndStages() {
        typealias Link = DlnaNetwork.InterfaceInfo
        let links = ["pdp_ip0", "utun2", "awdl0", "en", "en1a", "en5", "en0"].map {
            Link(name: $0, address: "192.168.0.2")
        }
        XCTAssertEqual(DlnaNetwork.select(links, path: ["en5", "en0"]).map(\.name), ["en5", "en0"])
        XCTAssertEqual(DlnaNetwork.select(links, path: nil).map(\.name), ["en0", "en5"])
        XCTAssertEqual(DlnaNetwork.select(links, path: []).map(\.name), ["en0", "en5"])
        XCTAssertTrue(DlnaNetwork.select(Array(links.dropLast(2)), path: []).isEmpty)
        XCTAssertTrue(DlnaNetwork.select(links, path: ["en9"]).isEmpty)
        XCTAssertEqual(DlnaDiscovery.rounds(timeout: DlnaDiscovery.window), [0, 2, 4])
        XCTAssertEqual(Set(DlnaDiscovery.targets), [DlnaDiscovery.mediaRendererST, "ssdp:all", "upnp:rootdevice",
                                                  "urn:schemas-upnp-org:service:AVTransport:1"])
        var scan = DlnaScanResult(reports: [.init(attempts: 4, failures: 4, errors: ["sendto": EPERM])])
        XCTAssertTrue(scan.possiblyRestricted)
        XCTAssertTrue(scan.allSendsFailed)
        XCTAssertTrue(scan.message?.contains("可能") == true)
        scan.reports.append(.init(attempts: 4, failures: 1))
        XCTAssertFalse(scan.allSendsFailed)
        XCTAssertTrue(scan.message?.contains("未收到") == true)
        scan.reports[1].packets = 2
        XCTAssertTrue(scan.message?.contains("描述地址") == true)
        scan.locations = 1
        XCTAssertTrue(scan.message?.contains("读取失败") == true)
        scan.descriptionErrors = [.notARenderer]
        XCTAssertTrue(scan.message?.contains("不支持") == true)
        scan.locations = 2
        scan.descriptionErrors.append(.descriptionTimeout)
        XCTAssertTrue(scan.message?.contains("超时") == true)
        scan.descriptionErrors = [.httpStatus(503), .notARenderer]
        XCTAssertTrue(scan.message?.contains("503") == true)
        scan.descriptionErrors = [.invalidDescription, .notARenderer]
        XCTAssertTrue(scan.message?.contains("XML") == true)
        let setup = DlnaScanResult(reports: [.init(errors: ["bind": EADDRNOTAVAIL])])
        XCTAssertFalse(setup.allSendsFailed)
        XCTAssertTrue(setup.limited)
        XCTAssertTrue(setup.message?.contains("绑定") == true)
        let receive = DlnaScanResult(reports: [.init(attempts: 4, errors: ["SO_ERROR": EIO])])
        XCTAssertTrue(receive.message?.contains("接收") == true)
    }

    func testEmbeddedNamespacedRendererUsesItsOwnIdentityAndHighestService() throws {
        let xml = """
        <r:root xmlns:r="urn:schemas-upnp-org:device-1-0"><r:device><UDN>outer</UDN>
        <deviceList><r:device><UDN>inner</UDN><friendlyName><![CDATA[Speaker]]></friendlyName>
        <serviceList>
        <r:service><serviceType>urn:test:AVTransport:1</serviceType><controlURL>/old</controlURL></r:service>
        <r:service><controlURL>control</controlURL><serviceType>urn:test:AVTransport:3</serviceType></r:service>
        </serviceList></r:device></deviceList></r:device></r:root>
        """
        let location = URL(string: "http://speaker.local/xml/device.xml")!
        let device = try XCTUnwrap(DlnaDescriptionParser.parse(Data(xml.utf8))?.device(location: location, isManual: false))
        XCTAssertEqual(device.id, "inner")
        XCTAssertEqual(device.name, "Speaker")
        XCTAssertEqual(device.avTransportServiceType, "urn:test:AVTransport:3")
        XCTAssertEqual(device.avTransportControlURL.absoluteString, "http://speaker.local/xml/control")
    }

    func testManualPreferenceAndValidation() throws {
        let ip = try XCTUnwrap(DlnaManualAddress(" 192.168.0.2 "))
        XCTAssertTrue(ip.preferred.isEmpty)
        XCTAssertFalse(ip.fallback.isEmpty)
        let port = try XCTUnwrap(DlnaManualAddress("192.168.0.2:1234"))
        XCTAssertEqual(port.preferred.first?.absoluteString, "http://192.168.0.2:1234/description.xml")
        XCTAssertTrue(port.preferred.allSatisfy { $0.port == 1234 })
        let full = "https://tv.local:1234/xml/device.xml"
        XCTAssertEqual(DlnaManualAddress(full)?.preferred.map(\.absoluteString), [full])
        for bad in ["", "192.168.1.999", "http://300.1.2.3/a", "http://tv.local:/a", "239.255.255.250", "10.0.0.1:", "10.0.0.1:0", "10.0.0.1:65536", "file:///tmp/xml"] {
            XCTAssertNil(DlnaManualAddress(bad))
        }
    }

    func testScanSupersessionDeduplicationAndSavedIdentity() throws {
        let location = URL(string: "http://tv.local/desc.xml")!
        var description = try XCTUnwrap(DlnaDescriptionParser.parse(Data(descriptionXML.utf8)))
        let device = try XCTUnwrap(description.device(location: location, isManual: false))
        let manual = try XCTUnwrap(description.device(location: location, isManual: true))
        let saved = try JSONDecoder().decode(DlnaSavedDevice.self, from: JSONEncoder().encode(DlnaSavedDevice(manual)))
        var list = DlnaDeviceList()
        let old = list.begin()
        let token = list.begin()
        list.accept(device, generation: old)
        XCTAssertTrue(list.current.devices.isEmpty)
        list.accept(device, generation: token)
        list.add(manual)
        list.accept(device, generation: token)
        XCTAssertEqual(list.current.devices, [manual])
        let editedURL = try XCTUnwrap(URL(string: "http://tv.local/new.xml"))
        let edited = try XCTUnwrap(description.device(location: editedURL, isManual: true))
        list.add(edited)
        list.accept(manual, generation: token)
        XCTAssertEqual(list.current.devices, [edited])
        list.forget(manual.id)
        list.accept(device, generation: token)
        XCTAssertTrue(list.current.devices.isEmpty)
        XCTAssertTrue(saved.matches(device))
        description.udn = "uuid:different"
        XCTAssertFalse(saved.matches(try XCTUnwrap(description.device(location: location, isManual: true))))
    }
}

extension DlnaCastTests {
    func testLateLocationsOnlyCountWhenADescriptionCanStart() async {
        XCTAssertNil(DlnaDiscovery.descriptionTimeout(remaining: 0))
        XCTAssertNil(DlnaDiscovery.descriptionTimeout(remaining: -1))
        XCTAssertEqual(DlnaDiscovery.descriptionTimeout(remaining: 0.01), 0.01)
        XCTAssertEqual(DlnaDiscovery.descriptionTimeout(remaining: 2), 2)
        XCTAssertEqual(DlnaDiscovery.descriptionTimeout(remaining: 6), 3)
        let (events, sink) = AsyncStream<DlnaDiscovery.Event>.makeStream()
        sink.yield(.location(URL(string: "http://tv.local/late.xml")!))
        sink.yield(.finished(.init(attempts: 12, packets: 1)))
        sink.finish()
        let expired = ProcessInfo.processInfo.systemUptime - DlnaDiscovery.window
        let result = await DlnaDiscovery.collect(events, linkCount: 1, start: expired,
            read: { _, _ in
                XCTFail("Expired LOCATION started a description request")
                return .failure(.descriptionTimeout)
            }, onDevice: { _ in XCTFail("Expired LOCATION produced a renderer") })
        XCTAssertEqual(result.locations, 0)
        XCTAssertTrue(result.descriptionErrors.isEmpty)
        XCTAssertEqual(result.reports.count, 1)
    }

    @MainActor
    func testIncrementalScanDeliversBeforeLastRoundAndFetchesLocationOnce() async throws {
        let location = URL(string: "http://tv.local/desc.xml")!
        let renderer = try XCTUnwrap(DlnaDescriptionParser.parse(Data(descriptionXML.utf8))?
            .device(location: location, isManual: false))
        let (events, sink) = AsyncStream<DlnaDiscovery.Event>.makeStream()
        sink.yield(.location(location))
        sink.yield(.location(location))
        let timeout = Task {
            try await Task.sleep(for: .seconds(2))
            sink.finish()
        }
        defer { timeout.cancel() }
        let result = await DlnaDiscovery.collect(events, linkCount: 1, start: ProcessInfo.processInfo.systemUptime,
            read: { _, _ in .success(renderer) },
            onDevice: { _ in
                // No end-of-scan event is sent until the UI sees the renderer.
                sink.yield(.finished(.init(attempts: 12, packets: 2)))
            })
        XCTAssertEqual(result.reports.count, 1)
        XCTAssertEqual(result.devices, [renderer])
        XCTAssertEqual(result.locations, 1)
        XCTAssertNil(result.message)
    }
}

extension DlnaCastTests {
    func testDescriptionFailuresAndFallbackToUsableVersion() throws {
        let url = try XCTUnwrap(URL(string: "http://tv.local/desc.xml"))
        func parse(_ xml: String) -> Result<DlnaDevice, DlnaError> {
            DlnaDiscovery.parseDescription(Data(xml.utf8), location: url, manual: true)
        }
        XCTAssertEqual(parse("<broken>"), .failure(.invalidDescription))
        XCTAssertEqual(parse("<root><device/></root>"), .failure(.notARenderer))
        let broken = "<service><serviceType>urn:test:AVTransport:10</serviceType></service>"
        XCTAssertEqual(parse("<root><device>\(broken)</device></root>"), .failure(.invalidEndpoint))
        let valid = "<service><serviceType>urn:test:AVTransport:2</serviceType><controlURL>/av</controlURL></service>"
        let device = try parse("<root><device>\(broken)\(valid)</device></root>").get()
        XCTAssertEqual(device.avTransportServiceType, "urn:test:AVTransport:2")
    }

    func testManualExplicitPortAndURLWinBeforeUnicast() async throws {
        let xml = Data(descriptionXML.utf8)
        for input in ["192.168.0.2:1234", "https://tv.local:1234/a.xml?x=1"] {
            let device = try await DlnaDiscovery.manualDevice(input: input, unicast: { _ in
                XCTFail("明确地址已成功，不应继续单播")
                return []
            }, read: { url, _ in
                XCTAssertEqual(url.port, 1234)
                if input.hasPrefix("https") { XCTAssertEqual(url.absoluteString, input) }
                return DlnaDiscovery.parseDescription(xml, location: url, manual: true)
            })
            XCTAssertTrue(device.isManual)
        }
    }

    func testManualUnicastSilenceAndBrokenRepliesContinueToHTTP() async throws {
        let xml = Data(descriptionXML.utf8)
        let wrong = try XCTUnwrap(URL(string: "http://192.168.0.2:7777/desc.xml"))
        for replies in [[URL](), [wrong]] {
            var queried = false
            let device = try await DlnaDiscovery.manualDevice(input: "192.168.0.2:1234", unicast: { host in
                XCTAssertEqual(host, "192.168.0.2")
                queried = true
                return replies
            }, read: { url, _ in
                if url == wrong { return .failure(.notARenderer) }
                guard url.port == 1400 else { return .failure(.httpStatus(404)) }
                return DlnaDiscovery.parseDescription(xml, location: url, manual: true)
            })
            XCTAssertTrue(queried)
            XCTAssertEqual(device.location.path, "/xml/device_description.xml")
        }
    }

    func testManualExactURLPreservesHTTPError() async {
        do {
            _ = try await DlnaDiscovery.manualDevice(input: "http://tv.local/desc.xml",
                unicast: { _ in XCTFail("完整 URL 不应转到其他设备"); return [] },
                read: { _, _ in .failure(.httpStatus(403)) })
            XCTFail("HTTP 失败不能成功")
        } catch {
            XCTAssertEqual(error as? DlnaError, .httpStatus(403))
        }
    }

    func testDirectSessionBypassesSystemProxies() throws {
        let proxyDict = try XCTUnwrap(DlnaNetwork.directSession.configuration.connectionProxyDictionary)
        XCTAssertTrue(proxyDict.isEmpty)
    }

    func testSubnetUnicastHostsCalculationAndTruncation() {
        // 标准 /24：排除网络号、广播地址和本机地址，共 253 个主机
        let slash24 = DlnaNetwork.subnetUnicastHosts(address: "192.168.1.50", netmask: "255.255.255.0")
        XCTAssertEqual(slash24.count, 253)
        XCTAssertFalse(slash24.contains("192.168.1.0"))
        XCTAssertFalse(slash24.contains("192.168.1.255"))
        XCTAssertFalse(slash24.contains("192.168.1.50"))
        XCTAssertTrue(slash24.contains("192.168.1.1"))
        XCTAssertTrue(slash24.contains("192.168.1.136"))
        XCTAssertTrue(slash24.contains("192.168.1.254"))

        // /16 大网段截断到本机所在的 /24
        let slash16 = DlnaNetwork.subnetUnicastHosts(address: "10.20.30.40", netmask: "255.255.0.0")
        XCTAssertEqual(slash16.count, 253)
        XCTAssertEqual(slash16.first, "10.20.30.1")
        XCTAssertEqual(slash16.last, "10.20.30.254")
        XCTAssertFalse(slash16.contains("10.20.30.40"))

        // 更小网段 /28（网络 .0，广播 .15，有效主机 .1~.14 排除 .10 共 13 个）
        let slash28 = DlnaNetwork.subnetUnicastHosts(address: "192.168.1.10", netmask: "255.255.255.240")
        XCTAssertEqual(slash28.count, 13)
        XCTAssertEqual(slash28.first, "192.168.1.1")
        XCTAssertEqual(slash28.last, "192.168.1.14")
        XCTAssertFalse(slash28.contains("192.168.1.10"))

        // /32 与非法地址返回空
        XCTAssertTrue(DlnaNetwork.subnetUnicastHosts(address: "192.168.1.10", netmask: "255.255.255.255").isEmpty)
        XCTAssertTrue(DlnaNetwork.subnetUnicastHosts(address: "127.0.0.1", netmask: "255.255.255.0").isEmpty)

        // InterfaceInfo 便捷方法
        let iface = DlnaNetwork.InterfaceInfo(name: "en0", address: "192.168.1.10", netmask: "255.255.255.0")
        XCTAssertEqual(iface.subnetUnicastHosts().count, 253)
    }

    func testManualProbesIncludeWindows2869UpnphostAndAndroidPaths() throws {
        let manual = try XCTUnwrap(DlnaManualAddress("192.168.1.136"))
        let urls = manual.fallback.map(\.absoluteString)
        XCTAssertTrue(urls.contains("http://192.168.1.136:2869/upnphost/udhisapi.dll"))
        XCTAssertTrue(urls.contains("http://192.168.1.136:2869/description.xml"))
        XCTAssertTrue(urls.contains("http://192.168.1.136:2869/device.xml"))
        XCTAssertTrue(urls.contains("http://192.168.1.136:49812/desc.xml"))
        XCTAssertTrue(urls.contains("http://192.168.1.136:8200/rootDesc.xml"))
        XCTAssertTrue(urls.contains("http://192.168.1.136:52235/dmr/description.xml"))
        XCTAssertTrue(urls.contains("http://192.168.1.136:80/device.xml"))
        XCTAssertTrue(urls.contains("http://192.168.1.136:80/rootDesc.xml"))
        XCTAssertTrue(urls.contains("http://192.168.1.136:80/dmr/description.xml"))
    }

    func testUnicastMSearchKeepsMulticastHostHeaderAndParsesWindowsDynamicLocation() throws {
        XCTAssertEqual(Set(DlnaDiscovery.unicastTargets), [DlnaDiscovery.mediaRendererST, "ssdp:all"])
        for st in DlnaDiscovery.unicastTargets {
            let req = DlnaParsing.unicastMSearchRequest(searchTarget: st)
            XCTAssertTrue(req.hasPrefix("M-SEARCH * HTTP/1.1\r\n"))
            XCTAssertTrue(req.contains("HOST: 239.255.255.250:1900\r\n"))
            XCTAssertTrue(req.contains("ST: \(st)\r\n"))
            XCTAssertTrue(req.hasSuffix("\r\n\r\n"))
        }

        // Windows UPnP Device Host 典型的动态查询参数 LOCATION
        let raw = "HTTP/1.1 200 OK\r\n" +
            "CACHE-CONTROL: max-age=1800\r\n" +
            "LOCATION: http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:01234567-89ab-cdef-0123-456789abcdef\r\n" +
            "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n" +
            "USN: uuid:01234567-89ab-cdef-0123-456789abcdef::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        let parsed = try XCTUnwrap(DlnaParsing.parseSsdpResponse(Data(raw.utf8)))
        XCTAssertEqual(
            parsed.location.absoluteString,
            "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:01234567-89ab-cdef-0123-456789abcdef"
        )
    }

    func testManualPlainIPUsesUnicastLocationForWindowsDynamicEndpoint() async throws {
        let xml = Data(descriptionXML.utf8)
        let dynamicURL = try XCTUnwrap(
            URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:desktop-ibjq45f")
        )
        let device = try await DlnaDiscovery.manualDevice(
            input: "192.168.1.136",
            unicast: { host in
                XCTAssertEqual(host, "192.168.1.136")
                return [dynamicURL]
            },
            read: { url, _ in
                XCTAssertEqual(url, dynamicURL)
                return DlnaDiscovery.parseDescription(xml, location: url, manual: true)
            }
        )
        XCTAssertEqual(device.location, dynamicURL)
        XCTAssertTrue(device.isManual)
    }

    func testDiagnosticsFormattingIncludesStagesAndErrors() {
        let result = DlnaScanResult(
            interfaces: [.init(name: "en0", address: "192.168.1.50", netmask: "255.255.255.0")],
            reports: [
                .init(stage: "multicast", interfaceName: "en0", attempts: 4, failures: 4, packets: 0, errors: ["sendto": EPERM]),
                .init(stage: "unicast", interfaceName: "en0", attempts: 506, failures: 0, packets: 1)
            ],
            locations: 1,
            descriptionErrors: [.descriptionTimeout]
        )
        let joined = result.diagnosticLines.joined(separator: "\n")
        XCTAssertTrue(joined.contains("en0 (192.168.1.50/255.255.255.0)"))
        XCTAssertTrue(joined.contains("组播/广播"))
        XCTAssertTrue(joined.contains("EPERM(\(EPERM))"))
        XCTAssertTrue(joined.contains("子网单播"))
        XCTAssertTrue(joined.contains("发包 506"))

        let manualDiag = DlnaManualDiagnostic(
            input: "192.168.1.136",
            targetHost: "192.168.1.136",
            unicastReport: .init(stage: "unicast", attempts: 4, failures: 0, packets: 0),
            unicastLocations: [],
            httpProbesTried: 24,
            failureReason: DlnaError.descriptionTimeout.errorDescription
        )
        let manualText = manualDiag.summaryLines.joined(separator: "\n")
        XCTAssertTrue(manualText.contains("192.168.1.136:1900"))
        XCTAssertTrue(manualText.contains("24"))
        XCTAssertTrue(manualText.contains("超时"))
    }

    // MARK: P1-1 MX 与收包窗口对齐 + 延迟回包

    func testSSDPReceiveWindowsAlignWithMXHeaders() {
        // 自动子网轻扫：MX: 1 且末尾收包窗保持 1.5s
        XCTAssertEqual(DlnaDiscovery.unicastSweepMX, 1)
        XCTAssertEqual(DlnaDiscovery.unicastReceiveWindow, 1.5)
        XCTAssertGreaterThanOrEqual(DlnaDiscovery.unicastReceiveWindow, TimeInterval(DlnaDiscovery.unicastSweepMX))
        let sweepReq = DlnaParsing.unicastMSearchRequest(searchTarget: DlnaDiscovery.mediaRendererST)
        XCTAssertTrue(sweepReq.contains("MX: 1\r\n"))
        XCTAssertTrue(sweepReq.contains("HOST: 239.255.255.250:1900\r\n"))

        // 自动组播：MX: 1，末轮之后剩余窗 >= 1s
        XCTAssertEqual(DlnaDiscovery.multicastMX, 1)
        let multicastTail = DlnaDiscovery.multicastWindow - (DlnaDiscovery.multicastRounds.last ?? 0)
        XCTAssertGreaterThanOrEqual(multicastTail, TimeInterval(DlnaDiscovery.multicastMX))

        // 手动单播 IP：MX: 2，末轮之后保留完整 2s+ 窗口
        XCTAssertEqual(DlnaDiscovery.manualUnicastMX, 2)
        let manualTail = DlnaDiscovery.manualUnicastTimeout - (DlnaDiscovery.manualUnicastRounds.last ?? 0)
        XCTAssertGreaterThanOrEqual(manualTail, TimeInterval(DlnaDiscovery.manualUnicastMX))
        let manualReq = DlnaParsing.mSearchRequest(
            host: DlnaSocket.multicast,
            searchTarget: DlnaDiscovery.mediaRendererST,
            mx: DlnaDiscovery.manualUnicastMX
        )
        XCTAssertTrue(manualReq.contains("MX: 2\r\n"))
    }

    func testManualUnicastReceivesDelayedWindowsReplyAfterLastRound() async throws {
        let serverFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        guard serverFD >= 0 else { return }
        defer { close(serverFD) }

        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(serverFD, $0, size) }
        }
        XCTAssertEqual(bound, 0)

        var assigned = sockaddr_in()
        var assignedLen = size
        let gotName = withUnsafeMutablePointer(to: &assigned) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(serverFD, $0, &assignedLen) }
        }
        XCTAssertEqual(gotName, 0)
        let port = UInt16(bigEndian: assigned.sin_port)
        XCTAssertGreaterThan(port, 0)

        let expectedLocation = "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:desktop-ibjq45f-delayed"
        let expectedTwoRoundPackets = DlnaDiscovery.targets.count * 2
        let responder = Task.detached(priority: .userInitiated) { () -> (sawMX2: Bool, sawMulticastHost: Bool, sawSecondRound: Bool) in
            var buffer = [UInt8](repeating: 0, count: 4096)
            var lastClient = sockaddr_in()
            var hasClient = false
            var receivedPackets = 0
            var sawMX2 = false
            var sawMulticastHost = false
            var sawSecondRound = false
            let listenStart = ProcessInfo.processInfo.systemUptime

            while ProcessInfo.processInfo.systemUptime - listenStart < 1.2 {
                var pfd = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, 50)
                if ready <= 0 { continue }
                var client = sockaddr_in()
                var clientLen = size
                let count = buffer.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int in
                    withUnsafeMutablePointer(to: &client) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(serverFD, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0, &clientLen)
                        }
                    }
                }
                guard count > 0 else { continue }
                lastClient = client
                hasClient = true
                receivedPackets += 1
                let text = String(decoding: buffer.prefix(count), as: UTF8.self)
                if text.contains("MX: 2\r\n") { sawMX2 = true }
                if text.contains("HOST: 239.255.255.250:1900\r\n") { sawMulticastHost = true }
                if receivedPackets > DlnaDiscovery.targets.count {
                    sawSecondRound = true
                }
                if receivedPackets >= expectedTwoRoundPackets {
                    break
                }
            }

            // 模拟 Windows 192.168.1.136 在最后一轮发出后 1.5s（1.2~1.9s 区间）才延迟回包
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if hasClient {
                let response = "HTTP/1.1 200 OK\r\n" +
                    "CACHE-CONTROL: max-age=1800\r\n" +
                    "LOCATION: \(expectedLocation)\r\n" +
                    "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n" +
                    "USN: uuid:desktop-ibjq45f::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
                let payload = Array(response.utf8)
                var target = lastClient
                _ = payload.withUnsafeBufferPointer { bytes in
                    withUnsafePointer(to: &target) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(serverFD, bytes.baseAddress, bytes.count, 0, $0, size)
                        }
                    }
                }
            }
            return (sawMX2, sawMulticastHost, sawSecondRound)
        }

        let discovery = await DlnaDiscovery.unicastDiscoverCandidates(
            host: "127.0.0.1",
            timeout: DlnaDiscovery.manualUnicastTimeout,
            mx: DlnaDiscovery.manualUnicastMX,
            sendRounds: DlnaDiscovery.manualUnicastRounds,
            port: port
        )
        let serverStats = await responder.value
        XCTAssertTrue(serverStats.sawMX2)
        XCTAssertTrue(serverStats.sawMulticastHost)
        XCTAssertTrue(serverStats.sawSecondRound)
        XCTAssertGreaterThanOrEqual(discovery.report.packets, 1)
        XCTAssertEqual(discovery.collector.allLocationsOrdered.map(\.absoluteString), [expectedLocation])
    }

    // MARK: P1-2 Windows 动态描述 URL 变更后已保存设备自动恢复

    private func rendererXML(udn: String, name: String) -> Data {
        Data("""
        <root><device><friendlyName>\(name)</friendlyName><UDN>\(udn)</UDN>
        <serviceList><service>
          <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
          <controlURL>/upnp/control/avt</controlURL>
        </service></serviceList></device></root>
        """.utf8)
    }

    func testRecoverSavedWindowsDynamicURLMatchesOriginalUDNAndSkipsOtherRenderer() async throws {
        let oldURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:old-session"))
        let otherURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:other-app"))
        let newURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:new-session"))
        let targetDevice = try XCTUnwrap(
            DlnaDescriptionParser.parse(rendererXML(udn: "uuid:desktop-ibjq45f", name: "DESKTOP-IBJQ45F"))?
                .device(location: oldURL, isManual: true)
        )
        let saved = DlnaSavedDevice(targetDevice)
        let otherXML = rendererXML(udn: "uuid:other-renderer", name: "Other Renderer")
        let targetNewXML = rendererXML(udn: "uuid:desktop-ibjq45f", name: "DESKTOP-IBJQ45F")

        let outcome = await DlnaDiscovery.recoverSavedDevice(
            saved,
            timeout: 2,
            unicastBatches: { host in
                XCTAssertEqual(host, "192.168.1.136")
                return [[otherURL, newURL]]
            },
            read: { url, _ in
                if url == oldURL { return .failure(.httpStatus(404)) }
                if url == otherURL {
                    // 同 IP 上的另一个 AVTransport 渲染器先返回，不能误选
                    return DlnaDiscovery.parseDescription(otherXML, location: url, manual: true)
                }
                if url == newURL {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    return DlnaDiscovery.parseDescription(targetNewXML, location: url, manual: true)
                }
                return .failure(.httpStatus(404))
            }
        )

        guard case .matched(let recovered, let locationChanged) = outcome else {
            return XCTFail("应按原 UDN 恢复新动态地址，实际结果：\(outcome)")
        }
        XCTAssertTrue(locationChanged)
        XCTAssertEqual(recovered.id, "uuid:desktop-ibjq45f")
        XCTAssertEqual(recovered.location, newURL)
    }

    func testRecoverSavedDeviceDoesNotPickDifferentUDNOnSameIP() async throws {
        let oldURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:old-session"))
        let otherURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:other-app"))
        let saved = DlnaSavedDevice(try XCTUnwrap(
            DlnaDescriptionParser.parse(rendererXML(udn: "uuid:desktop-ibjq45f", name: "DESKTOP-IBJQ45F"))?
                .device(location: oldURL, isManual: true)
        ))
        let otherXML = rendererXML(udn: "uuid:other-renderer", name: "Other Renderer")

        let outcome = await DlnaDiscovery.recoverSavedDevice(
            saved,
            timeout: 2,
            unicastBatches: { _ in [[otherURL]] },
            read: { url, _ in
                if url == oldURL { return .failure(.httpStatus(404)) }
                return DlnaDiscovery.parseDescription(otherXML, location: url, manual: true)
            }
        )
        XCTAssertEqual(outcome, .failed(.httpStatus(404)))
    }

    func testSavedUpdatePreservesDeletionAndEditProtection() throws {
        let oldURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:old"))
        let newURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:new"))
        let editedURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:edited"))
        let oldDevice = try XCTUnwrap(
            DlnaDescriptionParser.parse(rendererXML(udn: "uuid:desktop-ibjq45f", name: "DESKTOP-IBJQ45F"))?
                .device(location: oldURL, isManual: true)
        )
        let newDevice = try XCTUnwrap(
            DlnaDescriptionParser.parse(rendererXML(udn: "uuid:desktop-ibjq45f", name: "DESKTOP-IBJQ45F"))?
                .device(location: newURL, isManual: true)
        )
        let otherDevice = try XCTUnwrap(
            DlnaDescriptionParser.parse(rendererXML(udn: "uuid:someone-else", name: "Other"))?
                .device(location: newURL, isManual: true)
        )
        let oldSaved = DlnaSavedDevice(oldDevice)

        // 正常原地更新
        var list = [oldSaved]
        XCTAssertTrue(DlnaCastManager.applySavedUpdate(&list, replacing: oldSaved, with: newDevice))
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].location, newURL)
        XCTAssertEqual(list[0].id, oldSaved.id)

        // 删除保护：已被删除的条目不能被过期恢复重新写回
        var deletedList: [DlnaSavedDevice] = []
        XCTAssertFalse(DlnaCastManager.applySavedUpdate(&deletedList, replacing: oldSaved, with: newDevice))
        XCTAssertTrue(deletedList.isEmpty)

        // 修改保护：用户已手动改为新地址后，旧条目回调不能覆盖用户编辑
        let editedSaved = DlnaSavedDevice(try XCTUnwrap(
            DlnaDescriptionParser.parse(rendererXML(udn: "uuid:desktop-ibjq45f", name: "DESKTOP-IBJQ45F"))?
                .device(location: editedURL, isManual: true)
        ))
        var editedList = [editedSaved]
        XCTAssertFalse(DlnaCastManager.applySavedUpdate(&editedList, replacing: oldSaved, with: newDevice))
        XCTAssertEqual(editedList, [editedSaved])

        // UDN 不匹配拒绝更新
        var mismatchList = [oldSaved]
        XCTAssertFalse(DlnaCastManager.applySavedUpdate(&mismatchList, replacing: oldSaved, with: otherDevice))
        XCTAssertEqual(mismatchList, [oldSaved])
    }

    // MARK: P2-1 手动探测按 LOCATION 聚合 ST 提升优先级与分批探测

    func testCandidateCollectorAggregatesSTAndPromotesRootDeviceToRendererBatch() throws {
        let rendererURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:dmr"))
        let serverURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:dms"))
        var collector = DlnaSsdpCandidateCollector()
        // 首次由 upnp:rootdevice 返回
        collector.ingest(SsdpResponse(location: rendererURL, usn: "uuid:dmr::upnp:rootdevice", searchTarget: "upnp:rootdevice"))
        collector.ingest(SsdpResponse(location: serverURL, usn: "uuid:dms::urn:schemas-upnp-org:device:MediaServer:1", searchTarget: "ssdp:all"))
        // 后续带 MediaRenderer 标记的回应到达，应提升到优先批
        collector.ingest(SsdpResponse(location: rendererURL, usn: "uuid:dmr::urn:schemas-upnp-org:device:MediaRenderer:1", searchTarget: DlnaDiscovery.mediaRendererST))

        let batches = collector.batches()
        XCTAssertEqual(batches.count, 2)
        XCTAssertEqual(batches[0], [rendererURL])
        XCTAssertEqual(batches[1], [serverURL])
    }

    func testManualDeviceProbesRendererBatchBeforeSecondaryBatch() async throws {
        let rendererURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:dmr"))
        let secondaryURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:other"))
        let rendererData = rendererXML(udn: "uuid:dmr", name: "Priority Renderer")
        let secondaryData = rendererXML(udn: "uuid:other", name: "Fast Secondary")

        let log = DlnaTestRequestLog()

        // 即使次级候选响应更快，第一批 Renderer 候选成功时次级候选根本不应启动
        let picked = try await DlnaDiscovery.manualDevice(
            input: "192.168.1.136",
            unicastBatches: { _ in [[rendererURL], [secondaryURL]] },
            read: { url, _ in
                await log.record(url)
                if url == rendererURL {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    return DlnaDiscovery.parseDescription(rendererData, location: url, manual: true)
                }
                return DlnaDiscovery.parseDescription(secondaryData, location: url, manual: true)
            }
        )
        XCTAssertEqual(picked.id, "uuid:dmr")
        let requested = await log.urls
        XCTAssertEqual(requested, [rendererURL])

        // 第一批失败后再进入第二批
        let fallbackPicked = try await DlnaDiscovery.manualDevice(
            input: "192.168.1.136",
            unicastBatches: { _ in [[rendererURL], [secondaryURL]] },
            read: { url, _ in
                if url == rendererURL { return .failure(.notARenderer) }
                return DlnaDiscovery.parseDescription(secondaryData, location: url, manual: true)
            }
        )
        XCTAssertEqual(fallbackPicked.id, "uuid:other")
    }

    // MARK: P2-2 自动扫描候选排队不丢、优先验证与严格验证 deadline

    func testCollectQueuesCandidatesAcrossReceiveDeadlineAndPrioritizesRenderer() async throws {
        let recorder = DlnaTestProbeRecorder()
        let slowURLs = try (1...8).map { try XCTUnwrap(URL(string: "http://192.168.1.\(10 + $0):49152/slow.xml")) }
        let nonPriorityURL = try XCTUnwrap(URL(string: "http://192.168.1.90:49152/other.xml"))
        let rendererURL = try XCTUnwrap(URL(string: "http://192.168.1.136:2869/upnphost/udhisapi.dll?content=uuid:dmr"))
        let rendererData = rendererXML(udn: "uuid:dmr", name: "Queued Renderer")

        let start = ProcessInfo.processInfo.systemUptime
        let (events, sink) = AsyncStream<DlnaDiscovery.Event>.makeStream()
        for url in slowURLs {
            sink.yield(.candidate(url: url, priority: false, receivedAt: start + 0.01))
        }
        // 第 9 个非优先候选与第 10 个优先 Renderer 都在收包窗内到达
        sink.yield(.candidate(url: nonPriorityURL, priority: false, receivedAt: start + 0.02))
        sink.yield(.candidate(url: rendererURL, priority: true, receivedAt: start + 0.03))
        sink.yield(.finished(.init(stage: "unicast", attempts: 20, packets: 10)))
        sink.finish()

        let result = await DlnaDiscovery.collect(
            events,
            linkCount: 1,
            start: start,
            receiveWindow: 0.2,
            verificationWindow: 1.5,
            read: { url, _ in
                await recorder.begin(url)
                let response: Result<DlnaDevice, DlnaError>
                if slowURLs.contains(url) {
                    // 故意晚于 receiveWindow(0.2s) 才释放槽位，验证排队中的 Renderer 不会被丢弃
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    response = .failure(.notARenderer)
                } else if url == rendererURL {
                    response = DlnaDiscovery.parseDescription(rendererData, location: url, manual: false)
                } else {
                    response = .failure(.notARenderer)
                }
                await recorder.end()
                return response
            },
            onDevice: { _ in }
        )

        let maxActive = await recorder.maxActive
        let order = await recorder.startedOrder
        XCTAssertLessThanOrEqual(maxActive, DlnaDiscovery.maxConcurrentDescriptions)
        XCTAssertEqual(result.devices.map(\.id), ["uuid:dmr"])
        XCTAssertEqual(result.locations, 10)
        let rendererIndex = try XCTUnwrap(order.firstIndex(of: rendererURL))
        let nonPriorityIndex = try XCTUnwrap(order.firstIndex(of: nonPriorityURL))
        XCTAssertLessThan(rendererIndex, nonPriorityIndex, "排队的 Renderer 候选应先于普通候选开始验证")
    }

    func testCollectEnforcesStrictVerificationDeadline() async throws {
        let hangingURL = try XCTUnwrap(URL(string: "http://192.168.1.200:49152/hang.xml"))
        let start = ProcessInfo.processInfo.systemUptime
        let (events, sink) = AsyncStream<DlnaDiscovery.Event>.makeStream()
        sink.yield(.candidate(url: hangingURL, priority: false, receivedAt: start + 0.01))
        sink.yield(.finished(.init(stage: "unicast", attempts: 1, packets: 1)))
        sink.finish()

        let result = await DlnaDiscovery.collect(
            events,
            linkCount: 1,
            start: start,
            receiveWindow: 0.15,
            verificationWindow: 0.3,
            read: { _, _ in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return .failure(.descriptionTimeout)
            },
            onDevice: { _ in }
        )
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertLessThan(elapsed, 1.2, "达到 XML 验证 deadline 后应取消剩余慢任务并返回")
        XCTAssertTrue(result.devices.isEmpty)
    }
}

private actor DlnaTestRequestLog {
    var urls: [URL] = []
    func record(_ url: URL) { urls.append(url) }
}

private actor DlnaTestProbeRecorder {
    var active = 0
    var maxActive = 0
    var startedOrder: [URL] = []

    func begin(_ url: URL) {
        active += 1
        maxActive = max(maxActive, active)
        startedOrder.append(url)
    }

    func end() {
        active -= 1
    }
}
