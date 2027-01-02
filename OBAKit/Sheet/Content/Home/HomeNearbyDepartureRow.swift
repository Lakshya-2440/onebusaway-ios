//
//  HomeNearbyDepartureRow.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import CoreLocation
import OBAKitCore

/// A departure in the home sheet's Nearby section: the route, where it's going
/// and how soon, over the stop it leaves from and the walk there.
struct HomeNearbyDepartureRow: View {
    let departure: HomeNearbyDeparture
    /// The rider's location, for the walk time. `nil` leaves it out.
    let userLocation: CLLocation?
    let onSelect: () -> Void

    @Environment(\.obaFormatters) private var formatters
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var accessibilityStackSpacing: CGFloat = 6

    private var isAccessibilitySize: Bool { typeSize.isAccessibilitySize }

    private var arrivalDeparture: ArrivalDeparture { departure.arrivalDeparture }
    private var status: DepartureStatus { DepartureStatus(arrivalDeparture: arrivalDeparture) }

    private var headsign: String {
        arrivalDeparture.tripHeadsign ?? arrivalDeparture.routeAndHeadsign
    }

    /// A walk longer than this isn't one: the map has been moved away from
    /// the rider, and "190 min walk" under every row would be noise.
    static let longestWalkMinutes = 60

    /// "5 min walk", as the stop page this row opens says it, so the two agree:
    /// the same estimate, and nothing at all for a rider standing at the stop.
    private var walkTime: String? {
        guard let info = WalkTimeInfo.compute(
            from: userLocation,
            to: departure.stop.location,
            speedMetersPerSecond: WalkingSpeed.defaultMetersPerSecond
        ), info.walkMinutes <= Self.longestWalkMinutes else { return nil }
        return StopDirectionsPill.walk.text(for: info)
    }

    /// The stop, then the walk to it: "California & Myrtle · 5 min walk".
    private var subtitle: String {
        [departure.stop.name, walkTime].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Button(action: onSelect) {
            Group {
                if isAccessibilitySize {
                    accessibilityContent
                } else {
                    standardContent
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue(accessibilityValueText)
        .accessibilityAddTraits([.isButton, .updatesFrequently])
    }

    private var standardContent: some View {
        HStack(alignment: .center, spacing: 12) {
            routeBadge
            VStack(alignment: .leading, spacing: 2) {
                Text(headsign)
                    .font(.stopRowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            countdown
                .fixedSize()
        }
    }

    /// Accessibility layout: badge and countdown share a glance header when they
    /// fit horizontally (falling back vertically at AX4–AX5 if needed), while
    /// headsign and stop/walk subtitle wrap uncapped across the full row width.
    private var accessibilityContent: some View {
        VStack(alignment: .leading, spacing: accessibilityStackSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    routeBadge
                    Spacer(minLength: 8)
                    countdown
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: accessibilityStackSpacing) {
                    routeBadge
                    countdown
                }
            }
            Text(headsign)
                .font(.stopRowTitle)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var routeBadge: some View {
        RouteBadgeView(
            routeShortName: arrivalDeparture.routeDisplayName,
            routeColor: Color(uiColor: arrivalDeparture.route?.color ?? ThemeColors.shared.brand),
            size: 36
        )
    }

    private var countdown: some View {
        CountdownView(
            minutes: max(0, arrivalDeparture.arrivalDepartureMinutes),
            isRealTime: status.isRealTime,
            color: Color(uiColor: status.color),
            emphasized: false,
            status: status
        )
    }

    /// How soon, then whether it's on time, which the row draws only as a color.
    private var accessibilityValueText: String {
        [formatters.accessibilityValue(for: arrivalDeparture), status.accessibilityStatusDescription]
            .joined(separator: " ")
    }

    /// The route and headsign as the stop page speaks them, then the stop and
    /// the walk, which the drawn subtitle carries.
    private var accessibilityLabelText: String {
        [formatters.accessibilityLabel(for: arrivalDeparture), departure.stop.name, walkTime]
            .compactMap { $0 }
            .formatted(.list(type: .and, width: .narrow))
    }
}
