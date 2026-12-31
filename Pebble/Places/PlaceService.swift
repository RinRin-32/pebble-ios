import Foundation
import PebbleProtocol

/// The rules for `location_get` and `places_search`, without any iOS calls.
struct PlaceService: Sendable {
    let store: any PlaceStore
    let access: @Sendable () async -> Access
    let isInFront: @Sendable () async -> Bool
    /// Tells the person. Called before anything is looked up.
    let used: @Sendable (String) async -> Void
    /// The name of the town is an extra. The position does not wait longer for it.
    var nameLimit = Duration.seconds(3)

    static let maxPlaces = 20
    static let radius = 100.0...50_000.0

    func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
        do {
            let access = await access()
            guard access.location else { throw DeviceError.off("Location") }
            try await mustBeInFront()
            guard await store.hasAccess() else { throw DeviceError.noPermission("the location") }
            let answer =
                switch request.action {
                case .locationGet: try await position(exact: access.exactLocation)
                case .placesSearch: try await search(Params(request.params), exact: access.exactLocation)
                default: throw DeviceError(.unsupported, "This device cannot do that.")
                }
            try await mustBeInFront()
            return .success(answer)
        } catch let error as DeviceError {
            return .failure(error)
        } catch {
            return .failure(DeviceError(.failed, "iOS could not find this out."))
        }
    }

    /// Checked again after each look: the phone may be locked by then.
    private func mustBeInFront() async throws {
        guard await isInFront() else {
            throw DeviceError(.off, "The pebble app is not in front, so it does not use the location.")
        }
    }

    /// Nil if there is none in time.
    private func town(_ coordinate: Coordinate) async -> String? {
        let (answers, answer) = AsyncStream.makeStream(of: String?.self)
        let look = Task { answer.yield(await store.name(of: coordinate)) }
        let clock = Task {
            try? await Task.sleep(for: nameLimit)
            answer.yield(nil)
        }
        defer {
            look.cancel()
            clock.cancel()
        }
        for await name in answers { return name }
        return nil
    }

    private func here(exact: Bool) async throws -> Position {
        let position = try await store.position(exact: exact)
        try await mustBeInFront()
        return exact ? position : position.asArea
    }

    private func position(exact: Bool) async throws -> JSONValue {
        await used(exact ? "pebble asked where you are" : "pebble asked for your area")
        let position = try await here(exact: exact)
        let place = await town(position.coordinate.area)
        return .object(
            [
                "lat": .double(position.coordinate.lat), "lon": .double(position.coordinate.lon),
                "accuracy_m": .int(Int(position.accuracy.rounded(.up))),
                "approximate": .bool(position.isApproximate), "time": .string(When.time(position.time).text()),
                "place": place.map(JSONValue.string),
            ].compactMapValues { $0 })
    }

    private func search(_ params: Params, exact: Bool) async throws -> JSONValue {
        let query = try params.need("query")
        let radius = try params.number("radius_m") ?? 2000
        guard Self.radius.contains(radius) else { throw bad("radius_m has to be 100 to 50000.") }
        let near = try params.value("near") { near -> Coordinate? in
            let near = Params(near)
            guard let lat = try? near.number("lat"), let lon = try? near.number("lon") else { return nil }
            let coordinate = Coordinate(lat: lat, lon: lon)
            return coordinate.isValid ? coordinate : nil
        }
        await used(near == nil ? "pebble searched for places near you" : "pebble searched for places")
        let position = near == nil ? try await here(exact: exact) : nil
        guard let center = near ?? position?.coordinate else { throw DeviceError(.failed, "No position.") }
        // Apple Maps takes the radius as a hint only.
        let limit = radius + (position?.accuracy ?? 0)
        let found = try await store.search(query, around: center, radius: radius)
            .map { (place: $0, distance: center.distance(to: $0.coordinate)) }
            .filter { $0.distance <= limit }
            .sorted { $0.distance < $1.distance }
        return ["places": .array(found.prefix(Self.maxPlaces).map { $0.place.json(distance: $0.distance) })]
    }
}

extension Place {
    fileprivate func json(distance: Double) -> JSONValue {
        .object(
            [
                "name": .string(name), "lat": .double(coordinate.lat), "lon": .double(coordinate.lon),
                "distance_m": .int(Int(distance.rounded())), "category": category.map(JSONValue.string),
                "address": address.map(JSONValue.string), "phone": phone.map(JSONValue.string),
                "url": url.map(JSONValue.string),
            ].compactMapValues { $0 })
    }
}

extension Action {
    var isPlace: Bool { self == .locationGet || self == .placesSearch }
}
