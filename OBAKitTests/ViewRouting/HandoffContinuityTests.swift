//
//  HandoffContinuityTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
import UIKit
@testable import App
@testable import OBAKit
@testable import OBAKitCore

/// End-to-end `NSUserActivity` Handoff continuity tests across Stop, Trip, and Route:
/// `UserActivityBuilder` encoding -> `SceneDelegate.continueUserActivity` -> `AppSheetRoute` / Classic UI,
/// including Universal Link / `userInfo` fallback, missing/switched regions, and `SheetCoordinator` /
/// `SceneDelegate` state restoration ownership.
@MainActor
@Suite(.serialized)
final class HandoffContinuityTests: OBATestCase {

    private var queue: OperationQueue!
    private var activeWindows: [UIWindow] = []
    private var previousKeyWindow: UIWindow?

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        previousKeyWindow = UIApplication.shared.keyWindowFromScene
    }

    isolated deinit {
        for window in activeWindows {
            window.isHidden = true
            window.rootViewController = nil
        }
        activeWindows.removeAll()
        previousKeyWindow?.makeKey()
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private final class TestApplicationDelegate: NSObject, ApplicationDelegate {
        var uiApplication: UIApplication? = UIApplication.shared
        var isIdleTimerDisabled = false
        var isRegisteredForRemoteNotifications = false

        func applicationReloadRootInterface(_ app: Application) {}
        func canOpenURL(_ url: URL) -> Bool { true }
        func open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler completion: ((Bool) -> Void)?) {
            completion?(true)
        }
    }

    private func makeDataLoader() -> MockDataLoader {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) {
            $0.url?.path.contains("/weather.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) {
            $0.url?.path.contains("/api/where/stops-for-location") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")) {
            $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        }
        let emptySurveys = Data(#"{"surveys":[],"region":{"id":1,"name":"Puget Sound"}}"#.utf8)
        dataLoader.mock(data: emptySurveys) { $0.url?.path.contains("/surveys.json") ?? false }
        return dataLoader
    }

    private func stubTripLookup(_ dataLoader: MockDataLoader) {
        dataLoader.mock(data: Fixtures.loadData(file: "arrival-and-departure-for-stop-1_11420.json")) {
            $0.url?.path.contains("/api/where/arrival-and-departure-for-stop") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "trip_details_1_18196913.json")) {
            $0.url?.path.contains("/api/where/trip-details") ?? false
        }
        let emptyShape = Data(#"{"data":{"entry":{"length":0,"points":"","levels":""}},"code":200,"version":2,"text":"OK","currentTime":1700000000000}"#.utf8)
        dataLoader.mock(data: emptyShape) { $0.url?.path.contains("/api/where/shape") ?? false }
    }

    private func stubRouteLookup(_ dataLoader: MockDataLoader) {
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_route_1_44.json")) {
            $0.url?.path.contains("/api/where/stops-for-route/1_44") ?? false
        }
        Fixtures.stubTripsForRoute(dataLoader: dataLoader)
    }

    private func stubTampaLookups(_ dataLoader: MockDataLoader) {
        let tampaHost = Fixtures.tampaRegion.OBABaseURL.host()
        dataLoader.mock(data: Data("{}".utf8)) { $0.url?.host() == tampaHost }
    }

    private func installMapPanelRoot(application: Application) throws -> (MapPanelRootController, TestApplicationDelegate) {
        let delegate = TestApplicationDelegate()
        application.delegate = delegate
        let panel = MapPanelRootController(application: application)
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = panel
        window.makeKeyAndVisible()
        activeWindows.append(window)
        panel.view.layoutIfNeeded()
        return (panel, delegate)
    }

    private func installClassicRoot(application: Application) throws -> (ClassicApplicationRootController, TestApplicationDelegate) {
        let delegate = TestApplicationDelegate()
        application.delegate = delegate
        let classic = ClassicApplicationRootController(application: application)
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = classic
        window.makeKeyAndVisible()
        activeWindows.append(window)
        classic.view.layoutIfNeeded()
        return (classic, delegate)
    }

    private func makeStopAndRegion(application: Application) throws -> (Stop, Region) {
        let stop = try #require(Fixtures.loadSomeStops().first)
        let region = try #require(application.regionsService.currentRegion)
        return (stop, region)
    }

    private func makeTripAndRegion(application: Application) throws -> (TripConvertible, Region) {
        let arrival = try Fixtures.loadRESTAPIPayload(
            type: ArrivalDeparture.self,
            fileName: "arrival-and-departure-for-stop-1_11420.json"
        )
        let region = try #require(application.regionsService.currentRegion)
        return (TripConvertible(arrivalDeparture: arrival), region)
    }

    private func makeRouteAndRegion(application: Application) throws -> (Route, Region) {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        let route = try #require(stopsForRoute.route)
        let region = try #require(application.regionsService.currentRegion)
        return (route, region)
    }

    // MARK: - MapPanel Round-Trips (encode -> continueUserActivity -> AppSheetRoute)

    @Test func `Stop Handoff round-trips to stopDetails AppSheetRoute with userInfo, webpageURL, or browsing-web`() throws {
        let application = buildApplication(queue: queue, dataLoader: makeDataLoader())
        let (panel, delegate) = try installMapPanelRoot(application: application)
        defer { withExtendedLifetime(delegate) {} }

        let builder = try #require(UserActivityBuilder(application: application))
        let (stop, region) = try makeStopAndRegion(application: application)

        // 1. Full activity (both userInfo and webpageURL)
        let full = builder.userActivity(for: stop, region: region)
        #expect(full.isEligibleForHandoff)
        #expect(SceneDelegate.continueUserActivity(full, app: application))
        #expect(panel.coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])

        // 2. Webpage URL only (userInfo stripped)
        panel.coordinator.popToRoot()
        let urlOnly = builder.userActivity(for: stop, region: region)
        urlOnly.userInfo = [:]
        #expect(urlOnly.webpageURL != nil)
        #expect(SceneDelegate.continueUserActivity(urlOnly, app: application))
        #expect(panel.coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])

        // 3. userInfo only (custom region with no sidecarBaseURL)
        panel.coordinator.popToRoot()
        let infoOnly = builder.userActivity(for: stop, region: region)
        infoOnly.webpageURL = nil
        #expect(SceneDelegate.continueUserActivity(infoOnly, app: application))
        #expect(panel.coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])

        // 4. Universal Link browsing-web
        panel.coordinator.popToRoot()
        let browsing = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        browsing.webpageURL = full.webpageURL
        #expect(SceneDelegate.continueUserActivity(browsing, app: application))
        #expect(panel.coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])
    }

    @Test func `Trip Handoff round-trips to tripDetails AppSheetRoute preserving destinationStopID`() async throws {
        let dataLoader = makeDataLoader()
        stubTripLookup(dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let (panel, delegate) = try installMapPanelRoot(application: application)
        defer { withExtendedLifetime(delegate) {} }

        let builder = try #require(UserActivityBuilder(application: application))
        let (trip, region) = try makeTripAndRegion(application: application)

        // 1. Full activity with destinationStopID
        let full = try #require(builder.userActivity(for: trip, region: region, destinationStopID: "1_25900"))
        #expect(full.isEligibleForHandoff)
        #expect(SceneDelegate.continueUserActivity(full, app: application))
        await application.tripOpening?.value

        guard case .tripDetails(let resolvedTrip, let destID, _)? = panel.coordinator.stackedRoutes.last else {
            Issue.record("Expected .tripDetails on coordinator stackedRoutes")
            return
        }
        #expect(resolvedTrip.tripID == trip.tripID)
        #expect(destID == "1_25900")

        // 2. Webpage URL fallback (userInfo cleared)
        panel.coordinator.popToRoot()
        let urlOnly = try #require(builder.userActivity(for: trip, region: region, destinationStopID: "1_25900"))
        urlOnly.userInfo = [:]
        #expect(SceneDelegate.continueUserActivity(urlOnly, app: application))
        await application.tripOpening?.value
        await poll(until: {
            if case .tripDetails(_, let dest, _)? = panel.coordinator.stackedRoutes.last {
                return dest == "1_25900"
            }
            return false
        }, "Expected .tripDetails via webpageURL fallback")

        // 3. userInfo only (no sidecarBaseURL)
        panel.coordinator.popToRoot()
        let infoOnly = try #require(builder.userActivity(for: trip, region: region, destinationStopID: "1_25900"))
        infoOnly.webpageURL = nil
        #expect(SceneDelegate.continueUserActivity(infoOnly, app: application))
        await application.tripOpening?.value
        await poll(until: {
            if case .tripDetails(_, let dest, _)? = panel.coordinator.stackedRoutes.last {
                return dest == "1_25900"
            }
            return false
        }, "Expected .tripDetails via userInfo fallback")
    }

    @Test func `Route Handoff round-trips to routeStops AppSheetRoute with userInfo, webpageURL, or browsing-web`() async throws {
        let dataLoader = makeDataLoader()
        stubRouteLookup(dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let (panel, delegate) = try installMapPanelRoot(application: application)
        defer { withExtendedLifetime(delegate) {} }

        let builder = try #require(UserActivityBuilder(application: application))
        let (route, region) = try makeRouteAndRegion(application: application)

        // 1. Full activity
        let full = try #require(builder.userActivity(for: route, region: region))
        #expect(full.isEligibleForHandoff)
        #expect(SceneDelegate.continueUserActivity(full, app: application))
        await application.routeOpening?.value
        await poll(until: {
            if case .routeStops = panel.coordinator.stackedRoutes.last { return true }
            return false
        }, "Expected .routeStops on coordinator")
        if case .routeStops(let stopsForRoute)? = panel.coordinator.stackedRoutes.last {
            #expect(stopsForRoute.routeID == "1_44")
        }

        // 2. Webpage URL fallback (userInfo cleared)
        panel.coordinator.popToRoot()
        let urlOnly = try #require(builder.userActivity(for: route, region: region))
        urlOnly.userInfo = [:]
        #expect(SceneDelegate.continueUserActivity(urlOnly, app: application))
        await application.routeOpening?.value
        await poll(until: {
            if case .routeStops = panel.coordinator.stackedRoutes.last { return true }
            return false
        }, "Expected .routeStops via webpageURL")

        // 3. userInfo only (no sidecarBaseURL)
        panel.coordinator.popToRoot()
        let infoOnly = try #require(builder.userActivity(for: route, region: region))
        infoOnly.webpageURL = nil
        #expect(SceneDelegate.continueUserActivity(infoOnly, app: application))
        await application.routeOpening?.value
        await poll(until: {
            if case .routeStops = panel.coordinator.stackedRoutes.last { return true }
            return false
        }, "Expected .routeStops via userInfo")

        // 4. Universal Link browsing-web
        panel.coordinator.popToRoot()
        let browsing = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        browsing.webpageURL = full.webpageURL
        #expect(SceneDelegate.continueUserActivity(browsing, app: application))
        await application.routeOpening?.value
        await poll(until: {
            if case .routeStops = panel.coordinator.stackedRoutes.last { return true }
            return false
        }, "Expected .routeStops via browsing-web")
    }

    // MARK: - Classic Mode Round-Trips & RouteStopsViewController

    @Test func `Stop, Trip, and Route Handoff round-trip in Classic mode`() async throws {
        let dataLoader = makeDataLoader()
        stubTripLookup(dataLoader)
        stubRouteLookup(dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")) {
            $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let (classic, delegate) = try installClassicRoot(application: application)
        defer { withExtendedLifetime(delegate) {} }

        let builder = try #require(UserActivityBuilder(application: application))
        let (stop, region) = try makeStopAndRegion(application: application)
        let (trip, _) = try makeTripAndRegion(application: application)
        let (route, _) = try makeRouteAndRegion(application: application)

        // Stop
        let stopActivity = builder.userActivity(for: stop, region: region)
        #expect(SceneDelegate.continueUserActivity(stopActivity, app: application))
        let mapNav = try #require(classic.mapController.navigationController)
        #expect(mapNav.topViewController is StopPageViewController)

        // Reset navigation stack without animation so UIKit doesn't drop a nested push during Stop's transition
        mapNav.setViewControllers([classic.mapController], animated: false)

        // Trip
        let tripActivity = try #require(builder.userActivity(for: trip, region: region, destinationStopID: "1_25900"))
        #expect(SceneDelegate.continueUserActivity(tripActivity, app: application))
        await application.tripOpening?.value
        await poll(until: { mapNav.topViewController is TripMapHostViewController }, "Expected Classic mode to push TripMapHostViewController")
        let tripHost = try #require(mapNav.topViewController as? TripMapHostViewController)
        #expect(tripHost.destinationStopID == "1_25900")

        // Route
        classic.selectedIndex = ClassicApplicationRootController.Page.more.rawValue
        let routeActivity = try #require(builder.userActivity(for: route, region: region))
        #expect(SceneDelegate.continueUserActivity(routeActivity, app: application))
        await application.routeOpening?.value
        await poll(until: {
            classic.selectedIndex == ClassicApplicationRootController.Page.map.rawValue
                && application.mapRegionManager.searchResponse != nil
        }, "Expected Classic mode to show route on map")
        let shownRouteIDs = application.mapRegionManager.searchResponse?.results.compactMap {
            ($0 as? Route)?.id ?? ($0 as? StopsForRoute)?.routeID
        }
        #expect(shownRouteIDs == ["1_44"])
    }

    @Test func `RouteStopsViewController publishes Handoff activity and preserves userInfo across UIKit clear`() throws {
        let application = buildApplication(queue: queue, dataLoader: makeDataLoader())
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        let controller = RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)

        controller.beginUserActivity()
        let activity = try #require(controller.userActivity)
        #expect(activity.isEligibleForHandoff)
        #expect(activity.activityType == application.userActivityBuilder?.routeActivityType)
        #expect(SceneDelegate.userActivity(for: controller) === activity)

        // Simulate UIKit clearing userInfo before calling updateUserActivityState
        activity.userInfo = [:]
        controller.updateUserActivityState(activity)
        #expect(activity.userInfo?[UserActivityBuilder.UserInfoKeys.routeID] as? String == "1_44")
        #expect(activity.userInfo?[UserActivityBuilder.UserInfoKeys.regionID] as? Int == 1)

        controller.invalidateUserActivity()
        #expect(controller.userActivity == nil)
    }

    // MARK: - Missing & Switched Region Fallback

    @Test func `Missing region defers Stop Handoff activity until matching region loads`() async throws {
        let application = buildApplication(queue: queue, dataLoader: makeDataLoader())
        let builder = try #require(UserActivityBuilder(application: application))
        let (stop, region) = try makeStopAndRegion(application: application)

        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        try #require(application.currentRegion == nil)

        #expect(SceneDelegate.continueUserActivity(builder.userActivity(for: stop, region: region), app: application))
        #expect(application.pendingStopID == stop.id)
        #expect(application.pendingStopRegionID == region.regionIdentifier)

        let (panel, delegate) = try installMapPanelRoot(application: application)
        defer { withExtendedLifetime(delegate) {} }
        application.regionsService.currentRegion = region

        await poll(until: { panel.coordinator.stackedRoutes.contains(.stopDetails(stopID: stop.id)) }, "Expected drained stop Handoff route")
        #expect(application.pendingStopID == nil)
    }

    @Test func `Missing region defers Trip and Route Handoff activities until matching region loads`() async throws {
        do {
            let dataLoader = makeDataLoader()
            stubTripLookup(dataLoader)
            let application = buildApplication(queue: queue, dataLoader: dataLoader)
            let builder = try #require(UserActivityBuilder(application: application))
            let (trip, region) = try makeTripAndRegion(application: application)

            userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
            try #require(application.currentRegion == nil)

            let tripActivity = try #require(builder.userActivity(for: trip, region: region, destinationStopID: "1_25900"))
            #expect(SceneDelegate.continueUserActivity(tripActivity, app: application))
            #expect(application.pendingTripDeepLink?.tripID == trip.tripID)
            #expect(application.pendingTripDeepLink?.destinationStopID == "1_25900")

            let (panel, delegate) = try installMapPanelRoot(application: application)
            defer { withExtendedLifetime(delegate) {} }
            application.regionsService.currentRegion = region

            await application.tripOpening?.value
            await poll(until: {
                panel.coordinator.stackedRoutes.contains {
                    if case .tripDetails(_, let dest, _) = $0 { return dest == "1_25900" }
                    return false
                }
            }, "Expected drained trip Handoff route")
            #expect(application.pendingTripDeepLink == nil)
        }

        do {
            let dataLoader = makeDataLoader()
            stubRouteLookup(dataLoader)
            let application = buildApplication(queue: queue, dataLoader: dataLoader)
            let builder = try #require(UserActivityBuilder(application: application))
            let (route, region) = try makeRouteAndRegion(application: application)

            userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
            try #require(application.currentRegion == nil)

            let routeActivity = try #require(builder.userActivity(for: route, region: region))
            #expect(SceneDelegate.continueUserActivity(routeActivity, app: application))
            #expect(application.pendingRouteDestination == RouteDestination(regionID: region.regionIdentifier, routeID: route.id))

            let (panel, delegate) = try installMapPanelRoot(application: application)
            defer { withExtendedLifetime(delegate) {} }
            application.regionsService.currentRegion = region

            await application.routeOpening?.value
            await poll(until: {
                panel.coordinator.stackedRoutes.contains {
                    if case .routeStops(let stopsForRoute) = $0 { return stopsForRoute.routeID == route.id }
                    return false
                }
            }, "Expected drained route Handoff route")
            #expect(application.pendingRouteDestination == nil)
        }
    }

    @Test func `Switched region drops mismatched Stop, Trip, and Route Handoff activities without fetching`() async throws {
        let dataLoader = makeDataLoader()
        stubTampaLookups(dataLoader)
        dataLoader.onUnmatchedRequest = MockDataLoader.throwOnUnmatchedRequest
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)

        let builder = try #require(UserActivityBuilder(application: application))
        let (stop, pugetSound) = try makeStopAndRegion(application: application)
        let (trip, _) = try makeTripAndRegion(application: application)
        let (route, _) = try makeRouteAndRegion(application: application)

        // Encode activities in Puget Sound, then switch active region to Tampa.
        let stopActivity = builder.userActivity(for: stop, region: pugetSound)
        let tripActivity = try #require(builder.userActivity(for: trip, region: pugetSound))
        let routeActivity = try #require(builder.userActivity(for: route, region: pugetSound))

        application.regionsService.currentRegion = Fixtures.tampaRegion
        let (panel, delegate) = try installMapPanelRoot(application: application)
        defer { withExtendedLifetime(delegate) {} }

        let errorsBefore = analytics.reportedErrors.count

        // Stop in mismatched region
        _ = SceneDelegate.continueUserActivity(stopActivity, app: application)
        #expect(application.pendingStopID == nil)
        #expect(panel.coordinator.stackedRoutes.isEmpty)
        await poll(until: { analytics.reportedErrors.count > errorsBefore }, "Expected mismatch error for stop")

        // Trip in mismatched region
        _ = SceneDelegate.continueUserActivity(tripActivity, app: application)
        #expect(application.pendingTripDeepLink == nil)
        #expect(application.tripOpening == nil)
        #expect(panel.coordinator.stackedRoutes.isEmpty)

        // Route in mismatched region
        let errorsBeforeRoute = analytics.reportedErrors.count
        _ = SceneDelegate.continueUserActivity(routeActivity, app: application)
        #expect(application.pendingRouteDestination == nil)
        #expect(application.routeOpening == nil)
        #expect(panel.coordinator.stackedRoutes.isEmpty)
        await poll(until: { analytics.reportedErrors.count > errorsBeforeRoute }, "Expected mismatch error for route")
    }

    @Test func `Deferred Handoff activities from missing region are dropped when a different region loads`() async throws {
        let dataLoader = makeDataLoader()
        stubTampaLookups(dataLoader)
        dataLoader.onUnmatchedRequest = MockDataLoader.throwOnUnmatchedRequest
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)

        let builder = try #require(UserActivityBuilder(application: application))
        let (stop, pugetSound) = try makeStopAndRegion(application: application)
        let (trip, _) = try makeTripAndRegion(application: application)
        let (route, _) = try makeRouteAndRegion(application: application)

        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        try #require(application.currentRegion == nil)

        _ = SceneDelegate.continueUserActivity(builder.userActivity(for: stop, region: pugetSound), app: application)
        _ = SceneDelegate.continueUserActivity(try #require(builder.userActivity(for: trip, region: pugetSound)), app: application)
        _ = SceneDelegate.continueUserActivity(try #require(builder.userActivity(for: route, region: pugetSound)), app: application)

        let (panel, delegate) = try installMapPanelRoot(application: application)
        defer { withExtendedLifetime(delegate) {} }

        // Switching to Tampa drains and discards all Puget Sound pending items without opening them.
        application.regionsService.currentRegion = Fixtures.tampaRegion

        #expect(application.pendingStopID == nil)
        #expect(application.pendingTripDeepLink == nil)
        #expect(application.pendingRouteDestination == nil)
        #expect(application.tripOpening == nil)
        #expect(application.routeOpening == nil)
        #expect(panel.coordinator.stackedRoutes.isEmpty)
        await poll(until: {
            analytics.reportedErrors.contains {
                $0.localizedDescription == "This route is in a different region than the one you're using, so it can't be opened."
            }
        }, "Expected route mismatch error on drain")
    }

    // MARK: - SheetCoordinator & MapPanelRootController State Restoration

    @Test func `SheetCoordinator enforces topmost ownership and MapPanelRootController restores userInfo`() throws {
        let application = buildApplication(queue: queue, dataLoader: makeDataLoader())
        let builder = try #require(UserActivityBuilder(application: application))
        let (stop, region) = try makeStopAndRegion(application: application)
        let (trip, _) = try makeTripAndRegion(application: application)
        let (route, _) = try makeRouteAndRegion(application: application)

        let panel = MapPanelRootController(application: application)
        #expect(SceneDelegate.userActivity(for: panel) == nil)

        // Stop sheet publishes through coordinator sink
        let stopRoute = AppSheetRoute.stopDetails(stopID: stop.id)
        panel.coordinator.push(stopRoute)
        let stopActivity = builder.userActivity(for: stop, region: region)
        panel.coordinator.userActivitySink(for: stopRoute).publish(stopActivity)
        #expect(SceneDelegate.userActivity(for: panel) === stopActivity)

        // Clearing an older route never clobbers a newer route's activity
        let tripRoute = AppSheetRoute.tripDetails(trip, destinationStopID: "1_25900")
        panel.coordinator.push(tripRoute)
        #expect(panel.coordinator.activeUserActivity == nil)
        let tripActivity = try #require(builder.userActivity(for: trip, region: region, destinationStopID: "1_25900"))
        panel.coordinator.userActivitySink(for: tripRoute).publish(tripActivity)
        panel.coordinator.userActivitySink(for: stopRoute).publish(nil)
        #expect(panel.coordinator.activeUserActivity === tripActivity)
        #expect(SceneDelegate.userActivity(for: panel) === tripActivity)

        // UIKit clearing userInfo on MapPanelRootController restores via updateUserActivityState
        tripActivity.userInfo = [:]
        panel.updateUserActivityState(tripActivity)
        #expect(tripActivity.userInfo?[UserActivityBuilder.UserInfoKeys.tripID] as? String == trip.tripID)
        #expect(tripActivity.userInfo?[UserActivityBuilder.UserInfoKeys.destinationStopID] as? String == "1_25900")

        // Fallback synthesis works for routeStops when SwiftUI sheets have not mounted
        panel.coordinator.popToRoot()
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        panel.coordinator.push(.routeStops(stopsForRoute))
        let fallbackRouteActivity = try #require(SceneDelegate.userActivity(for: panel))
        #expect(fallbackRouteActivity.activityType == builder.routeActivityType)
        #expect(fallbackRouteActivity.userInfo?[UserActivityBuilder.UserInfoKeys.routeID] as? String == route.id)
    }
}
