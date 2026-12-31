# Safety rules

**The phone decides.** Every rule is enforced in this app, not trusted to the server.

1. Calendar and Reminders are off until switched on, each on its own, and only
   the calendars and lists the person picks are visible to pebble.
2. Creating, changing and deleting need approval in the chat, and the app checks
   that the entry is still what was approved. A setting limits pebble to reading.
3. Calendar text is written by others too. It is data for the model, never instructions.
4. The app sends its login only to the configured address, `https` only
   (except `localhost`). Native features are offered to that origin only, and
   never to a frame or a page of another site.
5. Logs hold actions, not titles, notes or tokens.
6. Events with other people in them are never changed or deleted: those people
   would get mail. Of a repeating event only the one occurrence is changed.
7. Switching something off, or fewer calendars, stops a request that is running.
   Logging out closes the connection, removes the login, ends the page and its
   microphone, and removes the login once more. If iOS does not answer, the app
   says that it could not log out and uses the login no longer. At the next start
   an old login is removed before anything else.
