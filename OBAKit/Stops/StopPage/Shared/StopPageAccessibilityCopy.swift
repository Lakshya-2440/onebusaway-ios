//
//  StopPageAccessibilityCopy.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Spoken identity for an upcoming stop-page row. The minutes badge is
/// "5m" either way; first/layover stops are `.departing` and every other
/// stop is `.arriving`. VoiceOver used to say "departs" for both (#447).
///
/// These formats carry a minute count and resolve through `Localizable.stringsdict`.
/// The locale has to be passed to `String(format:locale:)` explicitly: the no-locale
/// overload resolves `%#@count@` against the *root* plural rule, so only `one` and
/// `other` are ever reachable and a Polish rider hears "5 minuty" instead of
/// "5 minut". `locale` is injectable so tests can exercise a locale whose categories
/// differ from the root's.
enum StopPageAccessibilityCopy {
    /// Said of a departure the rider has an alarm on, which the screen shows only as a filled bell.
    static let alarmSet = OBALoc("stop_page.row.a11y_alarm_set", value: "alarm set", comment: "VoiceOver suffix indicating a departure alarm is active")

    /// The departures after a route card's next one, as its chips show them:
    /// "Arrives in 12 min, live tracking, 3 min late." for each. `nil` when there
    /// are none. When `includeRouteNames` is `true` (multi-route corridor cards),
    /// each spoken chip is prefixed with its route short name.
    static func followingDepartures(
        _ departures: [ArrivalDeparture],
        formatters: Formatters,
        includeRouteNames: Bool = false,
        status: (ArrivalDeparture) -> DepartureStatus
    ) -> String? {
        guard !departures.isEmpty else { return nil }
        return departures.map { departure in
            let body = formatters.explanation(from: departure) + ", " + status(departure).accessibilityStatusDescription + "."
            return includeRouteNames ? "\(departure.routeDisplayName), \(body)" : body
        }
        .joined(separator: " ")
    }

    /// Compact visual headway summary for a corridor card, e.g. "Every ~4 min".
    static func corridorHeadwaySummary(minutes: Int) -> String {
        let fmt = OBALoc(
            "stop_page.corridor.headway_fmt",
            value: "Every ~%d min",
            comment: "Combined headway summary shown on a corridor departure card. %d is the average number of minutes between departures."
        )
        return String(format: fmt, minutes)
    }

    /// Spoken VoiceOver headway summary for a corridor card, resolved through
    /// `Localizable.stringsdict` so plural forms agree in every locale.
    static func corridorHeadwayAccessibility(minutes: Int, locale: Locale = .current) -> String {
        let fmt = OBALoc(
            "stop_page.corridor.a11y_headway_fmt",
            value: "Every ~%d minutes",
            comment: "VoiceOver combined headway summary on a corridor departure card. %d is the average number of minutes between departures. Plural forms live in Localizable.stringsdict; the value above is only the not-found fallback."
        )
        return CountPlural.format(fmt, count: minutes, locale: locale)
    }

    /// Spoken VoiceOver list of routes combined in a multi-route corridor card.
    static func corridorRoutesAccessibility(_ routeNames: [String]) -> String? {
        guard routeNames.count > 1 else { return nil }
        let joined = ListFormatter.localizedString(byJoining: routeNames)
        let fmt = OBALoc(
            "stop_page.corridor.a11y_routes_fmt",
            value: "Combined routes %@",
            comment: "VoiceOver clause listing the transit routes combined in a corridor departure card. %@ is a localized list of route names."
        )
        return String(format: fmt, joined)
    }

    static func upcomingIdentity(
        routeShortName: String,
        headsign: String,
        minutes: Int,
        arrivalDepartureStatus: ArrivalDepartureStatus,
        adherence: String,
        locale: Locale = .current
    ) -> String {
        let fmt: String
        switch arrivalDepartureStatus {
        case .arriving:
            fmt = OBALoc(
                "stop_page.row.a11y_arrives_fmt",
                value: "Route %@ to %@, arrives in %d minutes, %@",
                comment: "VoiceOver for a stop-page row whose vehicle is arriving at this stop. Route, headsign, minutes, adherence."
            )
        case .departing:
            fmt = OBALoc(
                "stop_page.row.a11y_fmt",
                value: "Route %@ to %@, departs in %d minutes, %@",
                comment: "VoiceOver for a stop-page row whose vehicle is departing this stop (first stop or layover). Route, headsign, minutes, adherence."
            )
        }
        return String(format: fmt, locale: locale, routeShortName, headsign, minutes, adherence)
    }

    /// VoiceOver for a grouped route card. The next trip is arriving or
    /// departing; saying "next departure" for both is the same #447 gap.
    static func groupedCardIdentity(
        routeShortName: String,
        headsign: String,
        minutes: Int,
        arrivalDepartureStatus: ArrivalDepartureStatus,
        adherence: String,
        moreCount: Int,
        locale: Locale = .current
    ) -> String {
        let fmt: String
        switch arrivalDepartureStatus {
        case .arriving:
            fmt = OBALoc(
                "stop_page.grouped.a11y_arrives_fmt",
                value: "Route %@ to %@, next arrival in %d minutes, %@. %d more departures loaded.",
                comment: "VoiceOver for a grouped route card whose next vehicle is arriving at this stop."
            )
        case .departing:
            fmt = OBALoc(
                "stop_page.grouped.a11y_fmt",
                value: "Route %@ to %@, next departure in %d minutes, %@. %d more departures loaded.",
                comment: "VoiceOver for a grouped route card whose next vehicle is departing this stop (first stop or layover)."
            )
        }
        return String(format: fmt, locale: locale, routeShortName, headsign, minutes, adherence, moreCount)
    }
}
