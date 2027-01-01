// Runs in pebble's own page when the phone locks. `number` comes from the app: an older
// action of a shortcut does not start voice mode any more. Ends once voice mode is gone.
window.pebbleAppAction = Math.max(window.pebbleAppAction || 0, number);
// "Read aloud" of a message stops with its own button. If its sound is still on the
// way, it stops as soon as it starts.
const stop = (button) => {
  if (button.classList.contains("is-playing")) button.click();
};
for (const button of document.querySelectorAll(".msg-tts-btn")) {
  stop(button);
  if (!button.classList.contains("is-busy")) continue;
  new MutationObserver((_, watch) => {
    stop(button);
    if (!button.classList.contains("is-busy")) watch.disconnect();
  }).observe(button, { attributeFilter: ["class"] });
}
// Its own button closes microphone, camera, sound and connection. The chat stays.
document.querySelector(".voice .voice-end")?.click();
while (document.querySelector(".voice"))
  await new Promise((done) => setTimeout(done, 100));
