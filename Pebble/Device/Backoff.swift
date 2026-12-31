/// How long to wait before connecting again: 1, 2, 4 … 60 seconds, with some spread.
struct Backoff {
    private var seconds = 1.0

    mutating func next(spread: Double = .random(in: 0.8...1.2)) -> Duration {
        defer { seconds = min(seconds * 2, 60) }
        return .seconds(seconds * spread)
    }

    mutating func reset() { seconds = 1 }
}
