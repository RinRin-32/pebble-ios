// Runs in pebble's own page, when a shortcut opens the app. `action`, `id` and
// `node` come from the app. True once it is done.
const until = async (test, seconds) => {
  for (let i = 0; i < seconds * 5; i++) {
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
if (!(await until(ready, 60))) return false;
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
if (!(await until(button, 10))) return false;
button().click();
return true;
