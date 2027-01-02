//
//  StopPageListBuilder.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// The list-shape abstraction over `ArrivalDeparture` that the Stop page's
/// pure transforms operate on; production code passes `ArrivalDeparture`,
/// tests pass lightweight stubs (the real type only decodes from JSON).
protocol DepartureListEntry {
    var id: String { get }
    var routeID: RouteID { get }
    var tripHeadsign: String? { get }
    var arrivalDepartureMinutes: Int { get }
    var temporalState: TemporalState { get }
    var arrivalDepartureDate: Date { get }
    var isPredicted: Bool { get }
    var tripIdentifier: String? { get }
    var vehicleIdentifier: String? { get }
    var frequencyHeadwaySeconds: TimeInterval? { get }
}

extension DepartureListEntry {
    var arrivalDepartureDate: Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(arrivalDepartureMinutes) * 60.0)
    }

    var isPredicted: Bool { false }
    var tripIdentifier: String? { nil }
    var vehicleIdentifier: String? { nil }
    var frequencyHeadwaySeconds: TimeInterval? { nil }
}

extension ArrivalDeparture: DepartureListEntry {
    var isPredicted: Bool { predicted }
    var tripIdentifier: String? { tripID }
    var vehicleIdentifier: String? { vehicleID }
    var frequencyHeadwaySeconds: TimeInterval? { frequency?.headway }
}

/// Pure transforms shared by both Stop page list modes. Both modes are
/// projections of the same filtered departure list (spec §3); callers apply
/// `filter(preferences:)` for hidden routes before calling in.
enum StopPageListBuilder {

    // MARK: - Chronological

    struct ChronologicalPartition<D: DepartureListEntry> {
        /// Already departed. Rendered dimmed, no strikethrough (§4.2).
        let past: [D]
        /// Upcoming, but arriving sooner than the user can walk to the stop.
        /// Rendered dimmed + struck-through (§4.2).
        let missed: [D]
        /// Catchable on foot: `arrivalDepartureMinutes >= walkMinutes` (§4.5).
        let reachable: [D]

        /// Every departure has left, so the list is blank while the past ones
        /// are collapsed. False when there are no departures at all.
        var isAllPast: Bool { !past.isEmpty && missed.isEmpty && reachable.isEmpty }
    }

    static func chronologicalPartition<D: DepartureListEntry>(_ departures: [D], walkMinutes: Int?) -> ChronologicalPartition<D> {
        let sorted = departures.sorted { $0.arrivalDepartureMinutes < $1.arrivalDepartureMinutes }
        let past = sorted.filter { $0.temporalState == .past }
        let upcoming = sorted.filter { $0.temporalState != .past }

        guard let walkMinutes else {
            return ChronologicalPartition(past: past, missed: [], reachable: upcoming)
        }

        let missed = upcoming.filter { WalkTimeInfo.isMissed(minutesAway: $0.arrivalDepartureMinutes, walkMinutes: walkMinutes) }
        let reachable = upcoming.filter { !WalkTimeInfo.isMissed(minutesAway: $0.arrivalDepartureMinutes, walkMinutes: walkMinutes) }
        return ChronologicalPartition(past: past, missed: missed, reachable: reachable)
    }

    // MARK: - Grouped ("By route")

    struct RouteGroup<D: DepartureListEntry> {
        let routeID: RouteID
        /// Every departure in the group shares this headsign, so the card
        /// header's destination is true for all of its chips and rows.
        let headsign: String?
        /// Stable card identity: one route can have a card per destination.
        var id: String { StopPageListBuilder.groupID(routeID: routeID, headsign: headsign) }
        /// Time-sorted; never empty. `[0]` is the card-header "next" departure.
        let departures: [D]

        var next: D { departures[0] }
        var upcoming: [D] { Array(departures.dropFirst()) }
        /// The small status-tinted pills
        var chips: [D] { Array(departures.dropFirst().prefix(3)) }
    }

    /// Groups by route and headsign, preserving first-appearance order after
    /// the time sort, so groups rank by their soonest departure (§4.9). A route
    /// whose trips alternate destinations gets one card per destination, so a
    /// card never shows its next trip's headsign over trips going elsewhere.
    /// Past departures are excluded — grouped mode has no past block.
    static func routeGroups<D: DepartureListEntry>(_ departures: [D]) -> [RouteGroup<D>] {
        let sorted = departures
            .filter { $0.temporalState != .past }
            .sorted { $0.arrivalDepartureMinutes < $1.arrivalDepartureMinutes }

        var order: [String] = []
        var buckets: [String: [D]] = [:]
        for departure in sorted {
            let id = groupID(routeID: departure.routeID, headsign: departure.tripHeadsign)
            if buckets[id] == nil { order.append(id) }
            buckets[id, default: []].append(departure)
        }
        return order.map { id in
            let departures = buckets[id]!
            return RouteGroup(routeID: departures[0].routeID, headsign: departures[0].tripHeadsign, departures: departures)
        }
    }

    /// Unit separator keeps a route ID and headsign from running together.
    static func groupID(routeID: RouteID, headsign: String?) -> String {
        "\(routeID)\u{1F}\(headsign ?? "")"
    }

    // MARK: - Combined Corridor ("By direction & corridor")

    /// Trips departing within strictly less than this interval are treated as
    /// co-scheduled (one effective departure opportunity for headway math).
    /// Using `< 60s` collapses same-minute / bunched departures without
    /// collapsing a genuine 1-minute headway metro.
    static let coScheduledWindowSeconds: TimeInterval = 60

    /// Window within which two entries carrying the same non-empty `vehicleID`
    /// in a corridor are treated as the same physical vehicle (e.g. interlined
    /// or code-shared trips reported under two route IDs).
    static let sameVehicleWindowSeconds: TimeInterval = 120

    struct CorridorGroup<D: DepartureListEntry> {
        /// Stable card identity. Prefixed so it never collides with `RouteGroup.id`.
        let id: String
        /// Display headsign for this corridor (trimmed from the soonest departure),
        /// or `nil` when departures carry no headsign.
        let headsign: String?
        /// Distinct routes serving this corridor, ordered by soonest departure.
        let routeIDs: [RouteID]
        /// Upcoming departures across all routes in this corridor, sorted by
        /// effective time (with same-vehicle / duplicate-trip entries collapsed).
        /// Never empty; `[0]` is the card-header "next" departure.
        let departures: [D]
        /// Combined average headway in whole minutes across deduplicated upcoming
        /// departure slots, or `nil` when fewer than two distinct slots (and no
        /// frequency-based headway metadata) exist.
        let headwayMinutes: Int?
        /// `true` when at least one departure in the corridor has live tracking.
        let hasRealTime: Bool
        /// `true` when at least one departure in the corridor is scheduled-only.
        let hasScheduled: Bool

        var next: D { departures[0] }
        var upcoming: [D] { Array(departures.dropFirst()) }
        /// Up to three following departures shown as chips on the collapsed card.
        var chips: [D] { Array(departures.dropFirst().prefix(3)) }
        /// `true` when more than one route contributes to this corridor.
        var isMultiRoute: Bool { routeIDs.count > 1 }
    }

    /// Trims outer whitespace and collapses internal whitespace runs so minor
    /// formatting variations (e.g. `"Downtown  Seattle "`) share one corridor.
    static func normalizedCorridorHeadsign(_ headsign: String?) -> String? {
        guard let headsign else { return nil }
        let collapsed = headsign
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// Stable corridor identifier. Departures with a headsign group across routes
    /// by case-insensitive normalized headsign; nameless departures fall back to
    /// their own route so unrelated blank-headsign routes are never merged.
    static func corridorGroupID(routeID: RouteID, headsign: String?) -> String {
        if let normalized = normalizedCorridorHeadsign(headsign) {
            return "corridor:\(normalized.lowercased())"
        }
        return "corridor-route:\(routeID)"
    }

    /// Groups upcoming departures by shared headsign corridor, ranking corridors
    /// by their soonest departure and computing each corridor's combined headway.
    /// Past departures are excluded, matching `routeGroups(_:)`.
    static func corridorGroups<D: DepartureListEntry>(_ departures: [D]) -> [CorridorGroup<D>] {
        let sorted = sortUpcomingForCorridor(departures)

        var order: [String] = []
        var buckets: [String: [D]] = [:]
        for departure in sorted {
            let id = corridorGroupID(routeID: departure.routeID, headsign: departure.tripHeadsign)
            if buckets[id] == nil { order.append(id) }
            buckets[id, default: []].append(departure)
        }

        return order.compactMap { id in
            guard let raw = buckets[id] else { return nil }
            let deduplicated = deduplicatingCorridorEntries(raw)
            guard let first = deduplicated.first else { return nil }

            var seenRoutes = Set<RouteID>()
            let routeIDs = deduplicated.compactMap { dep in
                seenRoutes.insert(dep.routeID).inserted ? dep.routeID : nil
            }
            let headsign = normalizedCorridorHeadsign(first.tripHeadsign)
            let headway = combinedHeadwayMinutes(for: deduplicated)
            let hasRealTime = deduplicated.contains { $0.isPredicted }
            let hasScheduled = deduplicated.contains { !$0.isPredicted }

            return CorridorGroup(
                id: id,
                headsign: headsign,
                routeIDs: routeIDs,
                departures: deduplicated,
                headwayMinutes: headway,
                hasRealTime: hasRealTime,
                hasScheduled: hasScheduled
            )
        }
    }

    /// Collapses co-scheduled departures across a corridor (departing within
    /// `windowSeconds` of an existing slot's anchor time) into a single effective
    /// departure slot, upgrading a scheduled representative to real-time when a
    /// live prediction falls in the same slot.
    static func deduplicatedHeadwaySlots<D: DepartureListEntry>(
        from departures: [D],
        windowSeconds: TimeInterval = coScheduledWindowSeconds
    ) -> [D] {
        let sorted = sortUpcomingForCorridor(departures)
        var slots: [(anchor: Date, representative: D)] = []

        for candidate in sorted {
            if let lastIndex = slots.indices.last {
                let delta = candidate.arrivalDepartureDate.timeIntervalSince(slots[lastIndex].anchor)
                if delta < windowSeconds {
                    if !slots[lastIndex].representative.isPredicted && candidate.isPredicted {
                        slots[lastIndex].representative = candidate
                    }
                    continue
                }
            }
            slots.append((anchor: candidate.arrivalDepartureDate, representative: candidate))
        }

        return slots.map(\.representative)
    }

    /// Computes the combined average headway in whole minutes across upcoming
    /// departures in a corridor, deduplicating co-scheduled trips so bunched
    /// departures do not artificially halve the reported frequency.
    ///
    /// Falls back to GTFS `Frequency` headways (`1 / Σ(1 / h_i)`) when fewer
    /// than two discrete departure slots are present in the loaded window.
    static func combinedHeadwayMinutes<D: DepartureListEntry>(for departures: [D]) -> Int? {
        let slots = deduplicatedHeadwaySlots(from: departures)
        if slots.count >= 2 {
            let timestamps = slots.map(\.arrivalDepartureDate).sorted()
            if let first = timestamps.first, let last = timestamps.last {
                let totalSpan = last.timeIntervalSince(first)
                let averageSeconds = totalSpan / Double(timestamps.count - 1)
                if averageSeconds > 0 {
                    return max(1, Int((averageSeconds / 60.0).rounded()))
                }
            }
        }

        var headwayByRoute: [RouteID: TimeInterval] = [:]
        for departure in departures where departure.temporalState != .past {
            if let headway = departure.frequencyHeadwaySeconds, headway > 0, headwayByRoute[departure.routeID] == nil {
                headwayByRoute[departure.routeID] = headway
            }
        }
        guard !headwayByRoute.isEmpty else { return nil }
        let combinedRate = headwayByRoute.values.reduce(0.0) { $0 + (1.0 / $1) }
        guard combinedRate > 0 else { return nil }
        return max(1, Int(((1.0 / combinedRate) / 60.0).rounded()))
    }

    private static func sortUpcomingForCorridor<D: DepartureListEntry>(_ departures: [D]) -> [D] {
        departures
            .filter { $0.temporalState != .past }
            .sorted { lhs, rhs in
                if lhs.arrivalDepartureDate != rhs.arrivalDepartureDate {
                    return lhs.arrivalDepartureDate < rhs.arrivalDepartureDate
                }
                if lhs.isPredicted != rhs.isPredicted {
                    return lhs.isPredicted && !rhs.isPredicted
                }
                if lhs.routeID != rhs.routeID {
                    return lhs.routeID < rhs.routeID
                }
                return lhs.id < rhs.id
            }
    }

    /// Collapses entries in a corridor bucket that represent the same physical
    /// vehicle or a co-scheduled duplicate on the same route, preferring
    /// real-time entries over scheduled-only ones. Distinct routes departing at
    /// the same minute remain separate so riders can inspect or set alarms on
    /// either route in the expanded list.
    private static func deduplicatingCorridorEntries<D: DepartureListEntry>(_ sorted: [D]) -> [D] {
        var kept: [D] = []

        for candidate in sorted {
            if let matchIndex = kept.firstIndex(where: { isDuplicateCorridorEntry($0, candidate) }) {
                if !kept[matchIndex].isPredicted && candidate.isPredicted {
                    kept[matchIndex] = candidate
                }
            } else {
                kept.append(candidate)
            }
        }

        return sortUpcomingForCorridor(kept)
    }

    private static func isDuplicateCorridorEntry<D: DepartureListEntry>(_ existing: D, _ candidate: D) -> Bool {
        let delta = abs(candidate.arrivalDepartureDate.timeIntervalSince(existing.arrivalDepartureDate))

        // Same physical vehicle reported on overlapping/interlined trips.
        if let existingVehicle = nonEmpty(existing.vehicleIdentifier),
           let candidateVehicle = nonEmpty(candidate.vehicleIdentifier),
           existingVehicle == candidateVehicle,
           delta < sameVehicleWindowSeconds {
            return true
        }

        // Same trip on the same route within the co-scheduled window.
        if existing.routeID == candidate.routeID,
           let existingTrip = nonEmpty(existing.tripIdentifier),
           let candidateTrip = nonEmpty(candidate.tripIdentifier),
           existingTrip == candidateTrip,
           delta < coScheduledWindowSeconds {
            return true
        }

        // Co-scheduled duplicate on the same route without distinct vehicle IDs.
        if existing.routeID == candidate.routeID, delta < coScheduledWindowSeconds {
            let existingVehicle = nonEmpty(existing.vehicleIdentifier)
            let candidateVehicle = nonEmpty(candidate.vehicleIdentifier)
            if existingVehicle == nil || candidateVehicle == nil || existingVehicle == candidateVehicle {
                return true
            }
        }

        return false
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
