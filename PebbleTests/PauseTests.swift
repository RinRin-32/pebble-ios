import Foundation
import Testing

@testable import Pebble

/// On iOS 27 a Swift sleep perhaps does not always come back, and nothing in the app may hang on one.
@Test func theAppHasNoSwiftSleeps() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var found: [String] = []
    for folder in ["Pebble", "PebbleShare", "Shared"] {
        let files = try #require(
            FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            found += lines.filter { $0.contains("Task.sleep(") }.map {
                "\(file.lastPathComponent): \($0.trimmingCharacters(in: .whitespaces))"
            }
        }
    }
    #expect(found == [])
}

@Test(.timeLimit(.minutes(1))) func aPauseTakesItsTime() async throws {
    let start = ContinuousClock.now
    try await pause(for: .milliseconds(50))
    #expect(.now - start >= .milliseconds(50))
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aCancelledPauseEndsAtOnce(hasBegun: Bool) async throws {
    let start = ContinuousClock.now
    let waits = Task { try await pause(for: .seconds(3600)) }
    if hasBegun { try await pause() }
    waits.cancel()
    await #expect(throws: CancellationError.self) { try await waits.value }
    #expect(.now - start < .seconds(10))
}
