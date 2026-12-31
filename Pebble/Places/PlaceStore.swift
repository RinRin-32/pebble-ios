import Foundation

struct Coordinate: Equatable, Sendable {
    var lat: Double
    var lon: Double

    var isValid: Bool { (-90...90).contains(lat) && (-180...180).contains(lon) }

    /// In metres, on a round earth: good to about half a percent.
    func distance(to other: Coordinate) -> Double {
        let (a, b) = (lat * .pi / 180, other.lat * .pi / 180)
        let (dLat, dLon) = (b - a, (other.lon - lon) * .pi / 180)
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a) * cos(b) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371_000 * asin(min(1, sqrt(h)))
    }

    /// Only the area: a grid of 0.02 degrees, about 2 km.
    var area: Coordinate { Coordinate(lat: (lat * 50).rounded() / 50, lon: (lon * 50).rounded() / 50) }
}

struct Position: Equatable, Sendable {
    var coordinate: Coordinate
    /// Metres around `coordinate` in which the phone is.
    var accuracy: Double
    var time: Date
    /// iOS gave only an approximate position.
    var isApproximate = false

    static let areaAccuracy = 3000.0

    /// What pebble may learn when the person did not choose "Exact position".
    var asArea: Position {
        Position(
            coordinate: coordinate.area, accuracy: max(accuracy, Self.areaAccuracy), time: time, isApproximate: true)
    }
}

struct Place: Equatable, Sendable {
    var name: String
    var category: String?
    var address: String?
    var coordinate: Coordinate
    var phone: String?
    var url: String?
}

/// Where the phone is and what is around it. `PlaceService` holds the rules.
protocol PlaceStore: Sendable {
    func hasAccess() async -> Bool
    func position(exact: Bool) async throws -> Position
    /// The town or district.
    func name(of coordinate: Coordinate) async -> String?
    func search(_ query: String, around center: Coordinate, radius: Double) async throws -> [Place]
}
