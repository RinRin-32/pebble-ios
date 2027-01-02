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
- **What has to pass in CI:** on iOS 26 (`test-ios-26`) every test. On iOS 27 (`test`) the build and the
  logic tests in Swift Testing. The classes `CookieListenerTests`, `LoginWatchTests` and `VoiceTests` and
  the app tests run there too, but are only reported, in the summary of the job. A new class has to pass.
  A crash of the app is red there too, in every test, and so is a run that broke down: no result, fewer tests than there are, or red without a failed test.
  A crash is: the app is gone when a test fails, or the Mac has a crash report of it. `Failed to terminate` alone is none: there
  XCTest ended the app itself and heard of it too late.
  Why: on GitHub's iOS 27 simulator no page answered for minutes, in the whole app, and then it went on
  by itself. On iOS 26 that did not happen, neither there nor on a Mac at a desk. Read the report each time all the
  same: it may be a fault of the app. When iOS 27 has been green for some weeks, every test has to pass
  there again.
- When a voice test fails, its log says which kind it is. `STOOD STILL BEFORE THE LOCK`: the
  simulator or WebKit did not answer for 10 s, and the test says nothing about the app.
  `THE APP DID NOT END VOICE`: a fault of the app, also if something stood still.
- `Waited for <…>` names the step a voice test was at. `NO ANSWER to <…>` is a question WebKit did not
  answer within 5 s. The test then asks again until its own limit. `SWIFT SLEEP MISSING` counts
  sleeps that did not come back; the tests do not wait for them.
- The iOS 27 job loads the simulator of iOS 27.3. If that fails, it goes on with what GitHub's Mac has and
  says so in the summary. On iOS 27.2 `testZFrozenPageGoesWithItsMicrophone` and
  `testZFrozenPageIsLetGoWhileTheQueueIsHeld` then fail: WebKit's bug 325090, see rule 8 in SAFETY.md.
- A standstill seen in iOS 27's log: no web process started for 2 min 42 s, until iOS's Screen Time service answered, which
  every new web view asks. The two tests of a frozen page run last (`testZ…`), to see whether they have a part in it.
- The voice tests are XCTest and not `async`: they turn the main run loop themselves. In CI on iOS 27
  `async` ones stood still, also after the page had answered. `RESUMED BUT NOT RUN` says that the
  answer came and Swift did not run the waiting task again; `NEITHER ANSWER NOR TIMER` that nothing came.
- Before the first test that needs WebKit, `WebKitStart` waits once (`BeforeAllTests`), up to 90 s, until a
  page is there and WebKit takes a cookie, tells of it and deletes it. The app has no part in that. On
  GitHub's busy Mac this took 50 s. It is no test itself: `WebKit is up after …` says how long it took,
  and after `WEBKIT DID NOT START` the tests go on, with the same limits as without it.
- After a page on the screen made a sound, WebKit tells of no changed cookie until the app starts again
  (iOS 26.4, also without our app). The app in front therefore looks for the login itself, every 5 s.
  `CookieListenerTests` needs WebKit's notices, so it runs before every test with sound, by its name.
  `OUR PAGE WAS NOT TOLD IN TIME`: a fault of the app. `WEBKIT TOLD NOBODY`: a second listener heard
  nothing either. Both are red.
- `-parallel-testing-enabled NO` also keeps the logic tests one after another, across suites.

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
| 8 less access, logging out | `lessAccessIsNoticed`, `lessAccessStopsWhatRuns`, `aSavedChangeIsNotReportedAsStopped`, `whatMayBeSavedIsNeverNotDone`, `aSavedChangeIsAnsweredHoweverLong`, `aFailedChangeLeavesNothingBehind`, `aListMayGoAwayAtAnyMoment`, `nothingIsSavedAfterACancel`, `theLoginIsRemovedAgainAfterThePageEnded`, `withoutAnAnswerNobodyIsLoggedOut`, `aStartWithoutAnAnswerOpensNothing`, `aNewAddressAfterAStuckStart`, `aLogoutAfterAStuckStart`, `ofTwoLogoutsNoneIsDoneWithoutAnAnswer`, `leavingClosesEverythingAtOnce`, `theRemovalIsNotedAtOnce`, `aLogoutDuringAStuckStartStaysNoted`, `testLoggingOutTurnsTheMicrophoneOffAtOnce`, `aSecondLogoutIsIgnored`, `aLateAnswerDeletesNoNewLogin`, `closedInTheMiddle`, `aQuestionNeverUsesAnOldLogin`, `stuckAfterTheFirstPassGoesOn`, `aFrozenPageGoesAway`, `testALogoutAfterASoundIsNoticed`, `testTheAppLooksForTheLoginItself`, `testAChangeSeenWhileAskingIsTold`, `testALoginAfterNoneIsToldToWhoAsks`, `testALostAnswerDoesNotEndTheLooking`, `testLogoutAndANewLoginSurviveARestart`, `aLogoutIsNoticedAfterANewStart`, `disconnectingEndsItUntilTheNextLogin`, `testCalendar`, `testLockingEndsVoiceMode`, `testTheMicrophoneGoesOffWhileTheMainQueueStands`, `testZFrozenPageGoesWithItsMicrophone`, `testZFrozenPageIsLetGoWhileTheQueueIsHeld`, `testWithoutVoiceTheAppStopsLooking`, `testWhatStartsBehindTheLockGoesOff`, `testSoundAtTheLastLookIsSeen`, `testSoundBesideAPausedOneIsSeen`, `testWhatStartsBehindWhileUnlockedIsWatched`, `withoutAnAnswerThereIsNoLogin`, `aLateAnswerIsNotUsedAfterLeaving`, `aLogoutAfterAnUnansweredReadingIsNoticedOnce`, `aSlowAnswerIsNoLogout`, `aLogoutAfterALateLoginCounts`, `lookingGoesOnWhileOneAnswerIsMissing`, `lookingDoesNotPileUpQuestions`, `testAnotherAppDoesNotEndVoiceMode`, `testLockingEndsTheMicrophoneWithoutVoiceMode`, `testVoiceModeThatStaysGoesWithItsPage`, `testLockingForgetsVoiceModeThatWaits`, `testLockingStopsReadingAloud` |
| 9 Siri and shortcuts | `approvalsAreLeftToTheApp`, `onlyKnownCalls`, `askingNeedsAnUnlockedPhone`, `shortcutsNeedTheirSwitchAndALogin`, `aRunningQuestionStops`, `aLockedPhoneAsksNothing`, `aNewerActionReplacesVoiceMode`, `voiceModeDoesNotStartLate`, `aLostAnswerIsNotAskedTwice` |
| 10 only in front | `connectsOnlyInFront`, `aQuestionFromBehindGetsNothingOfThePhone`, `notInTheBackground` |
| 11 share sheet | `theShareSheetHasTheLoginOnlyWhileItIsOn`, `aStartAfterALogoutClearsTheShareSheet`, `aLateNoLoginClearsTheShareSheet`, `theShareSheetLosesTheLoginAtOnce`, `sharedTextIsNeverInTheMessage`, `aNewAddressMeanwhileGetsNothing`, `cancellingSaysThatPebbleMayHaveIt`, `testShareSheet` |

## By hand, on an iPhone

The simulator cannot show these. Install the app with your own team in
`Local.xcconfig`, on a phone that reaches your pebble over Tailscale.

1. **Voice mode**: start it, allow the microphone, talk. The reply comes from the
   loudspeaker and does not interrupt itself. Talk over it: it stops.
2. **Camera** in voice mode, front and back.
3. **Another app and the lock**. Write down the iOS version: it should be iOS 27, where
   the simulator sometimes stood still.
   - During voice mode, go to the Home Screen: the conversation should go on; note it if it
     does not. Then lock the phone, with a passcode set. Note how long it takes until the
     reply stops and the orange dot of the microphone is gone. Unlock: the chat is there,
     without voice mode. Once more with pebble in front.
   - Start and end voice mode five times. Start it a sixth time, wait until it answers, then
     lock: within about 15 seconds the orange dot is gone and the voice silent. Do all of
     this three times.
   - Start voice mode, take a call, lock, and let the other side hang up while the phone is
     still locked. Wait 15 seconds: no orange dot and no voice, also after unlocking.
   - Let pebble read a message aloud and lock: it stops too.
   - Lock for a minute, then start "Voice mode" with the Action button: it stays on.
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
