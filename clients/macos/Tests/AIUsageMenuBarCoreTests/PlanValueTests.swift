import Foundation
import XCTest
@testable import AIUsageMenuBarCore

final class PlanValueTests: XCTestCase {
    func testDecemberUpgradesKeepEndedPlansInHistory() throws {
        let response = try decode("""
            {"accounts": [
                {"id":"claude","provider":"claude","plan":"max_5x","firstDay":"2026-11-02","lastDay":"2026-12-02",
                 "lastSeenAt":"2026-12-02T09:00:00Z",
                 "days":[{"day":"2026-12-01","nano":110,"tokens":11,"priced":8},
                         {"day":"2026-12-02","nano":50,"tokens":5,"priced":5}]},
                {"id":"claude","provider":"claude","plan":"max_20x","firstDay":"2026-12-02","lastDay":"2026-12-15",
                 "firstSeenAt":"2026-12-02T10:00:00Z","lastSeenAt":"2026-12-15T12:00:00Z",
                 "days":[{"day":"2026-12-02","nano":220,"tokens":22,"priced":22}]},
                {"id":"openai","provider":"codex","plan":"prolite","firstDay":"2026-11-11","lastDay":"2026-12-11",
                 "lastSeenAt":"2026-12-11T08:00:00Z",
                 "days":[{"day":"2026-12-10","nano":330,"tokens":33,"priced":33},
                         {"day":"2026-12-11","nano":70,"tokens":7,"priced":7}]},
                {"id":"openai","provider":"codex","plan":"pro","firstDay":"2026-12-11","lastDay":"2026-12-15",
                 "firstSeenAt":"2026-12-11T00:00:00Z","lastSeenAt":"2026-12-15T11:00:00Z",
                 "days":[{"day":"2026-12-11","nano":440,"tokens":44,"priced":44}]}
            ]}
            """)
        let now = instant("2026-12-15")
        var settings = PlanSettings()
        let current = response.rows(monthsAgo: 0, settings: settings, now: now)
        XCTAssertEqual(current.map(\.plan), ["max_20x", "pro"])
        XCTAssertEqual(current.map(\.title), ["Claude Ultra", "ChatGPT Pro"])
        XCTAssertEqual(current.map(\.fee), [200, 200])
        XCTAssertEqual(current.map(\.tokens), [22, 44])
        XCTAssertEqual(current.map(\.daysLeft), [18, 27])
        XCTAssertEqual(current.map(\.hasFullCoverage), [false, true])
        let history = response.rows(monthsAgo: 1, settings: settings, now: now)
        XCTAssertEqual(history.map(\.plan), ["max_5x", "prolite"])
        XCTAssertEqual(history.map(\.fee), [100, 100])
        XCTAssertEqual(history.map(\.priced), [13, 40])
        XCTAssertEqual(history.map(\.end), [instant("2026-12-03"), instant("2026-12-12")])
        XCTAssertEqual((current + history).reduce(0) { $0 + $1.tokens }, 122)
        XCTAssertEqual(response.historyMonths(settings: settings, now: now), [0, 1])
        settings.setPeriodFee(98, rowID: history[0].id)
        XCTAssertEqual(response.rows(monthsAgo: 1, settings: settings, now: now).map(\.fee), [98, 100])
    }

    func testDay31ClampsFebruaryThenReturnsToDay31() throws {
        let response = try decode("""
            {"accounts":[{"id":"a","provider":"codex","plan":"plus","firstDay":"2027-01-31","lastDay":"2027-03-30",
            "days":[{"day":"2027-02-27","nano":200,"tokens":20,"priced":20},
                    {"day":"2027-02-28","nano":300,"tokens":30,"priced":30}]}]}
            """)
        var settings = PlanSettings()
        settings.setDay(31, id: "a")
        let today = instant("2027-03-30")
        let current = try XCTUnwrap(response.rows(monthsAgo: 0, settings: settings, now: today).first)
        XCTAssertEqual(current.start, instant("2027-02-28"))
        XCTAssertEqual(current.end, instant("2027-03-31"))
        XCTAssertEqual(current.daysLeft, 1)
        XCTAssertEqual(current.tokens, 30)
        let previous = try XCTUnwrap(response.rows(monthsAgo: 1, settings: settings, now: today).first)
        XCTAssertEqual(previous.start, instant("2027-01-31"))
        XCTAssertEqual(previous.end, current.start)
        XCTAssertEqual(previous.tokens, 20)
    }

    func testMidCycleUpgradeUsesASeparateFeeForTheShortPeriod() throws {
        let response = try decode("""
            {"accounts":[
                {"id":"a","provider":"codex","plan":"plus","firstDay":"2026-12-11","lastDay":"2026-12-13",
                 "lastSeenAt":"2026-12-13T11:01:00Z","days":[{"day":"2026-12-13","nano":100,"tokens":10,"priced":10}]},
                {"id":"a","provider":"codex","plan":"pro","firstDay":"2026-12-13","lastDay":"2026-12-13",
                 "lastSeenAt":"2026-12-13T20:00:00Z","days":[{"day":"2026-12-13","nano":200,"tokens":20,"priced":20}]}
            ]}
            """)
        let today = instant("2026-12-13")
        var settings = PlanSettings()
        settings.setFee(22, id: "a", plan: "plus")
        let current = try XCTUnwrap(response.rows(monthsAgo: 0, settings: settings, now: today).first)
        XCTAssertEqual(current.plan, "pro")
        XCTAssertEqual(current.start, today)
        XCTAssertTrue(current.isShortPeriod)
        XCTAssertNil(current.fee)
        let short = try XCTUnwrap(response.rows(monthsAgo: 1, settings: settings, now: today).first)
        XCTAssertEqual(short.plan, "plus")
        XCTAssertTrue(short.isShortPeriod)
        XCTAssertNil(short.fee)
        XCTAssertEqual(short.tokens, 10)
        settings.setPeriodFee(4.5, rowID: short.id)
        let edited = try XCTUnwrap(response.rows(monthsAgo: 1, settings: settings, now: today).first)
        XCTAssertEqual(edited.fee, 4.5)
    }

    func testMissingUsageAndMeasuredZeroRemainDistinct() throws {
        let response = try decode("""
            {"accounts":[{"id":"a","provider":"codex","plan":"unknown","firstDay":"2026-10-01","lastDay":"2026-12-10",
            "days":[{"day":"2026-10-01","nano":0,"tokens":0,"priced":0}]}]}
            """)
        let today = instant("2026-12-11")
        let settings = PlanSettings()
        let current = try XCTUnwrap(response.rows(monthsAgo: 0, settings: settings, now: today).first)
        XCTAssertFalse(current.hasData)
        XCTAssertFalse(current.hasFullCoverage)
        XCTAssertEqual(current.billingDay, 0)
        XCTAssertFalse(current.usesCalendarMonth)
        XCTAssertNil(current.fee)
        let october = try XCTUnwrap(response.rows(monthsAgo: 2, settings: settings, now: today).first)
        XCTAssertTrue(october.hasData)
        XCTAssertFalse(october.hasFullCoverage)
        XCTAssertEqual(october.tokens, 0)
        XCTAssertEqual(response.historyMonths(settings: settings, now: today), [2])
    }

    func testStaleAccountOnlyAppearsInHistoryAndKeepsConfirmedUsageAfterMidnight() throws {
        let response = try decode("""
            {"accounts":[{"id":"a","provider":"codex","plan":"team","firstDay":"2026-11-08","lastDay":"2026-11-13",
            "lastSeenAt":"2026-11-13T23:42:00Z","days":[{"day":"2026-11-14","nano":100,"tokens":10,"priced":10}]}]}
            """)
        let today = instant("2026-12-12")
        let settings = PlanSettings()
        XCTAssertTrue(response.rows(monthsAgo: 0, settings: settings, now: today).isEmpty)
        let previous = try XCTUnwrap(response.rows(monthsAgo: 1, settings: settings, now: today).first)
        XCTAssertEqual(previous.title, "ChatGPT Business")
        XCTAssertEqual(previous.tokens, 10)
        XCTAssertEqual(response.historyMonths(settings: settings, now: today), [1])
    }

    func testAntigravityUsesCalendarMonthsUntilItsRenewalDayIsSet() throws {
        let response = try decode("""
            {"accounts":[{"id":"agy-all","provider":"google","plan":"antigravity",
            "firstDay":"2026-10-31","lastDay":"2026-12-15",
            "days":[{"day":"2026-11-30","nano":100,"tokens":10,"priced":10},
                    {"day":"2026-12-01","nano":200,"tokens":20,"priced":20},
                    {"day":"2026-12-09","nano":300,"tokens":30,"priced":30}]}]}
            """)
        let today = instant("2026-12-15")
        var settings = PlanSettings()
        let calendar = try XCTUnwrap(response.rows(monthsAgo: 0, settings: settings, now: today).first)
        XCTAssertEqual(calendar.title, "Antigravity")
        XCTAssertEqual(calendar.accountID, "agy-all")
        XCTAssertTrue(calendar.usesCalendarMonth)
        XCTAssertTrue(calendar.hasFullCoverage)
        XCTAssertEqual(calendar.billingDay, 0)
        XCTAssertEqual(calendar.daysLeft, 0)
        XCTAssertNil(calendar.fee)
        XCTAssertEqual(calendar.start, instant("2026-12-01"))
        XCTAssertEqual(calendar.end, instant("2027-01-01"))
        XCTAssertEqual(calendar.tokens, 50)
        XCTAssertEqual(response.rows(monthsAgo: 1, settings: settings, now: today).first?.tokens, 10)
        XCTAssertEqual(response.historyMonths(settings: settings, now: today), [0, 1])
        let noJanuaryUsage = try XCTUnwrap(response.rows(
            monthsAgo: 0, settings: settings, now: instant("2027-01-15")
        ).first)
        XCTAssertTrue(noJanuaryUsage.usesCalendarMonth)
        XCTAssertFalse(noJanuaryUsage.hasData)
        XCTAssertEqual(noJanuaryUsage.start, instant("2027-01-01"))

        settings.setFee(19.99, id: "agy-all", plan: "antigravity")
        XCTAssertEqual(response.rows(monthsAgo: 0, settings: settings, now: today).first?.fee, 19.99)
        settings.setDay(8, id: "agy-all")
        let billed = try XCTUnwrap(response.rows(monthsAgo: 0, settings: settings, now: today).first)
        XCTAssertFalse(billed.usesCalendarMonth)
        XCTAssertEqual(billed.billingDay, 8)
        XCTAssertEqual(billed.daysLeft, 24)
        XCTAssertEqual(billed.start, instant("2026-12-08"))
        XCTAssertEqual(billed.end, instant("2027-01-08"))
        XCTAssertEqual(billed.fee, 19.99)
        XCTAssertEqual(billed.tokens, 30)
        XCTAssertEqual(response.rows(monthsAgo: 1, settings: settings, now: today).first?.tokens, 30)
    }

    func testAntigravityStartsNewMonthAtBeijingMidnight() throws {
        let response = try decode("""
            {"accounts":[
                {"id":"agy-all","provider":"google","plan":"antigravity",
                 "firstDay":"2026-12-31","lastDay":"2027-01-01",
                 "firstSeenAt":"2026-12-31T15:50:00Z","lastSeenAt":"2026-12-31T16:10:00Z",
                 "days":[{"day":"2026-12-31","nano":100,"tokens":10,"priced":10},
                         {"day":"2027-01-01","nano":200,"tokens":20,"priced":20}]},
                {"id":"codex","provider":"codex","plan":"plus",
                 "firstDay":"2026-12-01","lastDay":"2026-12-31",
                 "days":[{"day":"2026-12-31","nano":300,"tokens":30,"priced":30}]}
            ]}
            """)
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-31T16:15:00Z"))
        var settings = PlanSettings()
        settings.setDay(1, id: "codex")
        let current = response.rows(monthsAgo: 0, settings: settings, now: now)
        let agy = try XCTUnwrap(current.first { $0.accountID == "agy-all" })
        let codex = try XCTUnwrap(current.first { $0.accountID == "codex" })
        XCTAssertEqual(agy.start, instant("2027-01-01"))
        XCTAssertEqual(agy.end, instant("2027-02-01"))
        XCTAssertEqual(agy.tokens, 20)
        XCTAssertEqual(codex.start, instant("2026-12-01"))
        XCTAssertEqual(codex.daysLeft, 1)
        XCTAssertEqual(codex.tokens, 30)
        XCTAssertEqual(response.historyMonths(settings: settings, now: now), [0, 1])
        XCTAssertEqual(response.rows(monthsAgo: 1, settings: settings, now: now).first?.tokens, 10)

        settings.setDay(1, id: "agy-all")
        let billed = try XCTUnwrap(response.rows(monthsAgo: 0, settings: settings, now: now)
            .first { $0.accountID == "agy-all" })
        XCTAssertEqual(billed.daysLeft, 31)
        XCTAssertEqual(billed.tokens, 20)
    }

    func testSettingsPersistOverrideAndKeepSeparateAccounts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = PlanSettings.load(root: root)
        settings.setDay(9, id: "a")
        settings.setFee(0, id: "a", plan: "team")
        settings.setFee(.infinity, id: "a", plan: "team")
        settings.setDay(32, id: "a")
        try settings.save(root: root)
        let response = try decode("""
            {"accounts":[
                {"id":"a","provider":"codex","plan":"team","firstDay":"2026-12-01","lastDay":"2026-12-12","days":[]},
                {"id":"b","provider":"codex","plan":"team","firstDay":"2026-12-01","lastDay":"2026-12-12","days":[]}
            ]}
            """)
        let rows = response.rows(monthsAgo: 0, settings: .load(root: root), now: instant("2026-12-13"))
        XCTAssertEqual(rows.map(\.billingDay), [9, 8])
        XCTAssertEqual(rows.map(\.fee), [0, 25])
        XCTAssertEqual(Set(rows.map(\.id)).count, 2)
    }

    private func decode(_ json: String) throws -> PlanValueResponse {
        try JSONDecoder().decode(PlanValueResponse.self, from: Data(json.utf8))
    }

    private func instant(_ date: String) -> Date {
        ISO8601DateFormatter().date(from: date + "T00:00:00Z")!
    }
}
