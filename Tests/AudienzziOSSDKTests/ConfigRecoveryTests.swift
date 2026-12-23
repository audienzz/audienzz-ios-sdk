import Foundation
import XCTest
@testable import AudienzziOSSDK

/// First launch without network: the first fetch fails and there is no cache. The SDK must keep
/// fetching until a config arrives, hand it over once, and post `auAdUnitConfigsDidChange` so remote
/// banners waiting for their config load. Before, nothing fetched again until the next launch.
@MainActor
final class ConfigRecoveryTests: XCTestCase {
    private final class StubProtocol: URLProtocol {
        static var online = false
        static var requests = 0
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.requests += 1
            guard Self.online else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let path = request.url!.path
            let body = path.hasSuffix("ad-configs")
                ? Data("[]".utf8)
                : Data(#"{"id":35,"prebidServer":{"url":"https://pbs.test","accountId":4242,"statusUrl":"https://pbs.test/status"}}"#.utf8)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                                                                  httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private let remote = AudienzzRemoteConfig.shared

    override func setUp() async throws {
        try await super.setUp()
        remote.resetForTesting()
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [StubProtocol.self] // Never call the real config service.
        remote.fetcher = RemoteConfigFetcher(session: URLSession(configuration: session))
        remote.configureRemote(remoteUrl: URL(string: "https://config.test/public/v1")!, publisherId: "35")
        StubProtocol.online = false
        StubProtocol.requests = 0
    }

    override func tearDown() async throws {
        remote.resetForTesting()
        try await super.tearDown()
    }

    func testRetriesUntilTheConfigArrivesThenStops() async throws {
        do { try await remote.fetchPublisherConfig(); XCTFail("offline, no cache: must fail") } catch {}
        remote.recoveryDelays = [0.05]
        let recovered = expectation(description: "config recovered")
        let posted = expectation(forNotification: .auAdUnitConfigsDidChange, object: nil)
        posted.assertForOverFulfill = false
        var accountId: String?
        var events: [String] = []
        let observer = NotificationCenter.default.addObserver(
            forName: .auAdUnitConfigsDidChange, object: nil, queue: .main
        ) { _ in events.append("configsDidChange") }
        defer { NotificationCenter.default.removeObserver(observer) }
        remote.startRecovery { config in
            accountId = config.prebidServer.accountId
            events.append("recovered")
            recovered.fulfill()
        }
        XCTAssertTrue(remote.isRecoveringConfig)

        while StubProtocol.requests < 3 { try await Task.sleep(nanoseconds: 20_000_000) } // Retries fail.
        XCTAssertTrue(remote.isRecoveringConfig, "keeps trying while offline")

        StubProtocol.online = true
        await fulfillment(of: [recovered, posted], timeout: 5)
        XCTAssertEqual(accountId, "4242")
        XCTAssertEqual(events, ["recovered", "configsDidChange"],
                       "views waiting for a config must load only after Prebid has the publisher config")
        XCTAssertFalse(remote.isRecoveringConfig, "stops once the config is there")
    }

    func testNetworkBackRetriesAtOnce() async throws {
        do { try await remote.fetchPublisherConfig() } catch {}
        remote.recoveryDelays = [60] // The timer alone would not fire in this test.
        let recovered = expectation(description: "config recovered")
        remote.startRecovery { _ in recovered.fulfill() }

        StubProtocol.online = true
        remote.simulateNetworkBackForTesting()
        await fulfillment(of: [recovered], timeout: 5)
    }

    func testNoRecoveryWhenAConfigIsThere() async throws {
        StubProtocol.online = true
        try await remote.fetchPublisherConfig()
        remote.startRecovery { _ in XCTFail("nothing to recover") }
        XCTAssertFalse(remote.isRecoveringConfig)
    }
}
