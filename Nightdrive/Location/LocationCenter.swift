import CoreLocation
import Observation
import os
import UIKit

/// iOS's side of the places (Nightdrive #5791, protocol.md › Places): the permission, a region around each place, and
/// iOS's word on them for PlaceWatcher, which tells the computers. iOS itself watches the regions and starts the app
/// in the background when the device crosses one, so the app never follows where the device is. A position is asked only at a
/// press: "Set to where I am now", sent as the place's centre and not kept, and the page's map (HereBridge, #6022), which
/// shows it and sends it nowhere.
///
/// CLLocationManager's regions and not CLMonitor: they need no task of the app's own waiting for the events, and start
/// an ended app with only the delegate in place.
@MainActor @Observable final class LocationCenter: NSObject {
    static let shared = LocationCenter()
    nonisolated private static let log = Logger(subsystem: "sh.nightdrive.app", category: "places")
    /// Metres: a position less sure than this doesn't make a place's centre
    private static let sureEnough: CLLocationAccuracy = 100

    /// What the user has to change in iOS's Settings for the switch to be on
    enum Missing { case location, always, precise }
    /// Why the map gets no position: iOS doesn't let the app, or Location Services are off for the whole device
    enum Refused: Error { case denied, off }

    let watcher: PlaceWatcher
    private(set) var authorization: CLAuthorizationStatus
    private(set) var precise: Bool
    /// The app's computers (Places), read at each refresh; nil before there is a scene to say
    @ObservationIgnored var computers: (() -> [URL])?

    @ObservationIgnored private let manager = CLLocationManager()
    /// The switch was just turned on: "While Using" is followed by iOS's question for Always
    @ObservationIgnored private var asking = false
    /// Who waits for the one position under way, and for the answer to iOS's question
    @ObservationIgnored private var positions: [CheckedContinuation<CLLocation, any Error>] = []
    @ObservationIgnored private var permissions: [CheckedContinuation<Void, Never>] = []

    static var available: Bool { CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) }

    /// The switch as shown: turned on, and iOS lets it be
    var on: Bool { watcher.state.enabled && allowed }
    private var allowed: Bool { authorization == .authorizedAlways && precise }

    var missing: Missing? {
        guard watcher.state.enabled else { return nil }
        switch authorization {
        case .denied, .restricted: return .location
        case .authorizedWhenInUse: return .always
        case .authorizedAlways: return precise ? nil : .precise
        default: return nil
        }
    }

    override init() {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: SameOriginRedirects.shared, delegateQueue: nil)
        let keychain = PushStateKeychain(service: "sh.nightdrive.app.places")
        watcher = PlaceWatcher(computer: HTTPPlaceComputer(session: session),
                               name: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone",
                               load: { keychain.load() }, store: { _ = keychain.save($0) }, hub: Self.leave)
        authorization = manager.authorizationStatus
        precise = manager.accuracyAuthorization == .fullAccuracy
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        watcher.circlesChanged = { [weak self] in self?.monitor() }
    }

    /// From the app's init: a crossing that started the app is told as soon as there is a delegate
    func start() { manager.delegate = self }

    /// The switch
    func setEnabled(_ on: Bool) async {
        if on {
            watcher.enable(device: PushCenter.shared.registrar.keptDevice())
            switch manager.authorizationStatus {
            case .notDetermined:
                asking = true
                manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse:
                manager.requestAlwaysAuthorization()        // asked once; after that Settings is the way (missing)
            default: break
            }
        } else {
            asking = false
            watcher.disable()
        }
        await refresh()
    }

    /// At the switch, the app's coming to the front, and a change of the computers or of the permission: the places
    /// asked again, the regions made to match, what waited sent, and the computers told what is watched
    func refresh() async {
        authorization = manager.authorizationStatus
        precise = manager.accuracyAuthorization == .fullAccuracy
        watcher.reload()
        if on, let machines = computers?().filter({ !DemoSnapshot.isDemo($0) }) {
            watcher.keep(machines)
            await watcher.fetch(machines)
        } else if !on {
            watcher.pause()
        }
        monitor()
        await watcher.flush()
        await watcher.tell()
    }

    /// A place's circle set around where the device is now
    func setHere(_ machine: URL, _ place: String) async throws {
        let here = try await locate()
        guard here.horizontalAccuracy >= 0, here.horizontalAccuracy <= Self.sureEnough else {
            throw PlaceProblem(words: "Your position isn't precise enough here. Try again by a window or outside.")
        }
        try await watcher.centre(machine, place: place, lat: here.coordinate.latitude, lon: here.coordinate.longitude)
        await refresh()
    }

    /// Where the device is now, however sure (horizontalAccuracy says), for the map. iOS asks the first time, for While Using
    /// only: Always is the switch's (`asking`)
    func here() async throws -> CLLocation {
        // Off for the whole device reads as denied, or iOS's question gets no answer. Asked off the main thread, as iOS wants
        guard await Task.detached(operation: { CLLocationManager.locationServicesEnabled() }).value else { throw Refused.off }
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { (asked: CheckedContinuation<Void, Never>) in
                permissions.append(asked)
                manager.requestWhenInUseAuthorization()
            }
        }
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { throw Refused.denied }
        return try await locate()
    }

    /// iOS looks once at a time: one who asks meanwhile gets the same answer. Requested at each ask all the same, so one iOS
    /// dropped doesn't leave the later ones waiting for good
    private func locate() async throws -> CLLocation {
        do {
            return try await withCheckedThrowingContinuation {
                positions.append($0)
                manager.requestLocation()
            }
        } catch is CLError {
            throw PlaceProblem(words: "iOS didn't find where you are. Try again.")
        }
    }

    /// iOS's regions made the places' circles, and iOS asked on which side of each the device is
    private func monitor() {
        guard Self.available else { return }
        let circles = on ? watcher.state.circles : []
        let ids = Set(circles.map(\.id)), have = manager.monitoredRegions
        for r in have where !ids.contains(r.identifier) { manager.stopMonitoring(for: r) }
        for c in circles {
            if let r = have.first(where: { $0.identifier == c.id }) {
                manager.requestState(for: r)
                continue
            }
            let r = CLCircularRegion(center: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon),
                                     radius: min(c.radius, manager.maximumRegionMonitoringDistance), identifier: c.id)
            r.notifyOnEntry = true
            r.notifyOnExit = true
            manager.startMonitoring(for: r)     // its state is asked once iOS has it (didStartMonitoringFor)
        }
    }

    private func saw(_ circle: String, inside: Bool) {
        let watcher = watcher
        switch watcher.saw(circle, inside: inside) {
        case .same: break
        case .first: BackgroundTime.run("Places") { await watcher.tell() }
        case .crossed:
            Self.log.info("places: \(inside ? "arrived" : "left", privacy: .public)")
            BackgroundTime.run("Place crossing") { await watcher.flush() }
        }
    }

    /// The crossings to the Hub the computer named, when this device's Hub is that one
    private static let leave: PlaceWatcher.HubSend = { to, device, crossings in
        guard let url = await Places.savedHub else { return false }
        let session = HubClient.makeSession()
        defer { session.finishTasksAndInvalidate() }
        let file = PlacesOnHub(device: device, places: crossings.mapValues {
            .init(event: $0.event.rawValue, made: $0.made, left: $0.left)
        })
        do {
            try await file.send(to: HubClient(base: url, server: to.id, session: session, timeout: PlacesOnHub.timeout),
                                host: to.host, key: to.key)
            log.info("places: left on the Hub")
            return true
        } catch {
            log.error("places: to the Hub: \(String(describing: error), privacy: .public)")
            return false
        }
    }
}

// Called on the main thread, where the manager was made. The logs name no place and no position.
extension LocationCenter: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus, full = manager.accuracyAuthorization == .fullAccuracy
        MainActor.assumeIsolated {
            if status != .notDetermined {
                let waiting = permissions
                permissions = []
                for w in waiting { w.resume() }
            }
            guard status != authorization || full != precise else { return }    // also called once at the start
            authorization = status
            precise = full
            if asking, status != .notDetermined {
                asking = false
                if status == .authorizedWhenInUse { self.manager.requestAlwaysAuthorization() }
            }
            Task { await refresh() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        guard state != .unknown else { return }
        let id = region.identifier
        MainActor.assumeIsolated { saw(id, inside: state == .inside) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated { saw(id, inside: true) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated { saw(id, inside: false) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didStartMonitoringFor region: CLRegion) {
        manager.requestState(for: region)
    }

    nonisolated func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: any Error) {
        Self.log.error("places: a region isn't watched: \((error as NSError).code)")
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        MainActor.assumeIsolated {
            let waiting = positions
            positions = []
            for w in waiting { w.resume(returning: last) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        MainActor.assumeIsolated {
            let waiting = positions
            positions = []
            for w in waiting { w.resume(throwing: error) }
        }
    }
}
