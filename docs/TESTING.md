# Testing

```sh
python3 tools/fake_pebble.py &      # for the UI tests; stop it when done
xcodebuild -project Pebble.xcodeproj -scheme Pebble \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
xcrun swift-format lint --strict --recursive Pebble PebbleShare Shared PebbleTests PebbleUITests
```

- `PebbleTests`: the rules and all decisions, with a fake calendar and web pages
  from memory. No network, no permissions.
- `PebbleUITests`: the app in the simulator against `tools/fake_pebble.py`: first
  run, login, dialogs, windows, files, and the simulator's calendar through the
  device socket. Each test starts by ending all logins.
- CI runs both, the format check and a search for secrets. Warnings are errors.
- When a voice test fails, its log says which kind it is. `STOOD STILL BEFORE THE LOCK`: the
  simulator or WebKit did not answer for 10 s, and the test says nothing about the app.
  `THE APP DID NOT END VOICE`: a fault of the app, also if something stood still.

## Where the safety rules are tested

| Rule in SAFETY.md | Tests |
|---|---|
| 1 off until switched on, only picked lists | `everythingIsOffAtFirst`, `theSettingsHearOfAnAnswer`, `oneSwitchDoesNotOpenTheOther`, `onlyPickedCalendarsAreVisible`, `nothingPickedIsNotAll`, `anUnknownCalendarIsNotAll`, `aLongTextHidesNothing`, `startsClosedAndRemembers`, `anotherServerStartsClosed`, `testANewAddress`, `testCalendar` |
| 2 approved entry, reading only | `changesOnlyWhatWasApproved`, `readingOnlyRefusesEveryChange`, `refusesWhatIsNotOurs`, `notesAndLocationAreCompared`, `aShortenedTextSaysSo`, `theDayOfAReminderIsCompared`, `unknownParamsAreRefused`, `allDayAloneIsNotIgnored`, `alertsOnUpdate`, `theOccurrenceIsFoundByItsStart` |
| 3 calendar text is data | pebble's side; the app passes it on and does not act on it |
| 4 login and features for one address | `refuses`, `knowsItsOrigin`, `onlyItsOwnLoginCookie`, `requestsAreNotRedirected`, `otherSitesCannotUseTheApp`, `pagesCannotSeeTheAppsMessages`, `aNewAddressDoesNotGetTheOldLogin`, `windowsNeedATap`, `testFirstRunAndThePage` (microphone in a frame of another site) |
| 5 logs | `logsHoldNoContent` |
| 6 other people, one occurrence | `refusesWhatIsNotOurs`, `otherPeopleAreSeen`, `eventsWithOthersSaySo`, `anInvitationFromAMomentAgoCounts`, `onlyTheOneOccurrence` |
| 7 location | `locationIsOffAtFirst`, `onlyTheAreaUnlessExact`, `notInTheBackground`, `leftMeanwhile`, `theTownIsFoundByTheArea`, `aSlowNameDoesNotHoldThePosition`, `everyUseIsShown`, `placesAreNearAndSorted`, `testLocation` |
| 8 less access, logging out | `lessAccessIsNoticed`, `lessAccessStopsWhatRuns`, `aSavedChangeIsNotReportedAsStopped`, `whatMayBeSavedIsNeverNotDone`, `aSavedChangeIsAnsweredHoweverLong`, `aFailedChangeLeavesNothingBehind`, `aListMayGoAwayAtAnyMoment`, `nothingIsSavedAfterACancel`, `theLoginIsRemovedAgainAfterThePageEnded`, `withoutAnAnswerNobodyIsLoggedOut`, `aStartWithoutAnAnswerOpensNothing`, `aNewAddressAfterAStuckStart`, `aLogoutAfterAStuckStart`, `ofTwoLogoutsNoneIsDoneWithoutAnAnswer`, `aSecondLogoutIsIgnored`, `aLateAnswerDeletesNoNewLogin`, `closedInTheMiddle`, `aQuestionNeverUsesAnOldLogin`, `stuckAfterTheFirstPassGoesOn`, `aFrozenPageGoesAway`, `testLogoutAndANewLoginSurviveARestart`, `aLogoutIsNoticedAfterANewStart`, `disconnectingEndsItUntilTheNextLogin`, `testCalendar`, `lockingEndsVoiceMode`, `anotherAppDoesNotEndVoiceMode`, `lockingEndsTheMicrophoneWithoutVoiceMode`, `voiceModeThatStaysGoesWithItsPage`, `lockingForgetsVoiceModeThatWaits`, `lockingStopsReadingAloud` |
| 9 Siri and shortcuts | `approvalsAreLeftToTheApp`, `onlyKnownCalls`, `askingNeedsAnUnlockedPhone`, `shortcutsNeedTheirSwitchAndALogin`, `aRunningQuestionStops`, `aLockedPhoneAsksNothing`, `aNewerActionReplacesVoiceMode`, `voiceModeDoesNotStartLate`, `aLostAnswerIsNotAskedTwice` |
| 10 only in front | `connectsOnlyInFront`, `aQuestionFromBehindGetsNothingOfThePhone`, `notInTheBackground` |
| 11 share sheet | `theShareSheetHasTheLoginOnlyWhileItIsOn`, `aStartAfterALogoutClearsTheShareSheet`, `sharedTextIsNeverInTheMessage`, `aNewAddressMeanwhileGetsNothing`, `cancellingSaysThatPebbleMayHaveIt`, `testShareSheet` |

## By hand, on an iPhone

The simulator cannot show these. Install the app with your own team in
`Local.xcconfig`, on a phone that reaches your pebble over Tailscale.

1. **Voice mode**: start it, allow the microphone, talk. The reply comes from the
   loudspeaker and does not interrupt itself. Talk over it: it stops.
2. **Camera** in voice mode, front and back.
3. **Another app and the lock**: during voice mode, go to the Home Screen: the
   conversation should go on; note it if it does not. Then lock the phone, with a
   passcode set: after about 10 seconds the reply stops and the orange dot of the
   microphone is gone. Note how long it took. Unlock: the chat is there, without voice
   mode. Once more with pebble in front, and once locking during a call. Let pebble read
   a message aloud and lock: it stops too. Lock for a minute, then start "Voice mode" with
   the Action button: it stays on.
   Start and end voice mode five times in a row and lock during the sixth: the orange dot
   goes out as before.
4. **A call** during voice mode, answered and declined. Afterwards it hears and
   speaks again.
5. **Photos and files**: attach one from the library, one from the camera, a PDF.
6. **Coming back** after 10 minutes in another app, and after changing from Wi-Fi to
   mobile data: the chat goes on, and "Connection" in the settings says Connected.
7. **Test connection** with Tailscale switched off: the message says so.
8. **Invitation**: ask pebble to delete an event with other people in it. The app refuses.
9. **Repeating event**: in a test calendar, change one occurrence of a real one and
   delete another. The others stay.
10. **Places**: with Location on, ask for a café nearby. A note at the bottom says that
    pebble searched. The automatic tests do not ask Apple Maps, because that needs the
    network. A link to `maps.apple.com` in the answer opens Maps with the way there.
11. **Siri**: switch on "Let Siri and Shortcuts use pebble", say "Ask pebble" and a short question: the
    answer is spoken. Ask something long, or something that needs an approval: pebble
    opens with that chat. With the phone locked, all three
    shortcuts want it to be unlocked first, also when an Apple Watch is unlocked. With
    pebble closed, ask what is in your calendar: Siri offers to open pebble.
12. **Action button, Spotlight, Shortcuts**: "New chat" and "Voice mode", with the app
    closed and with it open.
13. **Share sheet**: share a page from Safari, a photo, a PDF and selected text. Each
    makes one new chat with it. The photo should be one taken by the iPhone (HEIC). Also one
    very large JPEG and ten photos at once. Log out and share again: it says to log in first.
14. **Feels like an app**: tap twice, pinch, tap the message field: nothing zooms. Text in a
    message can still be selected and copied.
