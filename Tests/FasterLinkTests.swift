import XCTest
@testable import PhotosTracker

final class FasterLinkTests: XCTestCase {
    func testOfferOnlyWhenRouteIsWiredAndConnectionIsNot() {
        XCTAssertTrue(shouldOfferFasterLink(connectionIP: "10.0.0.5", routeIP: "10.0.0.9", connectionKind: .wifi, routeKind: .wired))
        XCTAssertFalse(shouldOfferFasterLink(connectionIP: "10.0.0.9", routeIP: "10.0.0.9", connectionKind: .wired, routeKind: .wired))
        XCTAssertFalse(shouldOfferFasterLink(connectionIP: "10.0.0.5", routeIP: "10.0.0.5", connectionKind: .wifi, routeKind: .wifi))
        XCTAssertFalse(shouldOfferFasterLink(connectionIP: "10.0.0.9", routeIP: "10.0.0.5", connectionKind: .wired, routeKind: .wifi))
        XCTAssertFalse(shouldOfferFasterLink(connectionIP: "10.0.0.5", routeIP: "10.0.0.9", connectionKind: .wifi, routeKind: .other))
        XCTAssertFalse(shouldOfferFasterLink(connectionIP: nil, routeIP: "10.0.0.9", connectionKind: .other, routeKind: .wired))
    }

    func testDestinationIconFollowsTheLink() {
        XCTAssertEqual(destinationIcon(link: nil), .disk)
        XCTAssertEqual(destinationIcon(link: .wifi), .wifi)
        XCTAssertEqual(destinationIcon(link: .wired), .ethernet)
        XCTAssertEqual(destinationIcon(link: .other), .network)
    }

    func testNetstatParserFindsTheShareConnection() {
        let out = """
        Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)
        tcp4       0      0  10.0.0.5.55123         10.0.0.2.445           ESTABLISHED
        tcp4       0      0  10.0.0.5.55200         10.0.0.2.443           ESTABLISHED
        tcp4       0      0  10.0.0.5.55300         10.0.0.7.445           TIME_WAIT
        tcp6       0      0  fe80::1.5000           fe80::2.445            ESTABLISHED
        """
        let c = establishedConnection(netstat: out, remoteIPs: ["10.0.0.2"], port: 445)
        XCTAssertEqual(c?.local, "10.0.0.5"); XCTAssertEqual(c?.remote, "10.0.0.2")
        XCTAssertNil(establishedConnection(netstat: out, remoteIPs: ["10.0.0.7"], port: 445))
        XCTAssertNil(establishedConnection(netstat: out, remoteIPs: ["10.0.0.2"], port: 548))
    }
}
