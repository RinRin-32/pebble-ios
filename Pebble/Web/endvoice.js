// Runs in pebble's own page when the phone locks. `number` comes from the app: an older
// action of a shortcut does not start voice mode any more. Ends once voice mode is gone.
window.pebbleAppAction = Math.max(window.pebbleAppAction || 0, number);
// Its own button closes microphone, camera, sound and connection. The chat stays.
document.querySelector(".voice .voice-end")?.click();
while (document.querySelector(".voice"))
  await new Promise((done) => setTimeout(done, 100));
