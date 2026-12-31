# Working on pebble-ios

- Read `docs/SAFETY.md` and the shared protocol in pebble-macos first. A protocol
  change belongs there and needs pebble's side too: say so, don't just do it.
- The chat UI is pebble's web UI. Do not rebuild it natively.
- SwiftUI, iOS 17 or newer, Swift 6 concurrency, no warnings. Keep decision logic
  free of iOS calls so it can be tested.
- This repo is public: no names, addresses, hostnames, team ids or tokens in it.
- Work on a branch and open a pull request. Merging is up to the person.
