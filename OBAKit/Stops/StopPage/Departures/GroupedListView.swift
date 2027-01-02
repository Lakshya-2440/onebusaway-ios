//
//  GroupedListView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Grouped mode: one Section (= one inset-grouped card) per route or per
/// shared headsign corridor, ordered by soonest departure (§4.9). Card header
/// is the next departure (with combined headway and route summary in corridor
/// mode); expansion lists every loaded departure; tapping one opens the shared
/// trip panel.
///
/// Plain-value view: it never touches `StopViewModel`. Everything it needs
/// arrives as `let` values or closures so `StopPageView` remains the only
/// observer of the view model.
struct GroupedListView: View {
    /// Display model shared by `.route` and `.corridor` grouped modes.
    struct CardGroup: Identifiable {
        let id: String
        let headsign: String?
        let departures: [ArrivalDeparture]
        let headwayMinutes: Int?
        let corridorRouteNames: [String]
        let isCorridor: Bool

        var next: ArrivalDeparture { departures[0] }
        var upcoming: [ArrivalDeparture] { Array(departures.dropFirst()) }
        var chips: [ArrivalDeparture] { Array(departures.dropFirst().prefix(3)) }
        var isMultiRoute: Bool { corridorRouteNames.count > 1 }

        init(_ routeGroup: StopPageListBuilder.RouteGroup<ArrivalDeparture>) {
            self.id = routeGroup.id
            self.headsign = routeGroup.headsign
            self.departures = routeGroup.departures
            self.headwayMinutes = nil
            self.corridorRouteNames = []
            self.isCorridor = false
        }

        init(_ corridorGroup: StopPageListBuilder.CorridorGroup<ArrivalDeparture>) {
            self.id = corridorGroup.id
            self.headsign = corridorGroup.headsign
            self.departures = corridorGroup.departures
            self.headwayMinutes = corridorGroup.headwayMinutes
            var seen = Set<RouteID>()
            self.corridorRouteNames = corridorGroup.departures.compactMap { departure in
                seen.insert(departure.routeID).inserted ? departure.routeDisplayName : nil
            }
            self.isCorridor = true
        }
    }

    let groups: [CardGroup]
    let expandedGroupID: String?
    let highlightedDepartureID: String?
    let statusProvider: (ArrivalDeparture) -> DepartureStatus
    let alarmLookup: (ArrivalDeparture) -> Alarm?
    let alarmLeadTime: (Alarm) -> Int
    /// Adaptation to the global alarm-gating constraint: the brief's alarm pill
    /// and row icons ignore `canCreateAlarm(for:)`. This closure lets the view
    /// hide the alarm affordance when a new alarm can't be created — while still
    /// showing it for a departure that already has one, so it can be cancelled.
    let canAlarm: (ArrivalDeparture) -> Bool
    /// Supplies the same long-press menu the chronological rows get. Grouped mode
    /// renders its own rows rather than reusing `DepartureRowView`, so without
    /// this the menu simply wasn't there — see `departureRowActions(_:)`.
    let actionsProvider: (ArrivalDeparture) -> DepartureRowActions
    let onToggleGroup: (String) -> Void
    let onSelectDeparture: (ArrivalDeparture) -> Void
    let onAlarmToggle: (ArrivalDeparture) -> Void

    /// The compact alarm circle in an expanded row. `@ScaledMetric` so the badge
    /// grows with Dynamic Type the same way the 48pt route badge does inside
    /// `RouteBadgeView`.
    @ScaledMetric(relativeTo: .body) private var alarmCircleSize: CGFloat = 34

    @Environment(\.obaFormatters) private var formatters
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(UserDefaultsStore.stopUIReducedColorsKey) private var reducedColors = false
    @AppStorage(UserDefaultsStore.stopTripCompactModeKey) private var compactMode = false

    /// At accessibility sizes the card layouts "stack" (the guide's committed
    /// layout): badge + countdown become glance tokens on the first line and
    /// everything else flows below at full width.
    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    private func isTransferTrip(_ departure: ArrivalDeparture) -> Bool {
        highlightedDepartureID == departure.id
    }

    /// Whether this departure should show an alarm affordance: it can take a new
    /// alarm, or it already has one that can be cancelled. Shared by the header
    /// pill, the expanded-row icon, and both VoiceOver custom actions.
    private func showsAlarmAffordance(for departure: ArrivalDeparture) -> Bool {
        canAlarm(departure) || alarmLookup(departure) != nil
    }

    private func timeDisplay(_ departure: ArrivalDeparture) -> DepartureTimeDisplay {
        DepartureTimeDisplay(arrivalDeparture: departure, formatters: formatters)
    }

    var body: some View {
        // One Section per route and destination — the Section IS the card.
        // Identity is the stable group ID; the accordion toggle lives INSIDE
        // the Section so the ForEach row stays a single top-level view.
        ForEach(groups, id: \.id) { group in
            Section {
                cardHeader(group)
                if expandedGroupID == group.id {
                    expandedRows(group)
                }
            }
        }
    }

    // MARK: - Card header (the route's next departure)

    @ViewBuilder
    private func cardHeader(_ group: CardGroup) -> some View {
        let next = group.next
        let status = statusProvider(next)
        let routeColor = Color(uiColor: next.route?.color ?? ThemeColors.shared.brand)
        let alarm = alarmLookup(next)

        VStack(alignment: .leading, spacing: StopTripSpacing.card(compactMode)) {
            headerPrimaryRow(group: group, status: status, routeColor: routeColor)
            headerChipsRow(group)
        }
        .padding(.vertical, 4)
        .overlay(alignment: .leading) {
            if isTransferTrip(next) {
                // `brandTint`, not `brand`: on the highlighted row `brand` is
                // 2.4:1 in light mode, short of the 3:1 a visual cue needs.
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(uiColor: ThemeColors.shared.brandTint))
                    .frame(width: 4)
                    .padding(.vertical, 4)
            }
        }
        .departureRowBackground(isHighlighted: isTransferTrip(next))
        .contentShape(Rectangle())
        .onTapGesture { onToggleGroup(group.id) }
        // Activation expands the card.
        .tapRowAccessibility(label: groupAccessibilityLabel(group, status: status)) { onToggleGroup(group.id) }
        // Disclosure state: the card header's activation toggles the list of
        // departures beneath it, so announce which way it will go.
        .accessibilityValue(expandedGroupID == group.id
            ? OBALoc("stop_page.grouped.a11y_expanded", value: "expanded", comment: "VoiceOver value of a collapsible header or grouped route card whose contents are showing.")
            : OBALoc("stop_page.grouped.a11y_collapsed", value: "collapsed", comment: "VoiceOver value of a collapsible header or grouped route card whose contents are hidden."))
        // The combined element above (`children: .ignore`) swallows the alarm
        // pill Button inside `headerChipsRow`, so VoiceOver can never reach it.
        // `.accessibilityActions` is applied unconditionally (keeping this a
        // single, uninterrupted modifier chain) but its @ContentBuilder body
        // supports `if`, so the custom action itself only exists when the pill
        // would actually be visible — mirroring `alarmPill(for:)`'s own condition.
        .accessibilityActions {
            if showsAlarmAffordance(for: next) {
                Button(alarmActionName(for: alarm)) {
                    onAlarmToggle(next)
                }
            }
        }
        // Applied outside the accessibility element, matching how
        // `ChronologicalListView` composes it onto `DepartureRowView`. The header
        // is the route's next departure and is all a rider sees while the card is
        // collapsed, so the menu has to reach it too — not just expanded rows.
        .departureRowActions(actionsProvider(next))
    }

    private func alarmActionName(for alarm: Alarm?) -> String {
        alarm != nil
            ? OBALoc("stop_page.grouped.a11y_remove_alarm", value: "Remove alarm", comment: "VoiceOver custom action on a grouped route card's header that cancels the alarm already set for the next departure.")
            : OBALoc("stop_page.grouped.a11y_set_alarm", value: "Set alarm", comment: "VoiceOver custom action on a grouped route card's header that creates an alarm for the next departure.")
    }

    /// Badge, headsign, scheduled time + adherence, optional corridor headway
    /// summary, and the big countdown. At accessibility sizes the badge and
    /// countdown become glance tokens on the first line, with the headsign,
    /// time/status and corridor summary stacked below.
    private func headerPrimaryRow(group: CardGroup, status: DepartureStatus, routeColor: Color) -> some View {
        let next = group.next
        return VStack(alignment: .leading, spacing: StopTripSpacing.stack(compactMode)) {
            if isAccessibilitySize {
                HStack(alignment: .center) {
                    routeBadge(for: next, routeColor: routeColor)
                    Spacer(minLength: 8)
                    CountdownView(minutes: next.arrivalDepartureMinutes, isRealTime: status.isRealTime, color: Color(uiColor: status.color), caption: formatters.arrivalDepartureCaption(for: next.arrivalDepartureStatus, temporalState: next.temporalState))
                }
                headsignText(group)
                DepartureTimeText(display: timeDisplay(next))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(status.label)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(uiColor: status.color))
                corridorSummaryRow(group)
            } else {
                HStack(alignment: .center, spacing: StopTripSpacing.hStack(compactMode)) {
                    routeBadge(for: next, routeColor: routeColor)
                    VStack(alignment: .leading, spacing: StopTripSpacing.stack(compactMode)) {
                        headsignText(group)
                        HStack(spacing: 6) {
                            DepartureTimeText(display: timeDisplay(next))
                                .font(.footnote).foregroundStyle(.secondary)
                            Text("·").foregroundStyle(.tertiary)
                            Text(status.label)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color(uiColor: status.color))
                        }
                        corridorSummaryRow(group)
                    }
                    Spacer(minLength: 8)
                    CountdownView(minutes: next.arrivalDepartureMinutes, isRealTime: status.isRealTime, color: Color(uiColor: status.color), caption: formatters.arrivalDepartureCaption(for: next.arrivalDepartureStatus, temporalState: next.temporalState))
                }
            }
        }
    }

    @ViewBuilder
    private func corridorSummaryRow(_ group: CardGroup) -> some View {
        if group.isCorridor && (group.headwayMinutes != nil || group.isMultiRoute) {
            if isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    corridorHeadwayPill(group)
                    corridorRoutesLabel(group)
                }
            } else {
                HStack(spacing: 6) {
                    corridorHeadwayPill(group)
                    corridorRoutesLabel(group)
                }
            }
        }
    }

    @ViewBuilder
    private func corridorHeadwayPill(_ group: CardGroup) -> some View {
        if let headway = group.headwayMinutes {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(StopPageAccessibilityCopy.corridorHeadwaySummary(minutes: headway))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(Color(uiColor: ThemeColors.shared.brandTint))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color(uiColor: ThemeColors.shared.brandTint).opacity(0.12), in: Capsule())
            .accessibilityIdentifier("corridor_headway_summary")
        }
    }

    @ViewBuilder
    private func corridorRoutesLabel(_ group: CardGroup) -> some View {
        if group.isMultiRoute {
            Text(group.corridorRouteNames.joined(separator: " · "))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(isAccessibilitySize ? nil : 1)
                .accessibilityIdentifier("corridor_routes_summary")
        }
    }

    private func routeBadge(for departure: ArrivalDeparture, routeColor: Color, size: CGFloat = 48) -> some View {
        RouteBadgeView(
            routeShortName: departure.routeDisplayName,
            routeColor: routeColor,
            routeTextColor: departure.route?.textColor.map { Color(uiColor: $0) },
            size: size,
            reducedColors: reducedColors
        )
    }

    /// Clamped to two lines (the guide's "clamp + tap" choice); expanding the
    /// card reveals rows that lead to the full name. Not at accessibility
    /// sizes, where two lines hold only a word or two.
    private func headsignText(_ group: CardGroup) -> some View {
        Text(group.headsign ?? group.next.tripHeadsign ?? group.next.routeDisplayName)
            .font(.stopRowTitle)
            .lineLimit(isAccessibilitySize ? nil : 2)
    }

    /// Upcoming-trip chips (each tinted by its own departure's status), the
    /// alarm pill, and the expand chevron. At accessibility sizes the chips
    /// wrap in a flow under a "Next departures" caption (their meaning is no
    /// longer inferable from proximity alone) and the alarm pill + chevron
    /// drop to their own full-width line.
    @ViewBuilder
    private func headerChipsRow(_ group: CardGroup) -> some View {
        if isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                if !group.chips.isEmpty {
                    Text(OBALoc("stop_page.grouped.next_departures", value: "Next departures", comment: "Caption above the upcoming-departure minute chips on a grouped route card at accessibility text sizes."))
                        .textCase(.uppercase)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    FlowLayout(hSpacing: 8, vSpacing: 8) {
                        chips(group)
                    }
                }
                HStack(spacing: 8) {
                    alarmPill(for: group.next)
                    Spacer()
                    expandChevron(group)
                }
            }
        } else {
            HStack(spacing: 8) {
                chips(group)
                Spacer()
                alarmPill(for: group.next)
                expandChevron(group)
            }
        }
    }

    private func chips(_ group: CardGroup) -> some View {
        ForEach(group.chips, id: \.id) { chip in
            let chipStatus = statusProvider(chip)
            let minutesText = Formatters.shortMinutesText(chip.arrivalDepartureMinutes)
            let label = group.isMultiRoute ? "\(chip.routeDisplayName) · \(minutesText)" : minutesText
            StatusGlyphLabel(text: label, status: chipStatus)
                .font(.caption.weight(.heavy)).monospacedDigit()
                .foregroundStyle(Color(uiColor: chipStatus.color))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color(uiColor: chipStatus.color).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func expandChevron(_ group: CardGroup) -> some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.bold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(expandedGroupID == group.id ? 180 : 0))
    }

    @ViewBuilder
    private func alarmPill(for departure: ArrivalDeparture) -> some View {
        let alarm = alarmLookup(departure)
        if showsAlarmAffordance(for: departure) {
            Button {
                onAlarmToggle(departure)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: alarm != nil ? "bell.fill" : "bell")
                        .accessibilityIdentifier("departure_alarm_bell")
                    Text(alarm.map { Formatters.shortMinutesText(alarmLeadTime($0)) } ?? Strings.alarm)
                        .monospacedDigit()
                }
                .font(.caption.weight(.heavy))
                .foregroundStyle(alarm != nil ? Color.white : Color.secondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(alarm != nil ? Color(uiColor: ThemeColors.shared.departureOnTimeFill) : Color(uiColor: .tertiarySystemFill), in: Capsule())
                // Taller than the pill, for a 44pt target; layout is unchanged.
                .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Expanded rows

    @ViewBuilder
    // swiftlint:disable:next function_body_length
    private func expandedRows(_ group: CardGroup) -> some View {
        ForEach(group.departures, id: \.id) { departure in
            let status = statusProvider(departure)
            let rowRouteColor = Color(uiColor: departure.route?.color ?? ThemeColors.shared.brand)
            // Unary root; the accessibility-size branch stacks the row the
            // same way the departure rows do — glance tokens (alarm circle,
            // countdown, chevron) on the first line, time + status below.
            VStack(alignment: .leading, spacing: 4) {
                if isAccessibilitySize {
                    HStack(spacing: 12) {
                        alarmIcon(for: departure)
                        if group.isMultiRoute {
                            routeBadge(for: departure, routeColor: rowRouteColor, size: 32)
                        }
                        Spacer(minLength: 8)
                        CountdownView(minutes: departure.arrivalDepartureMinutes, isRealTime: status.isRealTime, color: Color(uiColor: status.color), emphasized: false, caption: formatters.arrivalDepartureCaption(for: departure.arrivalDepartureStatus, temporalState: departure.temporalState))
                        tripChevron(departure)
                    }
                    DepartureTimeText(display: timeDisplay(departure))
                        .font(.subheadline.weight(.semibold))
                    Text(status.label)
                        .font(.subheadline)
                        .foregroundStyle(Color(uiColor: status.color))
                    if status.showsOccupancy, let occupancy = departure.occupancyStatus, occupancy != .unknown {
                        OccupancyBadge(occupancy: occupancy)
                    }
                } else {
                    HStack(spacing: 12) {
                        alarmIcon(for: departure)
                        if group.isMultiRoute {
                            routeBadge(for: departure, routeColor: rowRouteColor, size: 32)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                DepartureTimeText(display: timeDisplay(departure))
                                    .font(.subheadline.weight(.semibold))
                                Text("· \(status.label)")
                                    .font(.subheadline)
                                    .foregroundStyle(Color(uiColor: status.color))
                            }
                            if status.showsOccupancy, let occupancy = departure.occupancyStatus, occupancy != .unknown {
                                OccupancyBadge(occupancy: occupancy)
                            }
                        }
                        Spacer(minLength: 8)
                        CountdownView(minutes: departure.arrivalDepartureMinutes, isRealTime: status.isRealTime, color: Color(uiColor: status.color), emphasized: false, caption: formatters.arrivalDepartureCaption(for: departure.arrivalDepartureStatus, temporalState: departure.temporalState))
                        tripChevron(departure)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onSelectDeparture(departure) }
            .overlay(alignment: .leading) {
                if isTransferTrip(departure) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(uiColor: ThemeColors.shared.brandTint))
                        .frame(width: 4)
                        .padding(.vertical, 4)
                }
            }
            .departureRowBackground(isHighlighted: isTransferTrip(departure))
            // Make the whole expanded row a single VoiceOver activation target
            // that opens the trip screen, mirroring the card header. The
            // combined element swallows the inner alarm Button, so it's re-exposed
            // as a custom action just like the header's alarm pill.
            .tapRowAccessibility(label: expandedRowAccessibilityLabel(departure, status: status)) { onSelectDeparture(departure) }
            .accessibilityActions {
                if showsAlarmAffordance(for: departure) {
                    Button(alarmActionName(for: alarmLookup(departure))) {
                        onAlarmToggle(departure)
                    }
                }
            }
            .departureRowActions(actionsProvider(departure))
        }
    }

    /// Points forward, not down: the row opens the trip screen now rather than
    /// expanding in place.
    private func tripChevron(_ departure: ArrivalDeparture) -> some View {
        Image(systemName: "chevron.forward")
            .font(.caption.weight(.bold)).foregroundStyle(.tertiary)
    }

    @ViewBuilder
    private func alarmIcon(for departure: ArrivalDeparture) -> some View {
        let alarm = alarmLookup(departure)
        if showsAlarmAffordance(for: departure) {
            Button { onAlarmToggle(departure) } label: {
                Image(systemName: alarm != nil ? "bell.fill" : "bell")
                    .accessibilityIdentifier("departure_alarm_bell")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(alarm != nil ? Color.white : Color.secondary)
                    .glassCircleLabel(diameter: alarmCircleSize)
                    .background(alarm != nil ? Color(uiColor: ThemeColors.shared.departureOnTimeFill) : Color.clear, in: Circle())
                    .overlay(Circle().strokeBorder(Color(uiColor: .separator), lineWidth: alarm != nil ? 0 : 1.5))
            }
            .buttonStyle(.plain)
        }
    }

    /// Self-describing VoiceOver label for one expanded departure row: route,
    /// headsign, minutes, live/scheduled status, and occupancy when present.
    private func expandedRowAccessibilityLabel(_ departure: ArrivalDeparture, status: DepartureStatus) -> String {
        let identity = StopPageAccessibilityCopy.upcomingIdentity(
            routeShortName: departure.routeDisplayName,
            headsign: departure.tripHeadsign ?? "",
            minutes: departure.arrivalDepartureMinutes,
            arrivalDepartureStatus: departure.arrivalDepartureStatus,
            adherence: status.accessibilityStatusDescription
        )
        var extras: [String] = []
        // The row shows a set alarm only as a filled bell.
        if alarmLookup(departure) != nil {
            extras.append(StopPageAccessibilityCopy.alarmSet)
        }
        if isTransferTrip(departure) {
            extras.append(OBALoc("stop_page.row.a11y_transfer_trip", value: "your transfer trip", comment: "VoiceOver clause appended to a departure row that matches the rider's inbound transfer trip."))
        }
        return DepartureAccessibility.label(
            identity: identity,
            departure: departure,
            status: status,
            timeDisplay: timeDisplay(departure),
            extraClauses: extras
        )
    }

    private func groupAccessibilityLabel(_ group: CardGroup, status: DepartureStatus) -> String {
        var label = StopPageAccessibilityCopy.groupedCardIdentity(
            routeShortName: group.next.routeDisplayName,
            headsign: group.headsign ?? group.next.tripHeadsign ?? "",
            minutes: group.next.arrivalDepartureMinutes,
            arrivalDepartureStatus: group.next.arrivalDepartureStatus,
            adherence: status.accessibilityStatusDescription,
            moreCount: group.upcoming.count
        )
        // Appended after the sentence rather than comma-joined like the row
        // labels: this format string ends in a full stop, and VoiceOver's pause
        // there keeps the time attached to the card rather than to the count.
        label += " " + timeDisplay(group.next).accessibilityTimeDescription
        if group.isCorridor {
            if let routesClause = StopPageAccessibilityCopy.corridorRoutesAccessibility(group.corridorRouteNames) {
                label += ", " + routesClause
            }
            if let headway = group.headwayMinutes {
                label += ", " + StopPageAccessibilityCopy.corridorHeadwayAccessibility(minutes: headway)
            }
        }
        if isTransferTrip(group.next) {
            label += ", " + OBALoc("stop_page.row.a11y_transfer_trip", value: "your transfer trip", comment: "VoiceOver clause appended to a departure row that matches the rider's inbound transfer trip.")
        }
        // The alarm pill shows a set alarm only as a filled bell.
        if alarmLookup(group.next) != nil {
            label += ", " + StopPageAccessibilityCopy.alarmSet
        }
        // The chips, which otherwise reach VoiceOver only as a count. Their own
        // sentences, after a full stop, so they don't run on from the time above.
        if let following = StopPageAccessibilityCopy.followingDepartures(
            group.chips,
            formatters: formatters,
            includeRouteNames: group.isMultiRoute,
            status: statusProvider
        ) {
            label += ". " + following
        }
        return label
    }
}
