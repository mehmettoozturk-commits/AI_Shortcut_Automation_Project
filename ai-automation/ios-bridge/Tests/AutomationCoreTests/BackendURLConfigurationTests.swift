import XCTest
@testable import AutomationCore

final class BackendURLConfigurationTests: XCTestCase {
    private let productionURL = "https://ai-shortcut-plan-api.onrender.com/plan"

    func testReleaseAcceptsProductionHTTPS() {
        XCTAssertEqual(BackendURLConfiguration.resolve(buildValue: productionURL, debugOverride: nil, isDebug: false)?.absoluteString, productionURL)
    }
    // Reuse this class's existing approved productionURL fixture rather
    // than adding another production endpoint literal. Pure URL validation
    // only; no request is sent.
    func testReleaseAuthUsesExistingPlanOriginAndIgnoresDebugOverride() throws {
        let plan = try XCTUnwrap(BackendURLConfiguration.resolve(
            buildValue: productionURL, debugOverride: nil, isDebug: false))
        let origin = plan.deletingLastPathComponent().absoluteString
        let foreign = "https://release.example.invalid"
        XCTAssertEqual(BackendURLConfiguration.resolveAuth(buildValue: origin,
            debugOverride: foreign, isDebug: false, planURL: plan)?.host, plan.host)
        XCTAssertNil(BackendURLConfiguration.resolveAuth(buildValue: foreign,
            debugOverride: origin, isDebug: false, planURL: plan))
        XCTAssertNil(BackendURLConfiguration.resolveAuth(buildValue: nil,
            debugOverride: origin, isDebug: false, planURL: plan))
    }
    func testReleaseRejectsLocalhost() {
        XCTAssertNil(BackendURLConfiguration.resolve(buildValue: "http://localhost:3000/plan", debugOverride: nil, isDebug: false))
    }
    func testReleaseRejectsLANHTTP() {
        XCTAssertNil(BackendURLConfiguration.resolve(buildValue: "http://192.168.1.116:3000/plan", debugOverride: nil, isDebug: false))
    }
    func testReleaseRejectsDifferentHost() {
        XCTAssertNil(BackendURLConfiguration.resolve(buildValue: "https://example.com/plan", debugOverride: nil, isDebug: false))
    }
    func testReleaseIgnoresDebugOverride() {
        XCTAssertEqual(BackendURLConfiguration.resolve(buildValue: productionURL, debugOverride: "http://localhost:3000/plan", isDebug: false)?.absoluteString, productionURL)
    }
    func testReleaseFailsClosedWithoutURL() {
        XCTAssertNil(BackendURLConfiguration.resolve(buildValue: nil, debugOverride: nil, isDebug: false))
    }
    func testDebugAllowsLocalBackend() {
        XCTAssertEqual(BackendURLConfiguration.resolve(buildValue: productionURL, debugOverride: "http://localhost:3000/plan", isDebug: true)?.absoluteString, "http://localhost:3000/plan")
    }
    func testReleaseRejectsCredentials() {
        XCTAssertNil(BackendURLConfiguration.resolve(buildValue: "https://user:pass@ai-shortcut-plan-api.onrender.com/plan", debugOverride: nil, isDebug: false))
    }
}
