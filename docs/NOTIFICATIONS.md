# What notifications would need

Not built. iOS stops the app soon after it leaves the screen, so only Apple's
push service can say "pebble needs your approval" or "the answer is ready".

- **Apple**: a paid Developer Program membership, the Push Notifications
  capability for the app's id, and a push key (`.p8`). A free account cannot do it.
- **App**: ask for permission, get the device token at each start and give it to
  pebble (a new message in the protocol), open the right chat on a tap.
- **pebble**: store tokens per user and device, forget them on logout and when
  Apple reports them gone, keep the key as a secret, and send over HTTP/2 to
  Apple when a chat waits for approval or finishes while no app is connected.
- **Whose key**: the key belongs to whoever signs the app. A person who builds the
  app uses their own. An app handed out to others would need a relay run by its
  publisher, which ends "nothing goes through anyone else's server".
- **Privacy**: Apple sees when a notification is sent and what it says. Send only
  "pebble needs you" and a chat id, and let the app fetch the rest.
- **No approving from the notification**: approvals stay in the chat.

Without a paid account: local notifications work, but only while the app still
runs, which is a few seconds after leaving it, or during voice mode.
