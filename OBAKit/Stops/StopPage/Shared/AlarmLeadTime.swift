//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Lead-time rules for departure alarms: user-adjustable within 1–15 minutes,
/// with quick presets (1, 5, 10, 15 minutes), and never scheduled at or past
/// the departure itself.
enum AlarmLeadTime {
    static let minimumMinutes = UserDataStoreDefaults.alarmLeadTimeRange.lowerBound
    static let maximumMinutes = UserDataStoreDefaults.alarmLeadTimeRange.upperBound
    static let defaultMinutes = UserDataStoreDefaults.alarmLeadTimeMinutes
    static let presets = UserDataStoreDefaults.alarmLeadTimePresets

    /// The largest lead time that still buzzes before a departure
    /// `minutesUntilDeparture` away, capped at `maximumMinutes`.
    static func ceiling(minutesUntilDeparture: Int) -> Int {
        min(maximumMinutes, minutesUntilDeparture - 1)
    }

    /// Whether a rider can board this visit and still set a useful lead time.
    static func canSchedule(for departure: ArrivalDeparture, at date: Date = Date()) -> Bool {
        departure.departureEnabled && ceiling(minutesUntilDeparture: departure.arrivalDepartureMinutes(from: date)) >= minimumMinutes
    }

    /// Clamps a requested default lead-time preference into `minimumMinutes...maximumMinutes`.
    static func clampedDefault(_ requested: Int) -> Int {
        UserDataStoreDefaults.clampedAlarmLeadTimeMinutes(requested)
    }

    /// Clamps a requested lead time into the valid range for a departure
    /// `minutesUntilDeparture` away, or nil when no valid lead time exists.
    static func clamped(_ requested: Int, minutesUntilDeparture: Int) -> Int? {
        guard minutesUntilDeparture > 1 else { return nil }
        return min(max(requested, minimumMinutes), ceiling(minutesUntilDeparture: minutesUntilDeparture))
    }

    /// The subset of `presets` that are strictly shorter than `minutesUntilDeparture`.
    /// Returns an empty list when the vehicle is departing now (`minutesUntilDeparture <= 1`).
    static func availablePresets(minutesUntilDeparture: Int) -> [Int] {
        let upperBound = ceiling(minutesUntilDeparture: minutesUntilDeparture)
        guard upperBound >= minimumMinutes else { return [] }
        return presets.filter { $0 <= upperBound }
    }

    /// The wall-clock date at which an alarm with `leadTimeMinutes` before `departureDate` will fire.
    static func triggerDate(for departureDate: Date, leadTimeMinutes: Int) -> Date {
        departureDate.addingTimeInterval(-TimeInterval(leadTimeMinutes * 60))
    }

    /// Whether `leadTimeMinutes` is a valid, strictly-before-departure reminder window at `date`.
    static func isValid(leadTimeMinutes: Int, for departure: ArrivalDeparture, at date: Date = Date()) -> Bool {
        guard departure.departureEnabled, leadTimeMinutes >= minimumMinutes else { return false }
        let minutesUntilDeparture = departure.arrivalDepartureMinutes(from: date)
        return minutesUntilDeparture > 1 && leadTimeMinutes < minutesUntilDeparture
    }
}
