// Runs in every window of the app, in the app's own script world. The same page can
// still be enlarged in Safari.
(() => {
  // No zoom by a double tap or two fingers, nor when a small text field gets the focus.
  // Pages without this line are not made for phones and stay as they are.
  const viewport = document.querySelector('meta[name="viewport"]');
  if (viewport) {
    const rest = viewport.content
      .split(/[,;]/)
      .filter((part) => !/^\s*(minimum-scale|maximum-scale|user-scalable)\s*=/i.test(part));
    viewport.content = [...rest, "minimum-scale=1", "maximum-scale=1", "user-scalable=no"].join(",");
  }

  // Text can still be selected, except on what is there to be tapped.
  const style = new CSSStyleSheet();
  style.replaceSync(`
    html { -webkit-tap-highlight-color: transparent }
    button, summary, [role="button"], [role="tab"] { -webkit-user-select: none }
  `);
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, style];
})();
