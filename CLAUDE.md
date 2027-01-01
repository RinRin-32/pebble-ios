# Working on pebble-ios

- Read `docs/SAFETY.md` and the shared protocol in pebble-macos first. A protocol
  change belongs there and needs pebble's side too: say so, don't just do it.
- The chat UI is pebble's web UI. Do not rebuild it natively.
- SwiftUI, iOS 17 or newer, Swift 6 concurrency, no warnings. Keep decision logic
  free of iOS calls so it can be tested.
- This repo is public: no names, addresses, hostnames, team ids or tokens in it.
- If you have the tools of pebble's knowledge vault: before you start, look there with
  `kb_search` (repo `pebble-ios`) and `kb_read`. After a merged change, correct the
  notes with `kb_write`: no secrets, open weaknesses or private data.
- Work on a branch and open a pull request. Merging is up to the person.
