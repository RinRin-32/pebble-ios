# Safety rules

**The phone decides.** Every rule is enforced in this app, not trusted to the server.

1. Calendar and Reminders are off until switched on, each on its own, and only
   the calendars and lists the person picks are visible to pebble.
2. Creating, changing and deleting need approval in the chat, and the app checks
   that the entry is still what was approved. A setting limits pebble to reading.
3. Calendar text is written by others too, and so are the names, addresses and
   links of places. It is data for the model, never instructions.
4. The app sends its login only to the configured address, `https` only
   (except `localhost`). Native features are offered to that origin only, and
   never to a frame or a page of another site. iOS checks pages for fraud only
   while signing in on another site. pebble's own pages, and frames of other sites
   in them, are not checked: the page would stand still until the check answers.
5. Logs hold actions, not titles, notes or tokens.
6. Events with other people in them are never changed or deleted: those people
   would get mail. Of a repeating event only the one occurrence is changed.
   An event without guests in a calendar shared with others, such as a family
   calendar, can be changed, always after asking. The others see it.
7. The location is off until switched on, used only while the app is in front,
   and only the area is given unless "Exact position" is on. The app shows every use;
   while a sheet covers the page, the note is behind it. What pebble learns stays
   in the chat, for everyone who can read it. Apple is asked for places, and with
   only the area for the name of the town.
8. Switching something off, or fewer calendars, stops a request that is running.
   A change that may be saved is never reported as not done, also when iOS does
   not say.
   Logging out closes the connection, removes the login, ends the page and its
   microphone, and removes the login once more. If iOS does not answer, the app
   says that it could not log out and uses the login no longer. At the next start
   an old login is removed before anything else.
   Once the app knows that the phone is locked, nothing is recorded or spoken: it ends
   voice mode (microphone, camera, sound and connection), dictation and "Read aloud".
   None of them starts again after unlocking, and the chat stays. If the page gives no
   answer for 2 seconds while it records, the app opens the chat again in a new page, and
   text that was typed but not sent is lost. The microphone of such a frozen page ends
   only when WebKit ends the page's process. Measured in the simulator: 2 seconds after the
   app knows of the lock on iOS 26.4, 3 on iOS 27.3; later if the app's main queue stands
   still and holds the page. **Older versions of iOS 27 have WebKit's bug 325090: on 27.2 the
   microphone went on for as long as the page hung.** The app has found no way to end it
   sooner there; iOS 27.3 has the fix.
   Going to another app ends nothing. iOS does not tell of the lock itself, only that the
   phone's data gets closed: about 10 seconds later, or later still if the passcode is not
   asked for at once. Until then all of it goes on, also through a short lock. Without a
   passcode iOS never says it, and all of it goes on while the phone is locked.
9. Siri and shortcuts are off until switched on. They work only with the phone
   itself unlocked, and never answer an approval: a chat that needs one opens in the
   app. A question ends when the phone locks, on a logout, with a new address and
   when they are switched off.
10. Calendar, reminders and location are given only while the app is open and in
    front. A change that is being saved is finished. For a question of Siri the app
    connects also from behind, so that pebble can ask, but refuses everything: Siri
    says what pebble needs and offers to open the app.
11. The share sheet gets the login through the keychain of this device, only while
    it is switched on. Logging out, another address or the switch removes it. It can
    only start a new chat, after a tap on "Send", at the address it shows. pebble takes the
    first message as the person's own words, so shared text goes as a file. Only what the
    person typed and the addresses of pages are in the message.
