# pebble for iOS

An iPhone app for [pebble](https://github.com/RinRin-32/pebble): your own pebble
server in an app, with the parts of iOS a web page cannot reach, starting with
Calendar and Reminders.

**Early work.** Tested in the simulator, not yet on a phone.

- pebble's own web UI with its login, dialogs, files, microphone and camera.
- Settings: the address with a connection test, Calendar and Reminders (each off
  until you switch it on, and only the lists you pick), changes on or off, log out.
  You find them as "App settings" in the list of pebble's settings, or by holding the
  app's icon.
- Location, off at first: places near you with Apple Maps. Only the area, unless you
  switch on "Exact position", and only while the app is in front.
- Siri, Shortcuts, Spotlight and the Action button, off at first: "Ask pebble", "New
  chat" and "Voice mode". Approvals stay in pebble itself.
- Share sheet, off at first: send a page, text, pictures, PDFs and text files to a new
  chat from other apps.
- pebble reaches your calendar, reminders and location only while the app is open
  and in front.

## Build

Xcode 27.3, iOS 17 or newer. For a phone, put your team in `Local.xcconfig`
(ignored by git):

```
DEVELOPMENT_TEAM = YOUR_TEAM_ID
```

Then open `Pebble.xcodeproj` and run. New files in the folders are picked up by
themselves. More: [tests](docs/TESTING.md), [speed](docs/RESPONSIVENESS.md),
[notifications](docs/NOTIFICATIONS.md), [safety](docs/SAFETY.md).

## Address

You enter the address of your pebble in Settings. Nothing goes through anyone
else's server. See also [pebble for macOS](https://github.com/RinRin-32/pebble-macos),
which holds the shared [protocol](https://github.com/RinRin-32/pebble-macos/blob/main/docs/PROTOCOL.md).

Licensed under [Apache-2.0](LICENSE).
