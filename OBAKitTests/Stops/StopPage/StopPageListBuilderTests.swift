import Foundation
import Testing
import OBAKitCore
@testable import OBAKit

private struct StubDeparture: DepartureListEntry {
    let id: String
    let routeID: RouteID
    var tripHeadsign: String?
    let arrivalDepartureMinutes: Int
    var arrivalDepartureSecondsOffset: TimeInterval?
    var isPredicted: Bool = false
    var tripIdentifier: String?
    var vehicleIdentifier: String?
    var frequencyHeadwaySeconds: TimeInterval?
    var arrivalDepartureDate: Date {
        let seconds = arrivalDepartureSecondsOffset ?? TimeInterval(arrivalDepartureMinutes) * 60.0
        return Date(timeIntervalSinceReferenceDate: seconds)
    }
    var temporalState: TemporalState {
        arrivalDepartureMinutes < 0 ? .past : (arrivalDepartureMinutes == 0 ? .present : .future)
    }
}

private func dep(
    _ id: String,
    route: String,
    headsign: String? = nil,
    mins: Int,
    secondsOffset: TimeInterval? = nil,
    predicted: Bool = false,
    tripID: String? = nil,
    vehicleID: String? = nil,
    frequencyHeadway: TimeInterval? = nil
) -> StubDeparture {
    StubDeparture(
        id: id,
        routeID: route,
        tripHeadsign: headsign,
        arrivalDepartureMinutes: mins,
        arrivalDepartureSecondsOffset: secondsOffset,
        isPredicted: predicted,
        tripIdentifier: tripID,
        vehicleIdentifier: vehicleID,
        frequencyHeadwaySeconds: frequencyHeadway
    )
}

@MainActor
@Suite(.serialized)
final class StopPageListBuilderTests {

    // MARK: - Chronological partition

    @Test func `Partition splits at walk threshold`() {
        let deps = [dep("a", route: "H", mins: 1), dep("b", route: "132", mins: 5), dep("c", route: "62", mins: 7)]
        let p = StopPageListBuilder.chronologicalPartition(deps, walkMinutes: 4)
        #expect(p.missed.map(\.id) == ["a"])       // 1 < 4: can't reach on foot
        #expect(p.reachable.map(\.id) == ["b", "c"]) // 5 and 7 >= 4 (§4.5: catchable iff mins >= walk)
        #expect(p.past.isEmpty)
    }

    @Test func `Partition boundary is catchable`() {
        // minutesAway == walkMinutes is catchable (§4.5: >=)
        let p = StopPageListBuilder.chronologicalPartition([dep("x", route: "5", mins: 4)], walkMinutes: 4)
        #expect(p.reachable.map(\.id) == ["x"])
        #expect(p.missed.isEmpty)
    }

    @Test func `Partition nil walk has no missed bucket`() {
        let deps = [dep("a", route: "H", mins: 1), dep("b", route: "132", mins: 5)]
        let p = StopPageListBuilder.chronologicalPartition(deps, walkMinutes: nil)
        #expect(p.missed.isEmpty)
        #expect(p.reachable.map(\.id) == ["a", "b"])
    }

    @Test func `Partition past is separate from missed`() {
        // §4.2: past (already departed) and missed (can't walk there in time) are distinct.
        let deps = [dep("gone", route: "24", mins: -3), dep("miss", route: "H", mins: 1), dep("ok", route: "5", mins: 9)]
        let p = StopPageListBuilder.chronologicalPartition(deps, walkMinutes: 4)
        #expect(p.past.map(\.id) == ["gone"])
        #expect(p.missed.map(\.id) == ["miss"])
        #expect(p.reachable.map(\.id) == ["ok"])
    }

    @Test func `Partition sorts by minutes`() {
        let deps = [dep("b", route: "1", mins: 9), dep("a", route: "2", mins: 5)]
        let p = StopPageListBuilder.chronologicalPartition(deps, walkMinutes: nil)
        #expect(p.reachable.map(\.id) == ["a", "b"])
    }

    // MARK: - Route groups

    @Test func `Groups ordered by soonest departure not route name`() {
        // §4.9: route with a bus in 1m outranks a route whose next is 5m.
        let deps = [
            dep("z5", route: "5", mins: 5), dep("h1", route: "H Line", mins: 1),
            dep("h2", route: "H Line", mins: 12), dep("z5b", route: "5", mins: 30)
        ]
        let groups = StopPageListBuilder.routeGroups(deps)
        #expect(groups.map(\.routeID) == ["H Line", "5"])
        #expect(groups[0].departures.map(\.id) == ["h1", "h2"])
        #expect(groups[0].next.id == "h1")
    }

    @Test func `Groups exclude past departures`() {
        let deps = [dep("gone", route: "5", mins: -2), dep("soon", route: "5", mins: 6)]
        let groups = StopPageListBuilder.routeGroups(deps)
        #expect(groups.count == 1)
        #expect(groups[0].departures.map(\.id) == ["soon"])
    }

    @Test func `Groups chips are at most three after next`() {
        let deps = (0..<6).map { dep("d\($0)", route: "40", mins: 5 + $0 * 5) }
        let groups = StopPageListBuilder.routeGroups(deps)
        #expect(groups[0].chips.map(\.id) == ["d1", "d2", "d3"])
        #expect(groups[0].upcoming.count == 5)
    }

    @Test func `Route with alternating destinations gets one group per destination`() {
        // #2107: the Blue Line alternates America Plaza and UTC trips. Each
        // card's header destination must hold for every trip under it.
        let deps = [
            dep("ap1", route: "Blue", headsign: "America Plaza", mins: 2),
            dep("utc1", route: "Blue", headsign: "UTC", mins: 9),
            dep("ap2", route: "Blue", headsign: "America Plaza", mins: 17),
            dep("utc2", route: "Blue", headsign: "UTC", mins: 24)
        ]
        let groups = StopPageListBuilder.routeGroups(deps)
        #expect(groups.map(\.headsign) == ["America Plaza", "UTC"])
        #expect(groups.map(\.routeID) == ["Blue", "Blue"])
        #expect(groups[0].departures.map(\.id) == ["ap1", "ap2"])
        #expect(groups[1].departures.map(\.id) == ["utc1", "utc2"])
        #expect(groups[0].id != groups[1].id)
    }

    @Test func `Same headsign on different routes stays in separate groups`() {
        let deps = [
            dep("a", route: "10", headsign: "Downtown", mins: 3),
            dep("b", route: "11", headsign: "Downtown", mins: 5)
        ]
        let groups = StopPageListBuilder.routeGroups(deps)
        #expect(groups.map(\.routeID) == ["10", "11"])
    }

    // MARK: - Combined corridor groups

    @Test func `Corridor groups combine different routes sharing normalized headsign`() {
        let deps = [
            dep("r10_1", route: "10", headsign: "Downtown Seattle", mins: 2),
            dep("r11_1", route: "11", headsign: " downtown  seattle ", mins: 6),
            dep("r49_1", route: "49", headsign: "University District", mins: 4),
            dep("r12_1", route: "12", headsign: "DOWNTOWN SEATTLE", mins: 10)
        ]
        let groups = StopPageListBuilder.corridorGroups(deps)

        #expect(groups.count == 2)
        #expect(groups[0].headsign == "Downtown Seattle")
        #expect(groups[0].routeIDs == ["10", "11", "12"])
        #expect(groups[0].departures.map(\.id) == ["r10_1", "r11_1", "r12_1"])
        #expect(groups[0].isMultiRoute)
        #expect(groups[0].headwayMinutes == 4)

        #expect(groups[1].headsign == "University District")
        #expect(groups[1].routeIDs == ["49"])
        #expect(!groups[1].isMultiRoute)
        #expect(groups[1].headwayMinutes == nil)
    }

    @Test func `Corridor grouping keeps blank headsigns separate by route`() {
        let deps = [
            dep("a", route: "10", headsign: nil, mins: 3),
            dep("b", route: "11", headsign: "   ", mins: 5)
        ]
        let groups = StopPageListBuilder.corridorGroups(deps)
        #expect(groups.count == 2)
        #expect(groups[0].routeIDs == ["10"])
        #expect(groups[1].routeIDs == ["11"])
        #expect(groups[0].id != groups[1].id)
    }

    @Test func `Corridor combined headway deduplicates co-scheduled departures`() {
        // Two routes depart together at t+4m (bunched) and again at t+12m.
        // Without co-scheduled deduplication, 4 entries over 8 min would report ~3 min;
        // deduplicated to 2 slots (4m, 12m), the true combined headway is 8 min.
        let deps = [
            dep("r1_a", route: "10", headsign: "Downtown", mins: 4, secondsOffset: 240, predicted: false),
            dep("r2_a", route: "11", headsign: "Downtown", mins: 4, secondsOffset: 255, predicted: true),
            dep("r1_b", route: "10", headsign: "Downtown", mins: 12, secondsOffset: 720, predicted: true),
            dep("r2_b", route: "11", headsign: "Downtown", mins: 12, secondsOffset: 740, predicted: false)
        ]
        let groups = StopPageListBuilder.corridorGroups(deps)
        #expect(groups.count == 1)
        #expect(groups[0].headwayMinutes == 8)
        // Expanded list still retains both distinct routes so riders can tap either trip.
        #expect(groups[0].departures.count == 4)

        let slots = StopPageListBuilder.deduplicatedHeadwaySlots(from: deps)
        #expect(slots.map(\.id) == ["r2_a", "r1_b"])
    }

    @Test func `Corridor grouping deduplicates same physical vehicle across routes preferring real-time`() {
        let deps = [
            dep("sched", route: "70", headsign: "Downtown", mins: 5, secondsOffset: 300, predicted: false, vehicleID: "coach_401"),
            dep("live", route: "49", headsign: "Downtown", mins: 5, secondsOffset: 330, predicted: true, vehicleID: "coach_401"),
            dep("next", route: "70", headsign: "Downtown", mins: 15, secondsOffset: 900, predicted: true, vehicleID: "coach_402")
        ]
        let groups = StopPageListBuilder.corridorGroups(deps)
        #expect(groups.count == 1)
        #expect(groups[0].departures.map(\.id) == ["live", "next"])
        #expect(groups[0].headwayMinutes == 10)
        #expect(groups[0].hasRealTime)
        #expect(!groups[0].hasScheduled)
    }

    @Test func `Corridor grouping tracks mixed real-time and scheduled state and frequency fallback`() {
        let mixed = [
            dep("live", route: "40", headsign: "Northgate", mins: 3, secondsOffset: 180, predicted: true),
            dep("sched", route: "44", headsign: "Northgate", mins: 7, secondsOffset: 420, predicted: false),
            dep("live2", route: "40", headsign: "Northgate", mins: 11, secondsOffset: 660, predicted: true)
        ]
        let mixedGroups = StopPageListBuilder.corridorGroups(mixed)
        #expect(mixedGroups.count == 1)
        #expect(mixedGroups[0].hasRealTime)
        #expect(mixedGroups[0].hasScheduled)
        #expect(mixedGroups[0].headwayMinutes == 4)

        // Single discrete entry with GTFS frequency metadata across two routes (every 10 min + every 10 min = 5 min).
        let freqOnly = [
            dep("f1", route: "E", headsign: "Downtown", mins: 2, frequencyHeadway: 600),
            dep("f2", route: "D", headsign: "Downtown", mins: 2, secondsOffset: 130, frequencyHeadway: 600)
        ]
        #expect(StopPageListBuilder.combinedHeadwayMinutes(for: freqOnly) == 5)
    }
}
