//
//  AlarmQuietHoursPolicy.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// A wall-clock time source that defaults to system `Date()` in production and
/// can be driven deterministically by a `Clock` (such as `TestClock`) in tests.
public struct WallClock: Sendable {
    private let nowProvider: @Sendable () -> Date

    /// Creates a wall clock backed by the given date provider (defaults to `Date()`).
    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.nowProvider = now
    }

    /// Creates a wall clock anchored at `referenceDate` whose elapsed time tracks `clock`.
    public init<C: Clock>(referenceDate: Date, clock: C) where C.Duration == Duration {
        let origin = clock.now
        self.nowProvider = {
            let elapsed = origin.duration(to: clock.now)
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            return referenceDate.addingTimeInterval(seconds)
        }
    }

    /// The current wall-clock date.
    public var now: Date {
        nowProvider()
    }
}

/// Do-Not-Disturb window policy for departure alarms and push alerts.
///
/// Quiet hours are modeled as a half-open minute-of-day interval `[startMinute, endMinute)`
/// in local wall-clock time:
/// - Inclusive of `startMinute` (e.g. `22:00` is quiet).
/// - Exclusive of `endMinute` (e.g. `07:00` is allowed).
/// - Supports overnight wrap when `startMinute > endMinute` (e.g. `22:00` to `07:00`).
/// - An equal start and end (`startMinute == endMinute`) defines an empty window that never suppresses.
public struct AlarmQuietHoursPolicy: Equatable, Hashable, Codable, Sendable {

    /// Total minutes in a standard 24-hour day.
    public static let minutesPerDay = 24 * 60

    /// Default quiet-hours start: 22:00 (10:00 PM).
    public static let defaultStartMinute = 22 * 60

    /// Default quiet-hours end: 07:00 (7:00 AM).
    public static let defaultEndMinute = 7 * 60

    /// Convenience policy with quiet hours turned off.
    public static let disabled = AlarmQuietHoursPolicy(isEnabled: false)

    /// Whether Quiet Hours DND enforcement is active.
    public var isEnabled: Bool

    /// Inclusive window start, in minutes after midnight (`0..<1440`).
    public var startMinute: Int {
        didSet { startMinute = Self.normalizeMinute(startMinute) }
    }

    /// Exclusive window end, in minutes after midnight (`0..<1440`).
    public var endMinute: Int {
        didSet { endMinute = Self.normalizeMinute(endMinute) }
    }

    public init(
        isEnabled: Bool = false,
        startMinute: Int = AlarmQuietHoursPolicy.defaultStartMinute,
        endMinute: Int = AlarmQuietHoursPolicy.defaultEndMinute
    ) {
        self.isEnabled = isEnabled
        self.startMinute = Self.normalizeMinute(startMinute)
        self.endMinute = Self.normalizeMinute(endMinute)
    }

    public init(
        isEnabled: Bool = false,
        startHour: Int,
        startMinute: Int = 0,
        endHour: Int,
        endMinute: Int = 0
    ) {
        self.init(
            isEnabled: isEnabled,
            startMinute: startHour * 60 + startMinute,
            endMinute: endHour * 60 + endMinute
        )
    }

    /// Normalizes any integer minute offset into `0..<1440`.
    public static func normalizeMinute(_ minute: Int) -> Int {
        let remainder = minute % minutesPerDay
        return remainder >= 0 ? remainder : remainder + minutesPerDay
    }

    /// Start hour in 24-hour time (`0...23`).
    public var startHour: Int { startMinute / 60 }

    /// Minute component within `startHour` (`0...59`).
    public var startMinuteOfHour: Int { startMinute % 60 }

    /// End hour in 24-hour time (`0...23`).
    public var endHour: Int { endMinute / 60 }

    /// Minute component within `endHour` (`0...59`).
    public var endMinuteOfHour: Int { endMinute % 60 }

    /// Whether the quiet-hours window crosses midnight (e.g. `22:00`–`07:00`).
    public var wrapsOvernight: Bool { startMinute > endMinute }

    /// Returns `true` if `minuteOfDay` falls inside the quiet-hours window.
    public func contains(minuteOfDay: Int) -> Bool {
        guard isEnabled, startMinute != endMinute else { return false }
        let minute = Self.normalizeMinute(minuteOfDay)
        if wrapsOvernight {
            return minute >= startMinute || minute < endMinute
        } else {
            return minute >= startMinute && minute < endMinute
        }
    }

    /// Returns `true` if `date` falls inside the quiet-hours window in `calendar`.
    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled, startMinute != endMinute else { return false }
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else { return false }
        return contains(minuteOfDay: hour * 60 + minute)
    }

    /// Returns `true` if quiet hours are active right now according to `wallClock`.
    public func isActive(using wallClock: WallClock, calendar: Calendar = .current) -> Bool {
        contains(wallClock.now, calendar: calendar)
    }

    /// Builds a `Date` on `referenceDate`'s calendar day representing `minuteOfDay`.
    public static func date(
        forMinuteOfDay minuteOfDay: Int,
        on referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        let normalized = normalizeMinute(minuteOfDay)
        var components = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        components.hour = normalized / 60
        components.minute = normalized % 60
        components.second = 0
        return calendar.date(from: components) ?? referenceDate
    }

    /// Extracts the normalized minute-of-day (`0..<1440`) from `date` in `calendar`.
    public static func minuteOfDay(from date: Date, calendar: Calendar = .current) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return normalizeMinute((components.hour ?? 0) * 60 + (components.minute ?? 0))
    }

    /// Human-readable localized representation of the window (e.g. `"10:00 PM – 7:00 AM"`).
    public func formattedWindow(locale: Locale = .current, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone

        let start = Self.date(forMinuteOfDay: startMinute, calendar: calendar)
        let end = Self.date(forMinuteOfDay: endMinute, calendar: calendar)
        return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
    }
}
