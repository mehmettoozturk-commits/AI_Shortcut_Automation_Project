import Foundation
import XCTest
@testable import AutomationCore

/// Terminal 3xx and mismatched-response fixtures never reach DNS.
/// Redirect delegate behavior is tested separately, because a custom
/// URLProtocol's wasRedirectedTo lifecycle cannot model a declined redirect.
private final class FenceURLProtocol: URLProtocol {
    enum Mode { case redirect(Int, sameOrigin: Bool), mismatchedResponse, normal }
    static let lock = NSLock()
    static var mode: Mode = .normal
    static var captured: [URLRequest] = []
    static func reset(_ mode: Mode) {
        lock.lock(); defer { lock.unlock() }
        self.mode = mode
        captured = []
    }
    static func requests() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return captured
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.captured.append(request)
        let mode = Self.mode, count = Self.captured.count
        Self.lock.unlock()
        let fixtureDestination = URL(string: "https://destination.example.invalid:3443/other")!
        if case .redirect(let status, let sameOrigin) = mode, count == 1 {
            let destination = sameOrigin ? request.url!.deletingLastPathComponent().appendingPathComponent("other") : fixtureDestination
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Location": destination.absoluteString])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let responseURL: URL
        if case .mismatchedResponse = mode { responseURL = fixtureDestination }
        else { responseURL = request.url! }
        let response = HTTPURLResponse(url: responseURL, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"userId":"dummy","sessionToken":"dummy","status":"created"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class BackendOriginFenceTests: XCTestCase {
    private let fixture = URL(string: "https://trusted.example.invalid:3443")!
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FenceURLProtocol.self]
        config.timeoutIntervalForResource = 3
        return URLSession(configuration: config)
    }

    func testAccountBackendRejectsNonOriginURLs() {
        for raw in [
            "https://user@trusted.example.invalid",
            "https://trusted.example.invalid/other",
            "https://trusted.example.invalid?query=fixture",
            "https://trusted.example.invalid#fragment",
            "https://trusted.example.invalid:0",
        ] {
            XCTAssertThrowsError(try URLSessionAccountAuthBackend(baseURL: URL(string: raw)!))
        }
    }

    func testDebugPlanAcceptsOnlyExactPlanEndpoint() {
        for raw in ["http://localhost:3000/other", "https://trusted.example.invalid/plan?x=fixture",
                    "https://trusted.example.invalid:0/plan"] {
            XCTAssertNil(BackendURLConfiguration.resolve(buildValue: nil, debugOverride: raw, isDebug: true))
        }
    }

    func testReservedOriginAndDebugOverrideCannotBecomeReleaseOrigin() throws {
        let reservedPlan = try XCTUnwrap(URL(string: "https://release.example.invalid/plan"))
        XCTAssertNil(BackendURLConfiguration.resolve(buildValue: reservedPlan.absoluteString,
            debugOverride: nil, isDebug: false))
        XCTAssertNil(BackendURLConfiguration.resolve(buildValue: nil,
            debugOverride: reservedPlan.absoluteString, isDebug: false))
        XCTAssertNil(BackendURLConfiguration.resolveAuth(
            buildValue: reservedPlan.deletingLastPathComponent().absoluteString,
            debugOverride: fixture.absoluteString, isDebug: false, planURL: reservedPlan))
    }

    func testDebugAuthMustMatchExplicitHTTPSPlanOrigin() throws {
        let plan = fixture.appendingPathComponent("plan")
        XCTAssertEqual(BackendURLConfiguration.resolveAuth(buildValue: nil,
            debugOverride: fixture.absoluteString, isDebug: true, planURL: plan), fixture)
        for raw in ["https://other.example.invalid:3443", "https://trusted.example.invalid:443",
                    "https://trusted.example.invalid:3443/other", "http://trusted.example.invalid:3443"] {
            XCTAssertNil(BackendURLConfiguration.resolveAuth(buildValue: nil,
                debugOverride: raw, isDebug: true, planURL: plan))
        }
    }

    func testSharedBoundSessionRejectsAllRedirectDecisionsAndAmbientHeaders() throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FenceURLProtocol.self]
        config.httpAdditionalHeaders = ["Authorization": "dummy", "Cookie": "dummy", "Proxy-Authorization": "dummy"]
        let template = URLSession(configuration: config)
        defer { template.invalidateAndCancel() }
        let bound = BackendSessionFence.bind(template)
        defer { bound.invalidateAndCancel() }
        let delegate = try XCTUnwrap(bound.delegate as? PlanCredentialRedirectBlocker)
        XCTAssertNil(bound.configuration.urlCache)
        XCTAssertNil(bound.configuration.urlCredentialStorage)
        XCTAssertNil(bound.configuration.httpCookieStorage)
        XCTAssertFalse(bound.configuration.httpShouldSetCookies)
        XCTAssertEqual(bound.configuration.httpAdditionalHeaders?.count ?? 0, 0)
        let request = URLRequest(url: fixture.appendingPathComponent("plan"))
        let task = bound.dataTask(with: request)
        defer { task.cancel() }
        for status in [301, 302, 303, 307, 308] {
            for destination in [fixture.appendingPathComponent("other"), URL(string: "https://other.example.invalid/plan")!,
                                URL(string: "http://trusted.example.invalid:3443/plan")!] {
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
                var called = false
                delegate.urlSession(bound, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: destination)) {
                    called = true
                    XCTAssertNil($0)
                }
                XCTAssertTrue(called)
            }
        }
    }

    func testAccountTerminalRedirectResponseRejected() async throws {
        for status in [301, 302, 303, 307, 308] {
          for sameOrigin in [true, false] {
            FenceURLProtocol.reset(.redirect(status, sameOrigin: sameOrigin))
            let s = session(); defer { s.invalidateAndCancel() }
            let backend = try URLSessionAccountAuthBackend(baseURL: fixture, session: s)
            do {
                _ = try await backend.exchange(identityToken: "dummy-proof", challenge: AppleAuthChallenge(id: "dummy", nonce: "dummy"))
                XCTFail("Redirect must not authorize")
            } catch {}
            XCTAssertEqual(FenceURLProtocol.requests().count, 1)
          }
        }
    }

    func testGuestPlanTerminalRedirectResponseRejected() async throws {
        for status in [301, 302, 303, 307, 308] {
          for sameOrigin in [true, false] {
            FenceURLProtocol.reset(.redirect(status, sameOrigin: sameOrigin))
            let s = session(); defer { s.invalidateAndCancel() }
            let transport = URLSessionPlanTransport(url: fixture.appendingPathComponent("plan"), session: s)
            do {
                _ = try await transport.send(requestBody: Data("dummy prompt".utf8))
                XCTFail("Redirect must not be accepted")
            } catch {}
            XCTAssertEqual(FenceURLProtocol.requests().count, 1)
          }
        }
    }

    func testMismatchedFinalResponseRejectedEvenWithoutRedirectCallback() async throws {
        FenceURLProtocol.reset(.mismatchedResponse)
        let s = session(); defer { s.invalidateAndCancel() }
        let backend = try URLSessionAccountAuthBackend(baseURL: fixture, session: s)
        do {
            _ = try await backend.exchange(identityToken: "dummy", challenge: AppleAuthChallenge(id: "dummy", nonce: "dummy"))
            XCTFail("Mismatched response origin must not authorize")
        } catch {}
        let transport = URLSessionPlanTransport(url: fixture.appendingPathComponent("plan"), session: s)
        do {
            _ = try await transport.send(requestBody: Data())
            XCTFail("Mismatched response origin must not be accepted")
        } catch {}
        XCTAssertEqual(FenceURLProtocol.requests().count, 2)
    }
}
