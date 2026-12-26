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
        XCTAssertEqual(DlnaDiscovery.descriptionTimeout(remaining: 0.01), 1.5)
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
}
