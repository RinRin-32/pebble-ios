import Foundation
import PebbleProtocol
import Testing

@testable import Pebble

private actor FakePlaces: PlaceStore {
    var access = true
    private(set) var looked = 0
    private(set) var center: Coordinate?
    private(set) var named: Coordinate?
    private var isStuck = false
    private var meanwhile: (step: Int, work: @Sendable () -> Void)?
    static let here = Coordinate(lat: 48.8584, lon: 2.2945)

    func set(access: Bool) { self.access = access }
    func hasAccess() -> Bool { access }
    /// The town's name never comes.
    func getStuck() { isStuck = true }
    /// Runs while the position (1), then the name or the places (2) are looked up.
    func at(_ step: Int, _ work: @escaping @Sendable () -> Void) { meanwhile = (step, work) }
    private func reached(_ step: Int) { if step == meanwhile?.step { meanwhile?.work() } }

    func position(exact: Bool) -> Position {
        looked += 1
        reached(1)
        // Exact on purpose, whatever was asked: the service has to make it rough.
        return Position(coordinate: Self.here, accuracy: 4.2, time: Date(timeIntervalSince1970: 1_800_000_000))
    }
    func name(of coordinate: Coordinate) async -> String? {
        named = coordinate
        reached(2)
        if isStuck { try? await Task.sleep(for: .seconds(3600)) }
        return "Paris"
    }
    func search(_ query: String, around center: Coordinate, radius: Double) -> [Place] {
        self.center = center
        reached(2)
        return [("Far", 0.5), ("Second", 0.005), ("First", 0.001)].map { name, away in
            Place(name: name, coordinate: Coordinate(lat: center.lat + away, lon: center.lon))
        }
    }
}

private final class Front: @unchecked Sendable { var isIn = true }

@Suite struct PlaceServiceTests {
    private let store = FakePlaces()

    private func run(
        _ action: Action, _ params: JSONValue = [:], access: Access = Access(location: true, exactLocation: true),
        inFront: Bool = true, nameLimit: Duration = .seconds(3600),
        used: @escaping @Sendable (String) async -> Void = { _ in }
    ) async -> Result<JSONValue, DeviceError> {
        await PlaceService(
            store: store, access: { access }, isInFront: { inFront }, used: used, nameLimit: nameLimit
        ).handle(
            DeviceRequest(
                id: "1", session: ChatSession(id: "c", title: ""), action: action, params: params,
                deadline: .now + .seconds(5)))
    }

    private func code(_ result: Result<JSONValue, DeviceError>) -> ErrorCode? {
        if case .failure(let error) = result { error.code } else { nil }
    }

    @Test(arguments: [Action.locationGet, .placesSearch]) func locationIsOffAtFirst(action: Action) async {
        let others = Access(calendar: true, reminders: true, changes: true)
        #expect(code(await run(action, ["query": "x"], access: others)) == .off)
        await store.set(access: false)
        #expect(code(await run(action, ["query": "x"])) == .permission)
        #expect(await store.looked == 0)
    }

    @Test(arguments: [Action.locationGet, .placesSearch]) func notInTheBackground(action: Action) async {
        #expect(code(await run(action, ["query": "x"], inFront: false)) == .off)
        #expect(await store.looked == 0)
    }

    /// Locked, or another app opened, while iOS looks.
    @Test(arguments: [Action.locationGet, .placesSearch], [1, 2]) func leftMeanwhile(action: Action, step: Int) async {
        let front = Front()
        await store.at(step) { front.isIn = false }
        let service = PlaceService(
            store: store, access: { Access(location: true, exactLocation: true) }, isInFront: { front.isIn },
            used: { _ in })
        let request = DeviceRequest(
            id: "1", session: ChatSession(id: "c", title: ""), action: action, params: ["query": "x"],
            deadline: .now + .seconds(5))
        #expect(code(await service.handle(request)) == .off)
        // Then Apple is not asked any more either.
        let asked = await (store.named, store.center)
        #expect((asked.0 == nil && asked.1 == nil) == (step == 1))
    }

    @Test func theTownIsFoundByTheArea() async {
        _ = await run(.locationGet)
        #expect(await store.named == FakePlaces.here.area)
    }

    @Test(.timeLimit(.minutes(1))) func aSlowNameDoesNotHoldThePosition() async throws {
        await store.getStuck()
        let found = try await run(.locationGet, nameLimit: .milliseconds(20)).get()
        #expect(found["lat"] == .double(48.8584) && found["place"] == nil)
    }

    @Test func onlyTheAreaUnlessExact() async throws {
        let exact = try await run(.locationGet).get()
        #expect(exact["lat"] == .double(48.8584) && exact["accuracy_m"] == .int(5))
        #expect(exact["approximate"] == .bool(false) && exact["place"] == "Paris")
        let area = try await run(.locationGet, access: Access(location: true)).get()
        #expect(area["lat"] == .double(48.86) && area["lon"] == .double(2.3))
        #expect(area["approximate"] == .bool(true) && area["accuracy_m"] == .int(3000))
        _ = await run(.placesSearch, ["query": "x"], access: Access(location: true))
        #expect(await store.center == FakePlaces.here.area)
    }

    @Test func everyUseIsShown() async {
        let store = store
        await confirmation(expectedCount: 2) { shown in
            for action in [Action.locationGet, .placesSearch] {
                let before = await store.looked
                _ = await run(action, ["query": "x"]) { _ in
                    #expect(await store.looked == before, "shown before it is used")
                    shown()
                }
            }
        }
    }

    @Test func placesAreNearAndSorted() async throws {
        let found = try await run(.placesSearch, ["query": "coffee"]).get()
        guard case .array(let places) = found["places"] else { throw DeviceError.gone }
        #expect(places.map { $0["name"] } == ["First", "Second"])
        #expect(places[0]["distance_m"] == .int(111))
        // Somewhere else: the phone's own position is not needed.
        let looked = await store.looked
        _ = await run(.placesSearch, ["query": "coffee", "near": ["lat": .int(10), "lon": .double(20.5)]])
        #expect(await store.center == Coordinate(lat: 10, lon: 20.5))
        #expect(await store.looked == looked)
    }

    @Test(
        arguments: [
            [:], ["query": ""], ["query": "x", "radius_m": .int(0)], ["query": "x", "radius_m": "1"],
            ["query": "x", "near": ["lat": .int(91), "lon": .int(0)]], ["query": "x", "near": ["lat": .int(1)]],
            ["query": "x", "near": "here"],
        ] as [JSONValue]) func refusesNonsense(params: JSONValue) async
    {
        #expect(code(await run(.placesSearch, params)) == .failed)
        #expect(await store.looked == 0)
    }
}
