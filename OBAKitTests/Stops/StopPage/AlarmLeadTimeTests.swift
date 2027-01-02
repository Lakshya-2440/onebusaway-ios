import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class AlarmLeadTimeTests {
    @Test func `Request within range passes through`() {
        #expect(AlarmLeadTime.clamped(5, minutesUntilDeparture: 20) == 5)
    }

    @Test func `Clamps to maximum 15`() {
        #expect(AlarmLeadTime.clamped(30, minutesUntilDeparture: 60) == 15)
    }

    @Test func `Clamps to minimum 1`() {
        #expect(AlarmLeadTime.clamped(0, minutesUntilDeparture: 20) == 1)
    }

    @Test func `Capped below minutes until departure`() {
        // A buzz can't be scheduled for a moment that's already passed.
        #expect(AlarmLeadTime.clamped(10, minutesUntilDeparture: 4) == 3)
    }

    @Test func `Departure too soon returns nil`() {
        // Matches StopViewModel.canCreateAlarm: requires arrivalDepartureMinutes > 1.
        #expect(AlarmLeadTime.clamped(5, minutesUntilDeparture: 1) == nil)
        #expect(AlarmLeadTime.clamped(5, minutesUntilDeparture: 0) == nil)
    }

    @Test func `Presets match 1, 5, 10, 15 minutes and default clamping bounds them`() {
        #expect(AlarmLeadTime.presets == [1, 5, 10, 15])
        #expect(AlarmLeadTime.clampedDefault(0) == 1)
        #expect(AlarmLeadTime.clampedDefault(1) == 1)
        #expect(AlarmLeadTime.clampedDefault(5) == 5)
        #expect(AlarmLeadTime.clampedDefault(10) == 10)
        #expect(AlarmLeadTime.clampedDefault(15) == 15)
        #expect(AlarmLeadTime.clampedDefault(30) == 15)
    }

    @Test func `Available presets filter out presets at or past departure and departing-now trips`() {
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 0).isEmpty)
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 1).isEmpty)
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 2) == [1])
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 5) == [1])
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 6) == [1, 5])
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 10) == [1, 5])
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 11) == [1, 5, 10])
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 15) == [1, 5, 10])
        #expect(AlarmLeadTime.availablePresets(minutesUntilDeparture: 16) == [1, 5, 10, 15])
    }

    @Test func `Departing-now validity flips deterministically as TestClock advances`() throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let testClock = TestClock()
        let wallClock = WallClock(referenceDate: baseDate, clock: testClock)

        // Departure is 6 minutes + 30 seconds after baseDate (6 full minutes away).
        let departureTime = Int(baseDate.timeIntervalSinceReferenceDate) + 6 * 60 + 30
        let departure = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: departureTime,
            scheduledDeparture: departureTime
        )

        #expect(AlarmLeadTime.canSchedule(for: departure, at: wallClock.now))
        #expect(AlarmLeadTime.isValid(leadTimeMinutes: 5, for: departure, at: wallClock.now))
        #expect(!AlarmLeadTime.isValid(leadTimeMinutes: 6, for: departure, at: wallClock.now))
        #expect(!AlarmLeadTime.isValid(leadTimeMinutes: 10, for: departure, at: wallClock.now))

        // Advance 1 minute -> ~5m30s away (5 full minutes): 5m preset is no longer strictly before departure, 1m still is.
        testClock.advance(bySeconds: 60)
        #expect(!AlarmLeadTime.isValid(leadTimeMinutes: 5, for: departure, at: wallClock.now))
        #expect(AlarmLeadTime.isValid(leadTimeMinutes: 1, for: departure, at: wallClock.now))

        // Advance 4 more minutes -> ~1m30s until departure (minutes == 1, departing soon).
        testClock.advance(bySeconds: 4 * 60)
        #expect(!AlarmLeadTime.canSchedule(for: departure, at: wallClock.now))
        #expect(!AlarmLeadTime.isValid(leadTimeMinutes: 1, for: departure, at: wallClock.now))

        // Advance another 90 seconds -> departure is now (0m).
        testClock.advance(bySeconds: 90)
        #expect(!AlarmLeadTime.canSchedule(for: departure, at: wallClock.now))
        #expect(!AlarmLeadTime.isValid(leadTimeMinutes: 1, for: departure, at: wallClock.now))
    }
}
