// Runs in the app's own script world on pebble's pages, where the page's
// scripts cannot reach it. It adds "App settings" to pebble's settings menu,
// and tells the app when that menu can be reached and which theme was picked.
(() => {
  const app = window.webkit.messageHandlers.pebbleApp;
  let last = "";

  function addButton(menu) {
    if (document.getElementById("pebble-app-settings")) return;
    const button = document.createElement("button");
    button.id = "pebble-app-settings";
    button.type = "button";
    button.className = "rail-settings";
    button.textContent = "App settings";
    button.style.cssText =
      "width:100%;min-height:44px;padding:8px 16px;border:0;background:none;" +
      "color:inherit;font:inherit;text-align:left";
    button.addEventListener("click", () => app.postMessage({ settings: true }));
    menu.append(button);
  }

  function report() {
    const menu = document.querySelector(".rail-scroll");
    if (menu) addButton(menu);
    const login = document.getElementById("login-overlay");
    const message = {
      menu: !!menu && (!login || login.style.display === "none"),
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
