// Runs in pebble's own page, when a shortcut opens the app. `action`, `id` and
// `node` come from the app. True once it is done. It ends without doing anything
// after `milliseconds`, or when an action with a higher `number` has come.
const deadline = Date.now() + milliseconds;
if (window.pebbleAppAction > number) return false;
window.pebbleAppAction = number;
const wanted = () =>
  window.pebbleAppAction === number && Date.now() < deadline;
const until = async (test) => {
  while (wanted()) {
    if (test()) return true;
    await new Promise((done) => setTimeout(done, 200));
  }
  return false;
};
const ready = () => {
  const login = document.getElementById("login-overlay");
  return (
    window.TS_SHELL &&
    window.TS_APP &&
    (!login || login.style.display === "none")
  );
};
if (!(await until(ready))) return false;
if (action === "open") {
  window.TS_SHELL.panes.openPane("interactive", id, { nodeId: node });
  return true;
}
window.TS_APP.newChat();
if (action !== "voice") return true;
// Hidden until pebble knows that a model for voice mode is there.
const button = () =>
  document.querySelector(
    "#home-coord-composer-mount .composer-voice-btn:not([hidden])",
  );
const shown = Date.now();
await until(() => button() || !ready() || Date.now() - shown > 10000);
// Not after a logout, and not when it has become too late meanwhile.
if (!wanted() || !ready() || !button()) return false;
button().click();
return true;
