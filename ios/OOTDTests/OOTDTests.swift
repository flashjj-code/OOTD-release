import XCTest
@testable import OOTD

final class OOTDTests: XCTestCase {
    func testOnlyTailscaleHTTPSRoots() throws {
        let client = try XCTUnwrap(APIClient(" https://DEVICE.EXAMPLE.TS.NET/ "))
        XCTAssertEqual(client.base.absoluteString, "https://device.example.ts.net")
        for value in ["http://device.example.ts.net", "https://device.example.ts.net.example.org",
                      "https://*.ts.net", "https://user@device.example.ts.net", "https://user@device.example.ts.net:8443",
                      "https://device.example.ts.net/path", "https://example..ts.net", "https://device.example.ts.net?key"] {
            XCTAssertNil(APIClient(value), value)
        }
    }

    func testTailscalePortInRequests() throws {
        let host = "device.example.ts.net"
        let original = try XCTUnwrap(APIClient("https://" + host))
        XCTAssertEqual(original.serverKey, host)
        for port in [1, 443, 8443, 65535] {
            let address = "https://\(host):\(port)"
            let client = try XCTUnwrap(APIClient(address + "/"))
            XCTAssertEqual(client.base.absoluteString, address)
            XCTAssertEqual(client.serverKey, "\(host):\(port)")
            XCTAssertEqual(try client.apiURL("looks?page=2").absoluteString, address + "/api/looks?page=2")
        }
    }

    func testInvalidTailscalePortsAndOrigins() {
        for port in ["", "0", "65536", "123456", "-1", "+1", "1.5", "abc", "80:8443"] {
            XCTAssertNil(ServerAddress.parse("https://device.example.ts.net:" + port), port)
        }
        for address in ["http://device.example.ts.net:8443", "https://device.example.ts.net.evil:8443",
                        "https://device.example.ts.net:8443/path", "https://device.example.ts.net:8443?key",
                        "https://device.example.ts.net:8443#fragment", "https://device.example.ts.net:8443//"] {
            XCTAssertNil(APIClient(address), address)
        }
    }

    func testHealthRequiresVersion2AndRealPort() throws {
        let data = Data(#"{"ok":true,"apiVersion":2,"port":13210}"#.utf8)
        let health = try JSONDecoder().decode(Health.self, from: data)
        XCTAssertTrue(health.compatible)
        XCTAssertFalse(Health(ok: false, apiVersion: 2, port: 13210).compatible)
        XCTAssertFalse(Health(ok: true, apiVersion: 1, port: 13210).compatible)
        XCTAssertFalse(Health(ok: true, apiVersion: 2, port: 0).compatible)
    }
}
