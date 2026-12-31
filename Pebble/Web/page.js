// Runs in the app's own script world on pebble's pages, where the page's
// scripts cannot reach it. It adds "App settings" to pebble's settings page
// (settings_frame.js), and tells the app when that page can be reached and which
// theme was picked. Without such a page the app shows a button of its own.
(() => {
  const app = window.webkit.messageHandlers.pebbleApp;
  const SVG = "http://www.w3.org/2000/svg";
  let last = "";
  let list = null;

  function addButton() {
    if (list.querySelector("#pebble-app-settings")) return;
    const button = document.createElement("button");
    button.id = "pebble-app-settings";
    button.type = "button";
    button.className = "set-nav";
    const icon = document.createElementNS(SVG, "svg");
    icon.setAttribute("viewBox", "0 0 24 24");
    icon.setAttribute("aria-hidden", "true");
    const path = document.createElementNS(SVG, "path");
    path.setAttribute("d", "M8 3h8v18H8zM11 18h2");
    icon.append(path);
    const label = document.createElement("span");
    label.className = "set-nav-label";
    label.textContent = "App settings";
    button.append(icon, label);
    button.addEventListener("click", () => app.postMessage({ settings: true }));
    // With the person's own pages, which come first.
    (list.querySelector(".set-box") || list).append(button);
  }

  function findList() {
    const found = document.querySelector("dialog.settings .set-side");
    if (found === list) return;
    list = found;
    if (!list) return;
    addButton();
    // pebble makes the list anew each time it shows a page.
    new MutationObserver(addButton).observe(list, { childList: true });
  }

  function report() {
    findList();
    const login = document.getElementById("login-overlay");
    const message = {
      menu: !!list && (!login || login.style.display === "none"),
      // Only a theme the person picked: without one, pebble follows iOS.
      theme:
        localStorage.getItem("turnstone_interface.theme") ||
        localStorage.getItem("turnstone-theme") ||
        "",
    };
    const text = JSON.stringify(message);
    if (text === last) return;
    last = text;
    app.postMessage(message);
  }

  function watch() {
    report();
    const observer = new MutationObserver(report);
    observer.observe(document.documentElement, {
      attributeFilter: ["data-theme"],
    });
    // Only direct children: a chat being written must not wake this.
    observer.observe(document.body, { childList: true });
    const login = document.getElementById("login-overlay");
    if (login) observer.observe(login, { attributeFilter: ["style"] });
  }

  if (document.readyState === "complete") watch();
  else window.addEventListener("load", watch);
})();
