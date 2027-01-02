//
//  DynamicTypeAdaptiveRowLayoutTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Hosted SwiftUI layout and render tests verifying that adaptive row views
/// (`BookmarkCardView`, `StopBookmarkRow`, `HomeNearbyDepartureRow`,
/// `HomeStopRow`, `HomeAlarmRow`, `TripStopRunRow`, `TripStopRow`,
/// `SearchListRowView` via `SearchResultRow`, and `RouteListRow`) preserve
/// compact default `.large` layouts while adapting cleanly across AX1–AX5
/// without clipping or truncating long German, Polish, and Japanese strings.
@Suite(.serialized)
@MainActor
final class DynamicTypeAdaptiveRowLayoutTests: OBATestCase {

    private struct MultilingualSample {
        let language: String
        let localeIdentifier: String
        let shortText: String
        let longText: String
        let extraLongText: String
    }

    private struct StopArrivalFixture {
        let stop: Stop
        let route: Route
        let arrivalDeparture: ArrivalDeparture
    }

    private static let multilingualSamples: [MultilingualSample] = [
        MultilingualSample(
            language: "German",
            localeIdentifier: "de_DE",
            shortText: "Hauptbahnhof",
            longText: "Hauptbahnhof Südausgang über Universitätsklinikum – Straßenbahnlinie 14E",
            extraLongText: "Hauptbahnhof Südausgang über Universitätsklinikum – Straßenbahnlinie 14E Richtung Flughafen Terminal 2 und Messegelände Ost (Schienenersatzverkehr)"
        ),
        MultilingualSample(
            language: "Polish",
            localeIdentifier: "pl_PL",
            shortText: "Dworzec",
            longText: "Dworzec Centralny Zachodni przez Plac Konstytucji i Aleje Jerozolimskie",
            extraLongText: "Dworzec Centralny Zachodni przez Plac Konstytucji i Aleje Jerozolimskie – Przystanek Komunikacji Miejskiej 04 Kierunek Lotnisko Chopina"
        ),
        MultilingualSample(
            language: "Japanese",
            localeIdentifier: "ja_JP",
            shortText: "東京駅",
            longText: "東京駅丸の内南口経由・新宿駅西口バスターミナル行",
            extraLongText: "東京駅丸の内南口経由・新宿駅西口バスターミナル行（快速急行・全停留所停車案内・羽田空港国際線ターミナル連絡バス）"
        )
    ]

    /// Maps UIKit content size categories (`.large`, `.accessibilityLarge`,
    /// `.accessibilityExtraExtraExtraLarge`) to SwiftUI `DynamicTypeSize`.
    private static let axLarge: DynamicTypeSize = DynamicTypeSize(.accessibilityLarge) ?? .accessibility2
    private static let axXXXLarge: DynamicTypeSize = DynamicTypeSize(.accessibilityExtraExtraExtraLarge) ?? .accessibility5

    private var formatters: Formatters!
    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        formatters = makeFormatters(localeIdentifier: "en_US")
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func makeFormatters(localeIdentifier: String) -> Formatters {
        let formatters = Formatters(
            locale: Locale(identifier: localeIdentifier),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        formatters.timeFormatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
        return formatters
    }

    private func fittedSize<V: View>(
        _ view: V,
        dynamicTypeSize: DynamicTypeSize,
        width: CGFloat = 350,
        layoutDirection: LayoutDirection = .leftToRight,
        formatters: Formatters? = nil
    ) -> CGSize {
        let configured = view
            .defaultAppStorage(userDefaults)
            .environment(\.obaFormatters, formatters ?? self.formatters)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.layoutDirection, layoutDirection)
        let host = UIHostingController(rootView: configured)
        return host.sizeThatFits(in: CGSize(width: width, height: 8000))
    }

    private func assertHostedRenderHasInk<V: View>(
        _ view: V,
        dynamicTypeSize: DynamicTypeSize,
        width: CGFloat = 350,
        layoutDirection: LayoutDirection = .leftToRight,
        formatters: Formatters? = nil
    ) throws {
        let configured = view
            .defaultAppStorage(userDefaults)
            .environment(\.obaFormatters, formatters ?? self.formatters)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.layoutDirection, layoutDirection)
        let fitted = UIHostingController(rootView: configured)
            .sizeThatFits(in: CGSize(width: width, height: 8000))
        #expect(fitted.width <= width + 1)
        #expect(fitted.height > 0)

        let canvasHeight = min(max(ceil(fitted.height) + 16, 60), 1200)
        let render = try HostedRender(
            configured.frame(width: width, alignment: .topLeading),
            size: CGSize(width: width, height: canvasHeight)
        )
        let inkBounds = render.boundingBox { red, green, blue in
            (red + green + blue) / 3 < 245
        }
        #expect(inkBounds != nil)
    }

    private func makeStopAndArrival(
        stopName: String,
        routeShortName: String,
        routeLongName: String,
        headsign: String,
        minutesFromNow: Double = 7
    ) throws -> StopArrivalFixture {
        let referencesDict = Self.makeReferencesDictionary(
            stopName: stopName,
            routeShortName: routeShortName,
            routeLongName: routeLongName
        )
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: referencesDict)
        let stop = try #require(references.stopWithID("1_stop_1"))
        let route = try #require(references.routeWithID("1_100"))

        let nowMs = Int64(Date().addingTimeInterval(minutesFromNow * 60).timeIntervalSince1970 * 1000)
        let depDict = Self.makeDepartureDictionary(nowMs: nowMs, routeShortName: routeShortName, headsign: headsign)
        let departure = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: depDict)
        departure.loadReferences(references, regionIdentifier: pugetSoundRegionIdentifier)
        return StopArrivalFixture(stop: stop, route: route, arrivalDeparture: departure)
    }

    private static func makeReferencesDictionary(
        stopName: String,
        routeShortName: String,
        routeLongName: String
    ) -> [String: Any] {
        [
            "agencies": [[
                "id": "1",
                "name": "Metro Transit",
                "url": "https://example.com",
                "timezone": "America/Los_Angeles",
                "lang": "en",
                "phone": "555-0100",
                "privateService": false
            ]],
            "routes": [[
                "id": "1_100",
                "agencyId": "1",
                "shortName": routeShortName,
                "longName": routeLongName,
                "type": 3
            ]],
            "stops": [[
                "id": "1_stop_1",
                "code": "987654",
                "name": stopName,
                "lat": 47.6097,
                "lon": -122.3331,
                "locationType": 0,
                "routeIds": ["1_100"]
            ]]
        ]
    }

    private static func makeDepartureDictionary(
        nowMs: Int64,
        routeShortName: String,
        headsign: String
    ) -> [String: Any] {
        [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 120.0,
            "lastUpdateTime": nowMs,
            "numberOfStopsAway": 2,
            "predicted": true,
            "routeId": "1_100",
            "routeShortName": routeShortName,
            "scheduledArrivalTime": nowMs,
            "scheduledDepartureTime": nowMs,
            "serviceDate": nowMs,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "1_stop_1",
            "stopSequence": 1,
            "tripHeadsign": headsign,
            "tripId": "1_trip_ax",
            "vehicleId": "1_veh_ax"
        ]
    }

    private struct StopTimeEntry: TripStopListEntry {
        let stopID: StopID
        let stopName: String
        let scheduledArrival: Date?
        var stopCoordinate: CLLocationCoordinate2D?
    }

    // MARK: - BookmarkCardView & StopBookmarkRow

    @Test func `BookmarkCardView adapts across large, AX2, and AX5 without truncating multilingual names`() throws {
        for sample in Self.multilingualSamples {
            try assertBookmarkCardAdapts(for: sample)
        }
    }

    private func assertBookmarkCardAdapts(for sample: MultilingualSample) throws {
        let dep1 = try makeStopAndArrival(
            stopName: sample.longText,
            routeShortName: "14E-EXP",
            routeLongName: sample.longText,
            headsign: sample.longText,
            minutesFromNow: 125
        ).arrivalDeparture
        let dep2 = try makeStopAndArrival(
            stopName: sample.longText,
            routeShortName: "14E-EXP",
            routeLongName: sample.longText,
            headsign: sample.longText,
            minutesFromNow: 145
        ).arrivalDeparture

        let shortBookmark = try #require(Bookmark(
            name: sample.shortText,
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: dep1,
            destinationStop: nil
        ))
        let extraLongBookmark = try #require(Bookmark(
            name: sample.extraLongText,
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: dep1,
            destinationStop: nil
        ))

        let shortRow = BookmarkRowViewModel(bookmark: shortBookmark, arrivalDepartures: [dep1, dep2], highlightedTripIDs: [])
        let longRow = BookmarkRowViewModel(bookmark: extraLongBookmark, arrivalDepartures: [dep1, dep2], highlightedTripIDs: [])

        let localeFormatters = makeFormatters(localeIdentifier: sample.localeIdentifier)
        let largeSize = fittedSize(BookmarkCardView(row: longRow), dynamicTypeSize: .large, formatters: localeFormatters)
        let axLargeSize = fittedSize(BookmarkCardView(row: longRow), dynamicTypeSize: Self.axLarge, formatters: localeFormatters)
        let axXXXLargeSize = fittedSize(BookmarkCardView(row: longRow), dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)

        let shortAXLargeSize = fittedSize(BookmarkCardView(row: shortRow), dynamicTypeSize: Self.axLarge, formatters: localeFormatters)
        let shortAXXXXLargeSize = fittedSize(BookmarkCardView(row: shortRow), dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)

        #expect(largeSize.height < axLargeSize.height, "\(sample.language) BookmarkCardView should grow at accessibilityLarge")
        #expect(axLargeSize.height < axXXXLargeSize.height, "\(sample.language) BookmarkCardView should grow at AX5")
        #expect(axLargeSize.height > shortAXLargeSize.height, "\(sample.language) long name should wrap uncapped at accessibilityLarge")
        #expect(axXXXLargeSize.height > shortAXXXXLargeSize.height, "\(sample.language) long name should wrap uncapped at AX5")
        #expect(axXXXLargeSize.width <= 351, "\(sample.language) BookmarkCardView must not overflow horizontally at AX5")

        try assertHostedRenderHasInk(BookmarkCardView(row: longRow), dynamicTypeSize: .large, formatters: localeFormatters)
        try assertHostedRenderHasInk(BookmarkCardView(row: longRow), dynamicTypeSize: Self.axLarge, formatters: localeFormatters)
        try assertHostedRenderHasInk(BookmarkCardView(row: longRow), dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)
    }

    @Test func `BookmarkCardView offline timetable status wraps cleanly across AX sizes`() throws {
        let fixture = try makeStopAndArrival(
            stopName: Self.multilingualSamples[0].longText,
            routeShortName: "44E",
            routeLongName: Self.multilingualSamples[0].longText,
            headsign: Self.multilingualSamples[0].longText
        )
        let bookmark = try #require(Bookmark(
            name: Self.multilingualSamples[0].extraLongText,
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: fixture.arrivalDeparture,
            destinationStop: nil
        ))
        let now = Date()
        let scheduled = [
            ScheduledDeparture(tripID: "s1", routeID: fixture.route.id, tripHeadsign: Self.multilingualSamples[0].longText, route: fixture.route, date: now.addingTimeInterval(360)),
            ScheduledDeparture(tripID: "s2", routeID: fixture.route.id, tripHeadsign: Self.multilingualSamples[0].longText, route: fixture.route, date: now.addingTimeInterval(960))
        ]
        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: [],
            savedArrivalsDate: now,
            scheduledDepartures: scheduled
        )

        let largeSize = fittedSize(BookmarkCardView(row: row), dynamicTypeSize: .large, width: 320)
        let axLargeSize = fittedSize(BookmarkCardView(row: row), dynamicTypeSize: Self.axLarge, width: 320)
        let ax5Size = fittedSize(BookmarkCardView(row: row), dynamicTypeSize: Self.axXXXLarge, width: 320)

        #expect(largeSize.height < axLargeSize.height)
        #expect(axLargeSize.height < ax5Size.height)
        #expect(ax5Size.width <= 321)
        try assertHostedRenderHasInk(BookmarkCardView(row: row), dynamicTypeSize: Self.axXXXLarge, width: 320, layoutDirection: .rightToLeft)
    }

    @Test func `StopBookmarkRow stacks vertically at AX sizes without truncating multilingual names`() throws {
        for sample in Self.multilingualSamples {
            let stop = try makeStopAndArrival(
                stopName: sample.longText,
                routeShortName: "14E",
                routeLongName: sample.longText,
                headsign: sample.longText
            ).stop
            let shortRow = BookmarkRowViewModel(
                bookmark: Bookmark(name: sample.shortText, regionIdentifier: pugetSoundRegionIdentifier, stop: stop),
                arrivalDepartures: [],
                highlightedTripIDs: []
            )
            let extraLongRow = BookmarkRowViewModel(
                bookmark: Bookmark(name: sample.extraLongText, regionIdentifier: pugetSoundRegionIdentifier, stop: stop),
                arrivalDepartures: [],
                highlightedTripIDs: []
            )

            let largeSize = fittedSize(StopBookmarkRow(row: extraLongRow), dynamicTypeSize: .large)
            let axLargeSize = fittedSize(StopBookmarkRow(row: extraLongRow), dynamicTypeSize: Self.axLarge)
            let ax5Size = fittedSize(StopBookmarkRow(row: extraLongRow), dynamicTypeSize: Self.axXXXLarge)
            let shortAX5Size = fittedSize(StopBookmarkRow(row: shortRow), dynamicTypeSize: Self.axXXXLarge)

            #expect(largeSize.height < axLargeSize.height)
            #expect(axLargeSize.height < ax5Size.height)
            #expect(ax5Size.height > shortAX5Size.height, "\(sample.language) StopBookmarkRow should unwrap full name at AX5")
            #expect(ax5Size.width <= 351)

            try assertHostedRenderHasInk(StopBookmarkRow(row: extraLongRow), dynamicTypeSize: Self.axXXXLarge)
        }
    }

    // MARK: - HomeNearbyDepartureRow & HomeStopRow

    @Test func `HomeNearbyDepartureRow stays compact at large and expands without truncation across AX1–AX5`() throws {
        let userLocation = CLLocation(latitude: 47.6062, longitude: -122.3321)

        for sample in Self.multilingualSamples {
            let shortFixture = try makeStopAndArrival(
                stopName: sample.shortText,
                routeShortName: "14E",
                routeLongName: sample.shortText,
                headsign: sample.shortText,
                minutesFromNow: 6
            )
            let longFixture = try makeStopAndArrival(
                stopName: sample.extraLongText,
                routeShortName: "14E-EXP",
                routeLongName: sample.longText,
                headsign: sample.extraLongText,
                minutesFromNow: 112
            )

            let shortView = HomeNearbyDepartureRow(
                departure: HomeNearbyDeparture(stop: shortFixture.stop, arrivalDeparture: shortFixture.arrivalDeparture, minutes: 6),
                userLocation: userLocation,
                onSelect: {}
            )
            let longView = HomeNearbyDepartureRow(
                departure: HomeNearbyDeparture(stop: longFixture.stop, arrivalDeparture: longFixture.arrivalDeparture, minutes: 112),
                userLocation: userLocation,
                onSelect: {}
            )

            let localeFormatters = makeFormatters(localeIdentifier: sample.localeIdentifier)
            let compactLarge = fittedSize(shortView, dynamicTypeSize: .large, formatters: localeFormatters)
            let longLarge = fittedSize(longView, dynamicTypeSize: .large, formatters: localeFormatters)
            let longAXLarge = fittedSize(longView, dynamicTypeSize: Self.axLarge, formatters: localeFormatters)
            let longAX5 = fittedSize(longView, dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)
            let shortAXLarge = fittedSize(shortView, dynamicTypeSize: Self.axLarge, formatters: localeFormatters)
            let shortAX5 = fittedSize(shortView, dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)

            #expect(compactLarge.height < 90, "Default .large HomeNearbyDepartureRow should stay compact")
            #expect(longLarge.height < longAXLarge.height)
            #expect(longAXLarge.height < longAX5.height)
            #expect(longAXLarge.height > shortAXLarge.height, "\(sample.language) headsign/subtitle must unwrap at accessibilityLarge")
            #expect(longAX5.height > shortAX5.height, "\(sample.language) headsign/subtitle must unwrap at AX5")
            #expect(longAX5.width <= 351)

            try assertHostedRenderHasInk(longView, dynamicTypeSize: .large, formatters: localeFormatters)
            try assertHostedRenderHasInk(longView, dynamicTypeSize: Self.axLarge, formatters: localeFormatters)
            try assertHostedRenderHasInk(longView, dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)
        }
    }

    @Test func `HomeStopRow and HomeAlarmRow adapt across large, AX2, and AX5`() throws {
        let sample = Self.multilingualSamples[1] // Polish
        let shortStop = try makeStopAndArrival(
            stopName: sample.shortText,
            routeShortName: "14E",
            routeLongName: sample.shortText,
            headsign: sample.shortText
        ).stop
        let longStop = try makeStopAndArrival(
            stopName: sample.extraLongText,
            routeShortName: "14E",
            routeLongName: sample.extraLongText,
            headsign: sample.extraLongText
        ).stop

        let shortStopRow = HomeStopRow(stop: shortStop, onSelect: {})
        let longStopRow = HomeStopRow(stop: longStop, onSelect: {})

        let largeSize = fittedSize(longStopRow, dynamicTypeSize: .large)
        let axLargeSize = fittedSize(longStopRow, dynamicTypeSize: Self.axLarge)
        let ax5Size = fittedSize(longStopRow, dynamicTypeSize: Self.axXXXLarge)
        let shortAX5Size = fittedSize(shortStopRow, dynamicTypeSize: Self.axXXXLarge)

        #expect(largeSize.height < axLargeSize.height)
        #expect(axLargeSize.height < ax5Size.height)
        #expect(ax5Size.height > shortAX5Size.height)
        #expect(ax5Size.width <= 351)
        try assertHostedRenderHasInk(longStopRow, dynamicTypeSize: Self.axXXXLarge)

        let alarmRow = HomeAlarmRow(title: sample.extraLongText, isLoading: false, onSelect: {})
        let alarmLarge = fittedSize(alarmRow, dynamicTypeSize: .large)
        let alarmAX5 = fittedSize(alarmRow, dynamicTypeSize: Self.axXXXLarge)
        #expect(alarmAX5.height > alarmLarge.height)
        #expect(alarmAX5.width <= 351)
        try assertHostedRenderHasInk(alarmRow, dynamicTypeSize: Self.axXXXLarge)
    }

    // MARK: - TripStopRunRow & TripStopRow

    @Test func `TripStopRunRow adapts across large, AX2, and AX5 for German, Polish, and Japanese locales`() throws {
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let stops = (0..<14).map { index in
            StopTimeEntry(
                stopID: "stop_\(index)",
                stopName: "Stop \(index)",
                scheduledArrival: baseDate.addingTimeInterval(Double(index) * 180)
            )
        }
        let model = TripStopListModel.make(
            stopTimes: stops,
            userStopID: "stop_12",
            userStopSequence: nil,
            closestStopID: "stop_6"
        )
        let group = try #require(model.groups.first)

        // Verify split copy helpers match the full summary title.
        let timeFormatter = formatters.timeFormatter
        let countText = TripStopRunCopy.countText(for: group)
        let rangeText = try #require(TripStopRunCopy.timeRangeText(for: group, time: { timeFormatter.string(from: $0) }))
        let fullTitle = TripStopRunCopy.title(for: group, time: { timeFormatter.string(from: $0) })
        #expect(fullTitle.contains(countText))
        #expect(fullTitle.contains(rangeText))

        let runRow = TripStopRunRow(
            group: group,
            isExpanded: false,
            isFirst: true,
            segmentAboveIsSpent: false,
            routeColor: Color(uiColor: ThemeColors.shared.brand),
            compactMode: false,
            onToggle: {}
        )

        for sample in Self.multilingualSamples {
            let localeFormatters = makeFormatters(localeIdentifier: sample.localeIdentifier)
            let largeSize = fittedSize(runRow, dynamicTypeSize: .large, width: 320, formatters: localeFormatters)
            let axLargeSize = fittedSize(runRow, dynamicTypeSize: Self.axLarge, width: 320, formatters: localeFormatters)
            let ax5Size = fittedSize(runRow, dynamicTypeSize: Self.axXXXLarge, width: 320, formatters: localeFormatters)

            #expect(largeSize.height < axLargeSize.height, "\(sample.language) TripStopRunRow should grow at accessibilityLarge")
            #expect(axLargeSize.height < ax5Size.height, "\(sample.language) TripStopRunRow should grow at AX5")
            #expect(ax5Size.width <= 321, "\(sample.language) TripStopRunRow must not overflow narrow width at AX5")

            try assertHostedRenderHasInk(runRow, dynamicTypeSize: .large, width: 320, formatters: localeFormatters)
            try assertHostedRenderHasInk(runRow, dynamicTypeSize: Self.axLarge, width: 320, formatters: localeFormatters)
            try assertHostedRenderHasInk(runRow, dynamicTypeSize: Self.axXXXLarge, width: 320, formatters: localeFormatters)
        }
    }

    @Test func `TripStopRow unwraps long multilingual stop names at AX2 and AX5`() throws {
        let arrival = Date(timeIntervalSince1970: 1_800_000_000)

        for sample in Self.multilingualSamples {
            let shortModel = TripStopListModel.make(
                stopTimes: [StopTimeEntry(stopID: "s1", stopName: sample.shortText, scheduledArrival: arrival)],
                userStopID: nil,
                userStopSequence: nil,
                closestStopID: nil
            )
            let longModel = TripStopListModel.make(
                stopTimes: [StopTimeEntry(stopID: "s1", stopName: sample.extraLongText, scheduledArrival: arrival)],
                userStopID: nil,
                userStopSequence: nil,
                closestStopID: nil
            )
            let shortRowModel = try #require(shortModel.rows.first)
            let longRowModel = try #require(longModel.rows.first)

            let shortView = TripStopRow(
                row: shortRowModel,
                isFirst: true,
                isLast: true,
                segmentAboveIsSpent: false,
                routeColor: Color(uiColor: ThemeColors.shared.brand),
                routeType: .bus,
                compactMode: false,
                onSelect: {}
            )
            let longView = TripStopRow(
                row: longRowModel,
                isFirst: true,
                isLast: true,
                segmentAboveIsSpent: false,
                routeColor: Color(uiColor: ThemeColors.shared.brand),
                routeType: .bus,
                compactMode: false,
                onSelect: {}
            )

            let localeFormatters = makeFormatters(localeIdentifier: sample.localeIdentifier)
            let largeSize = fittedSize(longView, dynamicTypeSize: .large, formatters: localeFormatters)
            let axLargeSize = fittedSize(longView, dynamicTypeSize: Self.axLarge, formatters: localeFormatters)
            let ax5Size = fittedSize(longView, dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)
            let shortAX5Size = fittedSize(shortView, dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)

            #expect(largeSize.height < axLargeSize.height)
            #expect(axLargeSize.height < ax5Size.height)
            #expect(ax5Size.height > shortAX5Size.height, "\(sample.language) TripStopRow must unwrap full name at AX5")
            #expect(ax5Size.width <= 351)

            try assertHostedRenderHasInk(longView, dynamicTypeSize: Self.axXXXLarge, formatters: localeFormatters)
        }
    }

    // MARK: - SearchListRowView (SearchResultRow) & RouteListRow

    @Test func `SearchListRowView built from SearchResultRow preserves compact large rows and unwraps at AX2 and AX5`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))

        for sample in Self.multilingualSamples {
            let shortFixture = try makeStopAndArrival(
                stopName: sample.shortText,
                routeShortName: "14E",
                routeLongName: sample.shortText,
                headsign: sample.shortText
            )
            let longFixture = try makeStopAndArrival(
                stopName: sample.extraLongText,
                routeShortName: "14E",
                routeLongName: sample.extraLongText,
                headsign: sample.extraLongText
            )

            let shortStopRow = try #require(SearchResultRow.row(for: shortFixture.stop, application: application, onSelect: {}))
            let longStopRow = try #require(SearchResultRow.row(for: longFixture.stop, application: application, onSelect: {}))
            let longRouteRow = try #require(SearchResultRow.row(for: longFixture.route, application: application, onSelect: {}))
            let shortRouteRow = try #require(SearchResultRow.row(for: shortFixture.route, application: application, onSelect: {}))

            // 1. Stop search result row
            let stopLarge = fittedSize(SearchListRowView(row: longStopRow), dynamicTypeSize: .large)
            let stopAXLarge = fittedSize(SearchListRowView(row: longStopRow), dynamicTypeSize: Self.axLarge)
            let stopAX5 = fittedSize(SearchListRowView(row: longStopRow), dynamicTypeSize: Self.axXXXLarge)
            let shortStopAX5 = fittedSize(SearchListRowView(row: shortStopRow), dynamicTypeSize: Self.axXXXLarge)

            #expect(stopLarge.height < stopAXLarge.height)
            #expect(stopAXLarge.height < stopAX5.height)
            #expect(stopAX5.height > shortStopAX5.height, "\(sample.language) search stop row must unwrap at AX5")
            #expect(stopAX5.width <= 351)

            // 2. Route search result row (via RouteListRow)
            let routeLarge = fittedSize(SearchListRowView(row: longRouteRow), dynamicTypeSize: .large)
            let routeAXLarge = fittedSize(SearchListRowView(row: longRouteRow), dynamicTypeSize: Self.axLarge)
            let routeAX5 = fittedSize(SearchListRowView(row: longRouteRow), dynamicTypeSize: Self.axXXXLarge)
            let shortRouteAX5 = fittedSize(SearchListRowView(row: shortRouteRow), dynamicTypeSize: Self.axXXXLarge)

            #expect(routeLarge.height < routeAXLarge.height)
            #expect(routeAXLarge.height < routeAX5.height)
            #expect(routeAX5.height > shortRouteAX5.height, "\(sample.language) search route row must unwrap at AX5")
            #expect(routeAX5.width <= 351)

            try assertHostedRenderHasInk(SearchListRowView(row: longStopRow), dynamicTypeSize: .large)
            try assertHostedRenderHasInk(SearchListRowView(row: longStopRow), dynamicTypeSize: Self.axLarge)
            try assertHostedRenderHasInk(SearchListRowView(row: longStopRow), dynamicTypeSize: Self.axXXXLarge)
            try assertHostedRenderHasInk(SearchListRowView(row: longRouteRow), dynamicTypeSize: Self.axXXXLarge)
        }
    }

    @Test func `SearchListRowView inline error, loading, and route rows adapt across AX sizes without overflow`() throws {
        let sample = Self.multilingualSamples[0] // German
        let errorRow = try #require(SearchResultRow.inlineErrorRow(
            selectionError: NSError(
                domain: "DynamicTypeAdaptiveRowLayoutTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: sample.extraLongText]
            ),
            failedResult: "failed",
            onRetrySelect: { _ in }
        ))
        let loadingRow = SearchListRow(kind: .loading, title: sample.extraLongText, icon: .system("bus"))
        let clearRow = SearchListRow(kind: .clearRecents, title: sample.extraLongText, icon: .system("trash"), action: {})

        for row in [errorRow, loadingRow, clearRow] {
            let largeSize = fittedSize(SearchListRowView(row: row), dynamicTypeSize: .large)
            let axLargeSize = fittedSize(SearchListRowView(row: row), dynamicTypeSize: Self.axLarge)
            let ax5Size = fittedSize(SearchListRowView(row: row), dynamicTypeSize: Self.axXXXLarge)

            #expect(largeSize.height < axLargeSize.height)
            #expect(axLargeSize.height < ax5Size.height)
            #expect(ax5Size.width <= 351)
            try assertHostedRenderHasInk(SearchListRowView(row: row), dynamicTypeSize: Self.axXXXLarge, layoutDirection: .rightToLeft)
        }

        // RouteListRow directly with Japanese long name and subtitle
        let jp = Self.multilingualSamples[2]
        let jpRoute = try makeStopAndArrival(
            stopName: jp.longText,
            routeShortName: "急行01",
            routeLongName: jp.extraLongText,
            headsign: jp.longText
        ).route
        let routeView = RouteListRow(route: jpRoute, subtitle: jp.extraLongText, action: {})
        let routeLarge = fittedSize(routeView, dynamicTypeSize: .large)
        let routeAX5 = fittedSize(routeView, dynamicTypeSize: Self.axXXXLarge)
        #expect(routeAX5.height > routeLarge.height)
        #expect(routeAX5.width <= 351)
        try assertHostedRenderHasInk(routeView, dynamicTypeSize: Self.axXXXLarge)
    }
}
