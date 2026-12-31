import CoreLocation
import MapKit

/// `PlaceStore` with Core Location and Apple Maps. It asks for one position at
/// a time and never keeps following the phone.
@MainActor
final class Locator: NSObject, PlaceStore, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var asking: CheckedContinuation<Void, Never>?
    private var locating: CheckedContinuation<CLLocation, any Error>?

    override init() {
        super.init()
        manager.delegate = self
    }

    static var hasAccess: Bool {
        [.authorizedWhenInUse, .authorizedAlways].contains(CLLocationManager().authorizationStatus)
    }

    func hasAccess() -> Bool { Self.hasAccess }

    /// Shows the question of iOS the first time and waits for the answer.
    func ask() async {
        guard manager.authorizationStatus == .notDetermined, asking == nil else { return }
        await withCheckedContinuation {
            asking = $0
            manager.requestWhenInUseAuthorization()
        }
    }

    func position(exact: Bool) async throws -> Position {
        guard locating == nil else { throw CLError(.locationUnknown) }
        manager.desiredAccuracy = exact ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyReduced
        let location = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                locating = $0
                manager.requestLocation()
            }
        } onCancel: {
            Task { @MainActor in
                self.manager.stopUpdatingLocation()
                self.located(.failure(CancellationError()))
            }
        }
        return Position(
            coordinate: Coordinate(lat: location.coordinate.latitude, lon: location.coordinate.longitude),
            accuracy: max(0, location.horizontalAccuracy), time: location.timestamp,
            isApproximate: manager.accuracyAuthorization == .reducedAccuracy)
    }

    func name(of coordinate: Coordinate) async -> String? {
        let location = CLLocation(latitude: coordinate.lat, longitude: coordinate.lon)
        nonisolated(unsafe) let geocoder = CLGeocoder()
        let found = await withTaskCancellationHandler {
            try? await geocoder.reverseGeocodeLocation(location).first
        } onCancel: {
            Task { @MainActor in geocoder.cancelGeocode() }
        }
        return found?.locality ?? found?.subAdministrativeArea ?? found?.administrativeArea
    }

    func search(_ query: String, around center: Coordinate, radius: Double) async throws -> [Place] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: center.lat, longitude: center.lon),
            latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        nonisolated(unsafe) let search = MKLocalSearch(request: request)
        do {
            return try await withTaskCancellationHandler {
                try await search.start().mapItems.map(Place.init)
            } onCancel: {
                Task { @MainActor in search.cancel() }
            }
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        }
    }

    private func located(_ result: Result<CLLocation, any Error>) {
        locating?.resume(with: result)
        locating = nil
    }

    // Core Location calls these on the thread of the manager, which is the main one.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        MainActor.assumeIsolated {
            asking?.resume()
            asking = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        MainActor.assumeIsolated { located(.success(last)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        MainActor.assumeIsolated { located(.failure(error)) }
    }
}

extension Place {
    fileprivate init(_ item: MKMapItem) {
        let mark = item.placemark
        self.init(
            name: item.name ?? "",
            category: item.pointOfInterestCategory.map {
                $0.rawValue.replacingOccurrences(of: "MKPOICategory", with: "")
            },
            address: mark.title,
            coordinate: Coordinate(lat: mark.coordinate.latitude, lon: mark.coordinate.longitude),
            phone: item.phoneNumber, url: item.url?.absoluteString)
    }
}
