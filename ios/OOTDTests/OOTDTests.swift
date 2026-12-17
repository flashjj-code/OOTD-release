import XCTest
@testable import OOTD

final class OOTDTests: XCTestCase {
    func testOnlyTailscaleHTTPSRoots() throws {
        let client = try XCTUnwrap(APIClient(" https://Home.demo.ts.net/ "))
        XCTAssertEqual(client.base.absoluteString, "https://home.demo.ts.net")
        for value in ["http://home.demo.ts.net", "https://home.ts.net.example.org",
                      "https://*.ts.net", "https://user@home.ts.net", "https://user@home.ts.net:8443",
                      "https://home.ts.net/path", "https://home..ts.net", "https://home.ts.net?key"] {
            XCTAssertNil(APIClient(value), value)
        }
    }

    func testTailscalePortInRequests() throws {
        let host = "jimmydesktop.tail2400ba.ts.net"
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
            XCTAssertNil(ServerAddress.parse("https://home.demo.ts.net:" + port), port)
        }
        for address in ["http://home.demo.ts.net:8443", "https://home.ts.net.evil:8443",
                        "https://home.ts.net:8443/path", "https://home.ts.net:8443?key",
                        "https://home.ts.net:8443#fragment", "https://home.ts.net:8443//"] {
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
