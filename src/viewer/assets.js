/* Ghoztty viewer page: which vendor libraries a pane loads, and when (T3047).
 *
 * The template serves every kind of file pane - markdown, code, a git diff, an
 * image - and the three big libraries are not needed by all of them: an image
 * pane uses none, a diff pane only highlight.js, and only markdown needs
 * markdown-it and DOMPurify. Together they are ~280 KB of script that every
 * pane used to fetch, parse and keep in its renderer's heap.
 *
 * Two loading modes, chosen by the host before this script runs:
 *
 *   - EAGER (the default, and what macOS and GTK get today): every library is
 *     written into the document here, in the order viewer.html used to list
 *     them, so they have all run before diff.js and viewer.js do. Nothing
 *     about such a page changes.
 *   - LAZY (a host that sets `window.__ghozttyLazyAssets = true` at document
 *     creation - win32's injected bridge): nothing is loaded up front, and
 *     `ghozttyNeed(group)` loads a group the first time a render asks for it.
 *
 * The lazy load is SYNCHRONOUS on purpose. Every render entry point
 * (`__viewer.setMarkdown` and friends) is a synchronous call from native, and
 * a caller that reads the DOM straight after it must find the document
 * rendered; an async loader would turn every one of them into a race. A
 * same-origin synchronous fetch of a bundled file costs the same parser stall
 * the `<script src>` tags always cost, only now it is paid by the panes that
 * use the library and by nobody else.
 */
"use strict";

(function () {
  // Group -> files, each in the order it must run. `markdown` needs both the
  // parser and its task-list plugin; the plugin registers against the parser.
  const groups = {
    markdown: ["vendor/markdown-it.min.js", "vendor/markdown-it-task-lists.min.js"],
    highlight: ["vendor/highlight.min.js"],
    sanitize: ["vendor/dompurify.min.js"],
  };
  // The eager order: exactly the order viewer.html listed them in before.
  const eagerOrder = ["markdown", "highlight", "sanitize"];

  const loaded = {};

  function runScript(src, text) {
    const s = document.createElement("script");
    // `sourceURL` keeps a stack trace or a DevTools breakpoint naming the
    // vendored file rather than an anonymous inline script.
    s.text = text + "\n//# sourceURL=" + src;
    (document.head || document.documentElement).appendChild(s);
    s.remove();
  }

  /* Load `group` if it is not loaded yet. True once its libraries have run;
   * false when one could not be fetched - the group then stays unloaded, so a
   * later render tries again rather than inheriting a half-loaded library. */
  function need(group) {
    if (loaded[group]) return true;
    const files = groups[group];
    if (!files) return false;
    for (let i = 0; i < files.length; i++) {
      const xhr = new XMLHttpRequest();
      try {
        xhr.open("GET", files[i], false);
        xhr.send();
      } catch (e) {
        return false;
      }
      if (xhr.status !== 200) return false;
      runScript(files[i], xhr.responseText);
    }
    loaded[group] = true;
    return true;
  }

  window.ghozttyNeed = need;
  window.ghozttyAssetsLoaded = function () {
    return Object.keys(loaded).filter(function (g) { return loaded[g]; }).sort();
  };

  if (window.__ghozttyLazyAssets === true) return;

  // Eager: parser-inserted, so each runs before the next tag in viewer.html.
  for (let g = 0; g < eagerOrder.length; g++) {
    const files = groups[eagerOrder[g]];
    for (let i = 0; i < files.length; i++) {
      document.write('<script src="' + files[i] + '"><\/script>');
    }
    loaded[eagerOrder[g]] = true;
  }
})();
