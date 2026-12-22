import XCTest
@testable import SwitchboardCore

final class ReadinessTests: XCTestCase {
    func testStatusCodes() {
        for code in [200, 204, 301, 302, 401, 404, 500] { XCTAssertTrue(Readiness.isReady(statusCode: code), "\(code)") }
        for code in [502, 503, 504] { XCTAssertFalse(Readiness.isReady(statusCode: code), "\(code)") }
    }

    func testErrors() {
        XCTAssertFalse(Readiness.isReady(error: .cannotConnectToHost))
        XCTAssertFalse(Readiness.isReady(error: .timedOut))
        XCTAssertTrue(Readiness.isReady(error: .badServerResponse))
        XCTAssertTrue(Readiness.isReady(error: .networkConnectionLost))
        XCTAssertTrue(Readiness.isReady(error: .serverCertificateUntrusted))
    }
}
