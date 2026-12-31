# What makes pebble feel slow in the app

Measured on 2026-12-31 in the iPhone 17 Pro simulator (iOS 26.4) against a local
pebble 1.8.0a2, with 40 ms of round trip added, plain HTTP/1.1 and a debug build.
A real phone, real distance and HTTP/2 will give other numbers; the order of
things should stay. One run each, so read them as sizes, not exact values.

| | Measured |
|---|---|
| Page usable after the page starts loading | about 0.7 s |
| The same at a start of the app, because the page loads **twice** | about 1.9 s |
| Fetched again at each start | all 65 files, 2.4 MB |
| A chat's event stream after coming back | open after 50 ms, first event after 60 ms |
| The session list's stream when its connection was cut | about 1.1 s after the cut |
| The same when the connection died silently | not noticed within the 12 s measured |

**No native socket for the chat**: the chat's stream is back within one or two
round trips. The time is lost at the start.

## What pebble's web UI would have to change

1. **The page reloads itself at every start.** The check "the UI did not start"
   in `console/static/index.html` looks for `window.TS_SHELL` at `load`. In
   WebKit the shell was not up yet at that moment, in each load measured. So the page
   fetches every file again without the cache and reloads. It is limited to once
   a minute per browser session, and each start of the app is a new session.
   Checking a few seconds later, or on a script error, saves more than half of
   the start time and 2.4 MB. This is the one that matters, and probably affects
   Safari and the pinned web app too.
2. **Every file is asked for at every start** (`Cache-Control: no-cache`), which
   costs a round trip per file. Files named in `index.html` carry a version
   (`?v=…`), so `max-age=31536000, immutable` is safe for those. Scripts imported
   by other scripts have none and have to stay as they are, or get one first.
3. **The session list does not notice a dead connection** (`connectSSE` in
   `console/static/app.js`). Chats close their stream when hidden and open it
   when shown; the list should do the same.
4. **The login lasts 24 hours** and is renewed only while pebble is open. After a
   day without the app the person has to log in again.
5. **Voice mode after a call**: it resumes its audio only on `visibilitychange`.
   A call that does not hide the page leaves it silent. The app sends that event
   itself when a call ends; listening to the audio context's `statechange` for
   `interrupted` would also help browsers.
