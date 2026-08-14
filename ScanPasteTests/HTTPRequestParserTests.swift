import XCTest
@testable import ScanPaste

final class HTTPRequestParserTests: XCTestCase {
    func testParsesHTTP11RequestAndRemovesQuery() {
        let request = HTTPRequestParser.parse(data(
            "GET /api/clipboard?cache=1 HTTP/1.1\r\n" +
            "Host: 10.0.0.2:17891\r\n" +
            "Accept-Language: zh-CN\r\n\r\n"
        ))

        XCTAssertEqual(request?.method, "GET")
        XCTAssertEqual(request?.path, "/api/clipboard")
        XCTAssertEqual(request?.headers["host"], "10.0.0.2:17891")
        XCTAssertEqual(request?.headers["accept-language"], "zh-CN")
    }

    func testAcceptsHTTP10WithoutHost() {
        let request = HTTPRequestParser.parse(data("HEAD /download/ticket HTTP/1.0\r\n\r\n"))

        XCTAssertEqual(request?.method, "HEAD")
        XCTAssertEqual(request?.path, "/download/ticket")
    }

    func testRejectsUnsupportedHTTPVersionAndMissingHTTP11Host() {
        XCTAssertNil(HTTPRequestParser.parse(data("GET / HTTP/2\r\nHost: localhost\r\n\r\n")))
        XCTAssertNil(HTTPRequestParser.parse(data("GET / HTTP/1.1\r\n\r\n")))
    }

    func testRejectsMalformedOrDuplicateHeaders() {
        XCTAssertNil(HTTPRequestParser.parse(data(
            "GET / HTTP/1.1\r\nHost: localhost\r\nMalformed\r\n\r\n"
        )))
        XCTAssertNil(HTTPRequestParser.parse(data(
            "GET / HTTP/1.1\r\nHost: localhost\r\nHost: duplicate\r\n\r\n"
        )))
    }

    func testRejectsOversizedOrInvalidRequestTarget() {
        let oversizedTarget = "/" + String(repeating: "a", count: HTTPRequestParser.maximumRequestTargetLength)
        XCTAssertNil(HTTPRequestParser.parse(data(
            "GET \(oversizedTarget) HTTP/1.1\r\nHost: localhost\r\n\r\n"
        )))
        XCTAssertNil(HTTPRequestParser.parse(data(
            "GET /bad\u{0}path HTTP/1.1\r\nHost: localhost\r\n\r\n"
        )))
        XCTAssertNil(HTTPRequestParser.parse(data(
            "GET /path#fragment HTTP/1.1\r\nHost: localhost\r\n\r\n"
        )))
    }

    func testRejectsHeadersBeyondConfiguredLimit() {
        let request = data(
            "GET / HTTP/1.1\r\nHost: localhost\r\nX-Fill: " +
            String(repeating: "a", count: 128) +
            "\r\n\r\n"
        )

        XCTAssertNil(HTTPRequestParser.parse(request, maximumHeaderSize: 64))
    }

    private func data(_ value: String) -> Data {
        Data(value.utf8)
    }
}
