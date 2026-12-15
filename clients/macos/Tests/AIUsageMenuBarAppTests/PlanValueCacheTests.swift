import XCTest
import AIUsageMenuBarCore
@testable import AIUsageMenuBarApp

@MainActor
final class PlanValueCacheTests: XCTestCase {
    func testReuseExpiryInvalidationAndAccessChanges() async throws {
        let cache = PlanValueCache()
        let data = try JSONDecoder().decode(PlanValueResponse.self, from: Data(#"{"accounts":[]}"#.utf8))
        let config = MenuBarRuntimeConfig(serverURL: "https://example.org", token: nil, dashboardURL: nil, defaultPeriod: "today")
        let other = MenuBarRuntimeConfig(serverURL: "https://example.org", token: "other", dashboardURL: nil, defaultPeriod: "today")
        let now = Date(timeIntervalSince1970: 86400)
        var count = 0
        let fetch: @MainActor () async throws -> PlanValueResponse = { count += 1; return data }
        for interval in [0.0, 1, 299] {
            _ = try await cache.load(for: config, at: now.addingTimeInterval(interval), fetch: fetch)
        }
        XCTAssertEqual(count, 1)
        XCTAssertNotNil(cache.snapshot(for: config, at: now.addingTimeInterval(300)))
        XCTAssertNil(cache.snapshot(for: other, at: now))
        _ = try await cache.load(for: config, at: now.addingTimeInterval(300), fetch: fetch)
        XCTAssertEqual(count, 2)
        cache.invalidate()
        XCTAssertNil(cache.snapshot(for: config, at: now))
        _ = try await cache.load(for: config, at: now.addingTimeInterval(57599), fetch: fetch)
        _ = try await cache.load(for: config, at: now.addingTimeInterval(57600), fetch: fetch)
        XCTAssertEqual(count, 4)
        _ = try await cache.load(for: config, at: now.addingTimeInterval(86399), fetch: fetch)
        _ = try await cache.load(for: config, at: now.addingTimeInterval(86400), fetch: fetch)
        XCTAssertEqual(count, 6)
        do {
            _ = try await cache.load(for: config, at: now.addingTimeInterval(87000)) {
                throw MobileSummaryClientError.statusCode(401)
            }
            XCTFail("Expected failure")
        } catch { XCTAssertTrue(PlanValueCache.denied(error)) }
        XCTAssertNil(cache.snapshot(for: config, at: now.addingTimeInterval(87000)))
    }
}
