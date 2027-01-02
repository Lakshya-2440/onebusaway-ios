//
//  AlarmQuietHoursPolicyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
final class AlarmQuietHoursPolicyTests: OBATestCase {

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(year: Int = 2027, month: Int = 1, day: Int = 15, hour: Int, minute: Int) throws -> Date {
        try #require(utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    @Test func `Disabled policy never suppresses any minute of day`() {
        let policy = AlarmQuietHoursPolicy(isEnabled: false, startHour: 22, endHour: 7)

        #expect(!policy.contains(minuteOfDay: 22 * 60))
        #expect(!policy.contains(minuteOfDay: 0))
        #expect(!policy.contains(minuteOfDay: 6 * 60 + 59))
    }

    @Test func `Equal start and end defines an empty window`() {
        let policy = AlarmQuietHoursPolicy(isEnabled: true, startHour: 22, endHour: 22)

        #expect(!policy.contains(minuteOfDay: 22 * 60))
        #expect(!policy.contains(minuteOfDay: 0))
    }

    @Test func `Overnight wrap 22:00 to 07:00 enforces exact half-open boundaries`() {
        let policy = AlarmQuietHoursPolicy(isEnabled: true, startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        #expect(policy.wrapsOvernight)

        // Just before start (21:59) -> allowed
        #expect(!policy.contains(minuteOfDay: 21 * 60 + 59))
        // Exact start (22:00) -> quiet (inclusive)
        #expect(policy.contains(minuteOfDay: 22 * 60))
        // Late evening & midnight & early morning -> quiet
        #expect(policy.contains(minuteOfDay: 23 * 60 + 59))
        #expect(policy.contains(minuteOfDay: 0))
        #expect(policy.contains(minuteOfDay: 6 * 60 + 59))
        // Exact end (07:00) -> allowed (exclusive)
        #expect(!policy.contains(minuteOfDay: 7 * 60))
        #expect(!policy.contains(minuteOfDay: 12 * 60))
    }

    @Test func `Same-day window 09:00 to 17:00 enforces exact half-open boundaries`() {
        let policy = AlarmQuietHoursPolicy(isEnabled: true, startHour: 9, startMinute: 0, endHour: 17, endMinute: 0)
        #expect(!policy.wrapsOvernight)

        #expect(!policy.contains(minuteOfDay: 8 * 60 + 59))
        #expect(policy.contains(minuteOfDay: 9 * 60))
        #expect(policy.contains(minuteOfDay: 16 * 60 + 59))
        #expect(!policy.contains(minuteOfDay: 17 * 60))
    }

    @Test func `WallClock driven by TestClock steps deterministically across overnight wrap boundaries`() throws {
        let calendar = utcCalendar
        let policy = AlarmQuietHoursPolicy(isEnabled: true, startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)

        let start = try date(day: 15, hour: 21, minute: 59)
        let testClock = TestClock()
        let wallClock = WallClock(referenceDate: start, clock: testClock)

        // 21:59 -> outside Quiet Hours
        #expect(!policy.isActive(using: wallClock, calendar: calendar))

        // +1m -> 22:00 (exact start) -> inside Quiet Hours
        testClock.advance(bySeconds: 60)
        #expect(policy.isActive(using: wallClock, calendar: calendar))

        // +2h -> 00:00 (midnight) -> still inside Quiet Hours
        testClock.advance(bySeconds: 2 * 3600)
        #expect(policy.isActive(using: wallClock, calendar: calendar))

        // +6h 59m -> 06:59 -> still inside Quiet Hours
        testClock.advance(bySeconds: 6 * 3600 + 59 * 60)
        #expect(policy.isActive(using: wallClock, calendar: calendar))

        // +1m -> 07:00 (exact end) -> outside Quiet Hours
        testClock.advance(bySeconds: 60)
        #expect(!policy.isActive(using: wallClock, calendar: calendar))
    }
}
