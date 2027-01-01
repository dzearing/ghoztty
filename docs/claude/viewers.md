# Viewer panes

> Progressive-disclosure doc routed from `/CLAUDE.md`. Load this when working
> on viewer panes (markdown/HTML/text/website rendering, navigation chrome,
> keyboard chords, popups), or git diff panes.

## Viewer Panes

A pane (or a whole window) can render **content** instead of a terminal: a
markdown file, a local **HTML page**, a plain text/code file, a website, or a
**git diff**. Viewers live in the normal split tree — they resize, focus, zoom,
close, and persist like any pane. View-only, no editing.

```bash
ghoztty +new-window --view=README.md                 # viewer window
ghoztty +split --target=dev --name=doc --view=docs/design.md
ghoztty +split --pane=doc --direction=down --view=https://example.com
ghoztty +split --target=dev --name=diff --view=git-status:   # a git diff
ghoztty +close --target=doc
```

- **Markdown** (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mdwn`): GitHub-style
  rendering via bundled markdown-it + highlight.js (offline, zero network) —
  headings, GFM tables, nested/task lists, fenced code with syntax
  highlighting, blockquotes, images (relative paths resolve against the
  file's directory), links. Light/dark follows the window appearance. Body
  text is set in the **system font** and code in the system monospace, so a
  viewer reads as native content rather than a web page. One stack serves both
  platforms: `system-ui` leads it (San Francisco on macOS, Segoe UI on
  Windows), with the `-apple-system`/SF spellings and the `"Segoe UI"` /
  `Consolas` entries behind it as insurance for an engine that does not answer
  `system-ui`. A stack that names only the macOS families falls through to the
  GENERIC family on Windows — Arial, Courier New — next to chrome that is Segoe
  UI, which is what T386 fixed in `selection.js` and `viewer.css`. The same
  hole is still open in `diff.css` and rides the win32 diff pane (T595).
- **Table of contents** (markdown only, and only with two or more headings) —
  one of the two contents of the pane's shared **side panel** (the other is a
  diff's file tree; see Git diff panes). Everything in this bullet is the
  *panel*, and therefore true of both: only the rows differ.
  A native card listing the document's headings, nested by level, with the
  section you are reading highlighted as you scroll. The card reads as a
  macOS sidebar: the selected row is a rounded pill in the system's own
  selection colors — accent-filled with white text while the window is key,
  the neutral unemphasized gray otherwise — and hover is a separate faint
  wash. **Clicking a row pins the selection to it**: the smooth scroll on the
  way there fires a scroll event per frame, and the highlight must not walk
  off the row you asked for. Your next scroll gesture hands the selection
  back to the scroll spy. A pinned "CONTENTS" header sits on Liquid Glass
  (`glassBackdrop()`, macOS 26; an `NSVisualEffectView` before that) with the
  rows scrolling *under* it, and the scroller's track stops below it —
  both from one `safeAreaInset`, not a ZStack.
  In a **wide pane** the card sits in a left gutter and the document column
  reflows beside it; **drag the card's right edge** to resize it (the gutter
  and the document's text column follow in the same layout pass). The width
  is a preference in defaults, shared by every viewer pane.
  In a **narrow pane** (< 720pt) the gutter would crowd the text, so the card
  becomes an overlay: the navigation bar stays pinned open and gains a
  contents button as its first item, which slides the card in and out. The
  switch follows the *pane* width live, so dragging a split divider reflows
  it. The card is the same glass card as the pane banner overlay (shared
  `GlassCardBackground`), opaque so document text never shows through it.
  Panel open/closed state is ephemeral — it does not survive a session
  restore, since restoring an overlay would hide the content it covers.
- **Margins are one number.** `GlassCard.outerMargin` (12pt) is the gap every
  glass card leaves around itself, on all four sides, and the document leaves
  the same 12px on all four of its own — so a TOC card and a banner in the
  pane next door line up at their corners, and the text starts exactly one
  margin right of the card. Per-component fudges are what break that; there
  are none. Enforced by `documentAlignsToTheCard` in `ViewerTOCTests`.
- **HTML files** (`.html`, `.htm`): rendered as the **live page**, not as
  markup — its own CSS, scripts, images and fonts run exactly as they would if
  it were hosted. Rendering is unconditional; there is no source-view toggle to
  carry through history and session restore. This is what removes the
  `python3 -m http.server` (or `scripts\task-dashboard.ps1`'s localhost server)
  workaround for something already sitting on disk.

  **Read access is the file's own directory, recursively** — narrow by default,
  because widening a grant later is easy and taking one back is not. The cost is
  a page reaching UP out of its folder (`../shared/app.css`), which needs the
  assets moved under the page or the project served. **A local HTML file is a
  page, not a document**: it navigates in the pane like a website (links, Back,
  Forward), and what it adds over a plain website is the file watcher — a save
  re-loads it in place, keeping the reader's scroll and replacing its history
  entry rather than filling the Back stack. Only the viewed file is watched, so
  an edited sibling stylesheet needs `+reload`, which bypasses caches.

  One structural subtlety, on both platforms: an HTML file is **not** recorded
  as the pane's file location. That field means "the file the bundled TEMPLATE
  page is holding" and is what Back out of a website re-renders, so overwriting
  it with a directly-loaded page would lose the markdown document still sitting
  behind it in history.

  **Windows serves it from a second virtual host** (`https://ghoztty-page/…`,
  T601) through the pane's existing `WebResourceRequested` handler, rather than
  from `file://`. Mac passes its grant to `loadFileURL(allowingReadAccessTo:)`;
  WebView2 has no per-navigation grant to pass, and a `file://` document's
  subresource loads reach the whole filesystem — a wider grant than the feature
  asks for and one that cannot be taken back per pane. The host is separate from
  the template's `ghoztty-viewer` because the two roots differ: a page asking
  for `vendor/markdown-it.min.js` must get its own or nothing, never ours. Every
  page-host response is `Cache-Control: no-store`, which is what lets a plain
  in-place reload still show the bytes now on disk. Acceptance:
  `test/win32/viewer-html.ps1`.

  **Going to a website drops the grant; Back brings it back** (T4674). The
  website must not be able to read the disk, so the pane keeps a separate
  record of the page URLs it has shown and the directory each was served from
  (`viewer_html_history.zig`). Only a Back or Forward onto one of those exact
  URLs restores a grant, always the original one; a link, a script or a
  redirect to the page host gets a 404. Acceptance:
  `test/win32/viewer-html-back.ps1`.
- **Images** (`.png`, `.apng`, `.jpg`/`.jpeg`/`.jpe`/`.jfif`, `.gif`, `.webp`,
  `.avif`, `.heic`/`.heif`, `.tif`/`.tiff`, `.bmp`, `.ico`, `.icns`, `.svg`):
  shown as a **picture**, zoomable and pannable, not as bytes. The list is
  fixed rather than "whatever this machine can decode", so what a `--view=`
  path does is predictable from the path; `.svg` is on it because it is a
  picture, and reading its source is what an editor is for.

  Mac decodes every one of those through ImageIO. On Windows the page is
  Chromium, which cannot draw `.heic`/`.heif`, `.tif`/`.tiff` or `.icns`, so
  the pane decodes those itself (T1234, `viewer_image.Route`): HEIF and TIFF
  through WIC (the codecs Photos uses; HEIF needs the Store's HEIF Image
  Extensions, and a HEIC nothing can decode gets a card that says exactly
  that), `.icns` by serving its largest embedded PNG. Any other raster the page
  fails on gets one WIC retry before the error card.

  Three rules decide everything a person can argue about, and they are the same
  on both platforms:

  - **100% is one image pixel per DEVICE pixel.** It is the only definition
    under which nothing is resampled, and most of what these panes show is
    screen capture — taken at device resolution, so 100% shows it at exactly
    the size it was on screen.
  - **Best-fit never upscales.** A 16px icon opens crisp at 16px rather than
    blown across the pane.
  - **The double-click toggle always toggles.** Fit ⇄ 100%, except where those
    two coincide (any picture smaller than the pane), where the first
    double-click goes to 200% instead — a gesture that visibly does nothing
    reads as a broken gesture.

  A pane that is still at best-fit re-fits when it is resized; one the user has
  zoomed keeps their zoom, re-derived when the pane crosses to a display at
  another scale so 100% stays 100%.

  **Mac draws it on a native `NSScrollView`** (`ViewerImageView.swift`), because
  AppKit's own gesture handling — pinch anchored at the gesture centroid,
  elastic edges, momentum — is not reproducible in a page, and `WKWebView`'s
  pinch is page magnification, which knows nothing about the image's natural
  size. **Windows draws it in the bundled template** (`src/viewer/image.js`,
  T1183): win32 has no elastic, momentum-y scroller to inherit, while a
  Chromium scroll container brings precision-touchpad panning, inertia and
  overlay scrollbars with it — and staying in the page keeps history, the
  address, Home, `+list`'s url, session restore and the standard error card for
  free. The ZOOM is not the page's to decide either way: the Windows page
  reports what it measured and what the user did, and every scale it applies
  came back from `src/apprt/win32/viewer_image.zig`, which asserts the three
  rules above without a browser. The picture itself is served from a sentinel
  path (`https://ghoztty-viewer/__image?v=<n>`) under the template's own host,
  `no-store`, with the revision bumped per load — an `<img>` pointed at a `src`
  it already has does not go back to disk, which would make `+reload` on an
  image do nothing. Acceptance: `test/win32/viewer-image.ps1`.

  A **large** picture skips that path (T3241): every WIC decode, and any
  picture of 2 MiB or more the browser draws itself, is staged on a worker
  into the pane's scratch folder (`%TEMP%\ghoztty-viewer-images\<pane>`), and
  the page loads it from `https://staged.ghoztty.example/<n>.<ext>`, a folder
  mapping the browser process serves from disk. A body answered through
  `WebResourceRequested` is copied ~10x inside the app on its way out (+459 MB
  for a 12 MP picture). Three runtime rules fix the shape, all read over the
  DevTools protocol: a folder mapping reaches only documents navigated AFTER
  it is set (so it is set before the first `Navigate`, to a folder that never
  moves); a 302 out of an intercepted response bypasses the mapping (so the
  page is pointed at the url directly); and a folder that does not exist
  cannot be mapped. Each folder holds an `.owner` lock, so the first image
  pane of a later process sweeps the folders a killed one left
  (`viewer_scratch.zig`). Section M of the acceptance script.

  Find, text selection and quoting are meaningless in a picture and are not
  offered. An undecodable file gets the same in-page error card every other
  file mode falls through to, rather than a blank matte.
- **Text/code files** (anything else): syntax-highlighted by extension.
- **Websites** (`http://`/`https://`): the pane navigates there directly.
- **Git diffs** (`git-status:` / `git-diff:<revspec>`): see Git diff panes.
- **A terminal split off a viewer starts where that WINDOW is.** A viewer runs
  no shell, so there is no parent cwd to inherit: a file viewer contributes the
  viewed file's own directory (Mac's `splitConfigFromViewer`), and a viewer with
  no file — a website, a blank browser pane, a diff — contributes nothing. What
  answers then is the terminal the user was last in **in the window being
  split**: the app's focused surface when it belongs to that window, else the
  nearest terminal pane in the viewer's own tab (`SplitTree.nearestLeaf`, whose
  facing-side search returns the pane the viewer shares a divider with — almost
  always the pane it was split off). The core's own inheritance is app-GLOBAL
  (`apprt/surface.zig` `newConfig` reads `app.focusedSurface`), so leaving the
  answer to it opened the new pane in whatever window last had focus, or — with
  nothing focused at all — in the shell's home directory (T538, win32; the Mac
  half is T759). Acceptance: section 11 of `test/win32/viewer-panes.ps1`, whose
  cross-window arm parks the focus in a second window first, so the assertion
  cannot pass by luck.
- **Links** in file viewers: http(s) opens the default browser; a relative
  `.md` or `.html` link opens another viewer split (both render here, so handing
  either to the default app would launch the browser for a page the pane next
  door was about to show); other local files open in their default app.
- **Links out of a LIVE page** (a website or a rendered `.html` file) open the
  **default browser** too, and the pane stays where it was (**T825**; Mac
  18acc4f6f). Same cookie-store reason as popups: a hop to another site renders
  logged-out in a store nothing else shares. "Another site" is host + the port
  as written — an `http`→`https` upgrade on one host stays in the pane,
  `localhost:3000` → `localhost:5173` does not, and a subdomain is another
  site. Only the person's own click on the top-level page leaves: a page's own
  redirects, script navigations, form posts and iframes are the page working,
  and so are the pane's own loads (`--view=<url>`, the address bar, a restored
  session). The click takes the **banner-link modifier scheme** (**T926**; Mac
  `BannerLinkOpener`): plain → browser, Ctrl/Cmd → a side pane, Ctrl-Shift /
  Cmd-Shift → a viewer window of its own; a `file://` link takes the file half
  (reveal, side pane, owning app). WebView2 carries no modifiers, so win32
  reads them off the keyboard once a user gesture is established, and routes
  from BOTH `NavigationStarting` and `NewWindowRequested` — Chromium turns a
  Ctrl-click on a plain link into a new-tab request.
- **Right-clicking a link** in ANY viewer page — the bundled template, a
  rendered `.html` file, a website — shows **Ghoztty's own link menu**, the same
  one a terminal banner link shows: the left-click default first, then Open in
  Side Pane / Open in New Window, then Copy (**T826**; Mac 18acc4f6f). The rows,
  the order and the ids are `banner_link.zig`'s on Windows and
  `BannerLinkOpener`'s on Mac — neither surface forks the menu. What decides
  whether a right-click is one of ours is the SHARED `src/viewer/links.js`,
  injected into every page (win32 rides the same blob as `selection.js`, behind
  the `viewerTOC` shim): it declines `mailto:`, `javascript:`, `data:`, a
  same-document `#anchor`, and a click inside a selection, and in each of those
  the page keeps the browser's own menu.

  The menu acts on what the link IS, not on the URL the page holds: a relative
  doc link and a link inside a rendered `.html` page both live under a synthetic
  host that means nothing outside this process, so win32 resolves them to the
  FILE first (`viewer_content.linkMenuTarget` + the pane's resolution, which is
  the click path's own). Copy on a doc link gives a path you can paste into a
  shell. **Known win32 divergence**: a link inside an **iframe** keeps WebView2's
  menu, because a subframe's `postMessage` reaches `ICoreWebView2Frame`'s event
  and not the web view's — suppressing the page's menu there would leave the
  right-click with nothing to show (T928). Mac runs the script in subframes.
- **Links that open a new surface** in a website viewer — `target="_blank"` or
  `window.open()` — go to the **system default browser**, not a new Ghoztty
  window, for the same cookie-store reason banner URLs do. Same-pane
  navigation is untouched, WITHIN the site: a live-page viewer follows ordinary
  links in place as long as they stay on the page's own site.
  **Cmd-click** (**Ctrl** on Windows) keeps the popup in Ghoztty as its own
  viewer window (honoring the size the opener asked for), and so does a popup
  the browser can't be handed — a bare `window.open()` with no URL, or a
  non-web scheme. The modifier belongs to the **click**: a popup a script opens
  on its own routes normally whatever keys are down, since win32 reads Ctrl off
  the whole desktop's keyboard and would otherwise let a Ctrl held in another
  app decide where a background popup lands (T860, `viewer_popup.ctrlEscape`). The tradeoff: a popup that lands in the browser can't
  `window.close()` itself back to the Ghoztty page that opened it, so an OAuth
  flow finishes in the browser. That flow wasn't authenticating in Ghoztty
  anyway.

  **A kept popup is ADOPTED, never re-opened** (T163). The window's one pane
  hands its own web view to the runtime — Mac returns a `WKWebView` built from
  WebKit's `configuration` out of `createWebViewWith`; win32 parks the request
  on a WebView2 deferral and answers it with `put_NewWindow` once its pane's
  controller exists — and the runtime navigates that view itself. Opening a
  pane at the same URL instead is the mistake the whole path exists to avoid:
  it is a *different* window as far as the opening script is concerned, so
  `window.opener`, a write through the handle `window.open()` returned, and
  `window.close()` are all dead. `window.close()` closes the popup's pane and
  nothing else (Mac `webViewDidClose`, win32 `add_WindowCloseRequested` →
  posted, never handled inline, because closing a pane tears down the very
  controller whose callback you are in). The one thing win32 cannot copy is
  where the modifier comes from: WebView2 puts no modifier state on the popup
  args, so Ctrl is read with `GetAsyncKeyState` — `GetKeyState` there answers
  for the browser-process message being dispatched, not for the click.
  Acceptance: `test/win32/viewer-popup.ps1`, plus the live ABI test in the
  win32 unit lane (`ViewerPane.zig`, "T163: a popup is adopted as a pane,
  sized, and can close itself").
- **Live reload**: file viewers watch the file (including atomic saves) and
  re-render preserving scroll position. A rendered `.html` file reloads the
  page in place instead of re-rendering into the template — same promise, the
  engine's own scroll restoration rather than the template's.
- **Navigation chrome**: every mode gets a bar with back / forward / reload /
  **home** and an **editable address field**, and it is **always there** — from
  the pane's first layout, in every mode, with no hover involved (T1185, Mac
  `fc7e36356`). The way out of a pane is never something to hunt for with the
  mouse, and nothing reflows when the pointer crosses the top edge. The bar
  **reserves** its band (the page is inset below it, never covered), so a
  pane's content is laid out below the bar from its first frame and stays put.
  Markdown and code panes were the last modes to peek on hover, and losing that
  is what this bullet used to describe. Typing an `http(s)` address (or a
  bare `example.com`, completed omnibox-style) navigates the pane to the web;
  typing an absolute or `~` path points it back at a file. Back and forward
  reflect real history (disabled when there is none) and work across the
  file↔web boundary — going Back from a website re-renders the file. **Home**
  returns to the location the pane was originally opened with, which is
  remembered separately from where the user has navigated to (and both
  survive a session restore). Beside Home, a **folder button** reveals the
  file the pane is showing — Reveal in Finder on Mac, Reveal in File Explorer
  on Windows (`explorer /select,`), its folder opened with the file
  **selected** (**T1802**; Mac d31fbeec6). It is present only while the pane
  IS showing a local file (markdown, code, an HTML page, an image): a website
  or a diff gets no button rather than one that cannot do anything. It follows
  the pane's *current* location, so it comes and goes as the address bar,
  links and Back/Forward move the pane. Same action and wording as the file
  link menu's Reveal item, through the same code (`BannerLinkOpener` /
  `banner_link.revealTarget`), including a file deleted under the pane: the
  nearest folder that still exists opens instead of a dead click — and that
  fallback applies to a banner path link too. On Windows it is the first
  command the strip folds into its "…" menu as the pane narrows. Clicking into
  the address field selects the whole address; clicking again inside it just
  moves the caret.
- **Keyboard** (pane-scoped: live only while keyboard focus is inside a
  viewer pane — its page or its nav bar — in any
  viewer mode):
  - **Cmd+R** reloads the pane in place, exactly like `+reload` (web
    re-fetches from origin, files re-render with scroll preserved).
  - **Cmd+L** slides the nav bar in if hidden and puts the caret in the
    address field with the whole address selected — the keyboard version of
    clicking into it, and every browser's chord for it. (It used to be Cmd+D,
    which is split right: a window holding nothing but a viewer then had no
    keyboard way to split.)
  - **A plain key the page ignores does not beep** (`ViewerView.keyDown`).
    WKWebView re-sends a key the page left alone up the responder chain, where
    it reached `noResponder(for:)`, i.e. `NSBeep()`; the pane now ends that
    walk for keys its content handed back. The page still gets every key
    first; Command chords and Tab / Shift-Tab still climb. Tests:
    `ViewerUnhandledKeyBeepTests`.
  - The standard editing chords (Cmd+C/V/X/A) reach whichever field inside the
    pane holds focus — the address bar, or a diff panel's filter — which they
    otherwise would not, because Cmd+C/V are terminal keybindings.
  - Both **override their global binding only while the viewer holds focus**
    (Cmd+R = "Set Pane Banner…"). Focus a terminal pane and they do their
    global thing again; Cmd+D / Cmd+Shift+D (split) and Cmd+Shift+R ("Change
    Window Title") are never affected.
  - **The command palette (Cmd+Shift+P) opens over a viewer too**, a window
    of nothing but viewers included. It anchors on the pane it was opened
    from (`commandPaletteAnchor`); over a viewer, config commands follow the
    same rule a key from it does (`ViewerKeyFallback.paletteRoute`), and
    terminal-only commands are not offered. The Viewer: Open… commands open
    beside the viewer.
  - **On Windows** (T161) the pane-scoped chords are **Ctrl+R** (reload),
    **Ctrl+L / Alt+D** (address bar — Mac's Cmd+L plus the Windows-native
    alias; Ctrl+D splits from a viewer as it does everywhere, a viewer-only
    window included, matching Mac's Cmd+D since T2087), and
    **Ctrl+Plus/Minus/0** (page zoom, same ×1.1 step and [0.5, 3.0] clamp
    as the Mac Cmd+/−/0), under the identical override-only-while-focused
    rule: a focused terminal keeps ctrl+r for the shell and
    ctrl+plus/minus/0 for font size.
    Zoom is content-scoped (not live in the address field), matching Mac.
- `--view=about:blank` opens a **blank browser pane**. The command palette's
  "Viewer: Open Browser Pane" does the same interactively and puts the caret
  straight in the address field — the equivalent of `+split --view=<url>` for
  when the URL is not known up front.
- Because any viewer can browse, `+list --json`'s `"url"` (and the session
  manifest) report where a pane currently IS, not where it was opened.
- Relative `--view` paths resolve against `--working-directory` if given,
  else the caller's cwd. A `git-*:` spec is NOT a path — its text is a revspec,
  so it is never path-resolved; the same `--working-directory` decides which
  *repository* it applies to.
- `+list` marks viewer panes with a `view:` prefix (JSON: `"type": "viewer"`
  plus `"url"`); they auto-register names like terminal panes.
- `+read`/`+send-keys`/`+set-state`/`+set-banner` against a viewer fail with
  `... is a viewer pane, not a terminal` (exit 1). `+close` works normally
  and never prompts for viewers.
- **Hero mode** shows every viewer kind, and gives it back to the grid on
  exit. A viewer sits in the grid inside a `ViewerLeafHost`, and while a hero
  slot holds it (`ViewerView.holdForHero`) no grid leaf may take it — the last
  grid update used to take the pane back out of the hero about one entry in
  two, leaving it blank. Tests: `HeroViewerRenderWindowTests`,
  `ViewerLeafHostTests`.
- Session persistence: viewer panes restore by re-opening their file/URL, and
  a diff pane by RE-RUNNING its spec against the origin directory the manifest
  persisted — so a restored `git-status:` pane shows today's working tree, not
  a snapshot of the one it was closed on. (Terminals in the same window
  re-attach as usual.) A missing file restores as an in-page error card.
- File → Open (or dragging onto the dock icon, or `open -a Ghoztty file.md`)
  opens `.md`-family files as a viewer window.

### Find in page

`Ctrl+F` opens a small find card at the pane's top-trailing corner, in every
viewer mode — markdown, code, a local HTML page, a website, and a git diff.
The behaviour is the browser one people already have:

- Typing highlights every match (yellow, current one orange) and shows a live
  count: `3/17`. The count stays live while the page changes underneath an
  open search, so a diff still streaming its rows keeps counting up.
- `Enter` / `Shift+Enter`, the card's chevrons, and `Ctrl+G` / `Ctrl+Shift+G`
  step through matches, wrapping. `F3` / `Shift+F3` are the Windows spelling of
  the same pair and do the same thing; Mac has only `Cmd+G` / `Cmd+Shift+G`.
- `Escape` closes the card and clears the highlights but KEEPS the query, so
  the next-match chord resumes it and `Ctrl+F` comes back to it selected.
- The card FLOATS over the document rather than adding a band under the nav
  bar: a markdown pane hides its nav bar until you reach for it, so a band
  would make `Ctrl+F` reflow the very text you are about to search. Matches
  scroll to the middle of the pane, so the card is never over the match it
  just found.
- It is honest about what it is not searching: unlaid-out text is excluded, a
  page with a visible frame says `frames not searched`, past 5000 matches the
  count reads `12/5000+`, and a diff pane names the file it is searching (a
  diff pane holds one file's patch at a time) plus whether its row cap is in
  force.

The search itself is shared JavaScript — `src/viewer/find.js`, one file for
both platforms — injected into every document rather than loaded from
`viewer.js`, which never reaches a real web page. It paints with the CSS
Custom Highlight API and mutates no DOM, so a find on a live dev server cannot
corrupt its rendering. The win32 half is the card (`ViewerFindBar.zig`), its
geometry and the Escape/Return precedence across the pane's text fields
(`viewer_find.zig`, unit-tested in the `none` lane), and the chords
(`viewer_accel.paneChord`). Acceptance: `test/win32/viewer-find.ps1`.

### Git diff panes

`--view=git-status:` / `--view=git-diff:<revspec>` opens a pane that renders a
git diff: a native file tree on the left, traditional red/green
syntax-highlighted hunks on the right, and next/previous-change +
unified⇄side-by-side controls in the nav bar.

**Both platforms render one now** (T463, win32). The CLI half was always shared
— `cli/view_arg.zig` knows both schemes and passes them through path resolution
untouched, mirroring `ViewerDiffSpec.parse` — and so are the page assets
(`src/viewer/diff.js`, `diff.css`); what T463 added on Windows is the third
thing the bundled template can render (`content.Mode.diff`), the git plumbing
behind it, and the two payloads the page reads. Its chrome followed: **T464**
gave it the file-tree side panel, and **T817** the three nav-bar controls a
diff pane carries and no other viewer pane does — previous change, next
change, and the unified⇄side-by-side toggle.

Those three are worth knowing the shape of. Stepping a change is PAGE work
inside the open file (only the page knows where the hunks landed); the press
that runs out of hunks comes back as a `diffNavOverflow` message and this side
rolls the pane into the adjacent FILE, which is what "next change" means across
a many-file diff. The walk is over the side panel's VISIBLE rows
(`viewer_file_tree.adjacentFile`), so a folder the reader clicked shut is not
somewhere the button lands them, and either end of the diff is a no-op rather
than a wrap. The layout choice is a PREFERENCE, not pane state: it is written
to `%LOCALAPPDATA%\ghoztty\viewer_diff_style` (`viewer_prefs.saveDiffStyle`,
a `-debug` file for dev builds) and every diff pane opened afterwards — in
this session or the next — opens in it, the way Mac's `diffViewStyle`
default behaves. The nav bar needs no pinning rule for any of this: since T1185
it is part of every viewer pane's frame and is always on screen.

The win32 split mirrors the Mac's: `src/apprt/win32/viewer_diff.zig` is pure —
the spec parse, the table of git invocations, the `-z` output parsing and the
`window.__viewer.setDiffListing` / `setDiffFile` calls — and asserts in the
`none` lane; `ViewerDiffProbe.zig` is the half that spawns `git` on a worker
thread and posts `WM_APP_VIEWER_DIFF` back, because the viewer's message loop is
the one the terminal next door draws on. Two Windows-shaped details worth
knowing: the file list is read to **EOF with an overflow discard**
(`git_run.captureAlloc`) rather than into a fixed buffer, since a `readAll` that
stops on a full buffer leaves git blocked writing into a pipe nobody drains and
the `wait` after it never returns; and every invocation carries
`GIT_TERMINAL_PROMPT=0` + `GIT_OPTIONAL_LOCKS=0`, which is what keeps a
credential prompt from wedging a worker the pane's teardown has to join (the
remaining deadline is **T818**). Acceptance: `test/win32/viewer-diff.ps1`, whose
oracle is the app's own log — `+list --json` cannot see inside a WebView2 — plus
the win32 lane's live host-floor test, which reads the rendered DOM back and is
what proves the log line was true.

```bash
# changes in this branch against main (three-dot: the merge base, which is
# what "changes in this branch" means to a person)
ghoztty +split --target=dev --name=diff --view=git-diff:main...HEAD

# the working tree — staged, unstaged, and untracked, kept apart
ghoztty +new-window --target=review --working-directory=~/git/repo --view=git-status:

# one commit's own changes, and an arbitrary range
ghoztty +split --view=git-diff:a1b2c3d
ghoztty +split --view=git-diff:v1.2.0..v1.3.0

# this branch against main/master/origin HEAD, whichever the repo has
ghoztty +split --view=git-diff:

ghoztty +reload --target=diff        # re-run the diff
```

**The location IS the diff spec**, which is what buys every existing viewer
affordance for free — the address bar shows and accepts it, `+list --json`
reports it as the pane's `url`, `+reload`/Cmd+R re-runs it, back/forward cross
into and out of it, and the session manifest restores the pane by re-running
it. Four forms:

| `--view=` | Means |
|---|---|
| `git-status:` | Working tree: staged, unstaged, and untracked |
| `git-diff:<a>...<b>` | Three-dot range — `<b>` against the merge base |
| `git-diff:<a>..<b>` | Two-dot range, handed to git verbatim |
| `git-diff:<sha>` | That ONE commit's changes (`git show`, first-parent for merges) |
| `git-diff:` | This branch against `origin/HEAD`, else `main`/`master` |

A bare revision means *that commit*, not "diff against it" — `git-diff:abc123`
answers "what changed in abc123". Use `a..b` when you mean a comparison.

- **Which repository**: the one containing `--working-directory` (else the
  caller's cwd, which `+split`/`+new-window` insert for you), resolved with
  `git rev-parse --show-toplevel`. A directory in no repo renders an
  explanatory card, not a blank pane.
- **The file tree is the table-of-contents card**, not a lookalike: same glass
  card, same pinned header, same row metrics and macOS selection pill, same
  gutter⇄overlay switch at 720pt, same drag-to-resize handle and shared width
  preference (`ViewerSidePanel` owns all of it). What it adds is a **filter
  field pinned under the header** — terms are ANDed against the whole path, a
  non-empty filter flattens the tree to a hit list, Return opens the top hit,
  Escape clears it — plus folder/file hierarchy with git's own status letter
  (A/M/D/R…) and each file's `+N −M`. Chains of single-child directories
  collapse into one row (`macos/Sources/Features/Viewer`), and clicking a
  folder folds it. Windows carries the same filter since T1336 (a real `EDIT`
  in the card's header; a pre-rename path matches too, a hit shows its folder
  on a second line, the header reads "3 of 120 files", and a filter down to
  one hit or none never retracts the card).
- **Working-tree sections**: staged, unstaged, and untracked are three lists,
  in that order, because which changes are staged is the thing `git status`
  exists to tell you. A file modified both staged and unstaged appears in both
  (they are different diffs), and clicking each shows that side.
- **Scale**: the file list is eager (one `--numstat`/`--name-status` pass —
  cheap for thousands of files) and each file's PATCH is fetched only when its
  row is clicked. Rows are appended to the page in chunks across frames, with
  a 20 000-row cap and a "Show the rest" button past it. Binary files and
  unreadable ones render a stub, never a hang. All git work runs off the main
  thread.
- **Rendering** is hand-rolled over parsed unified hunks (no new vendored
  dependency, zero added bundle weight) on the already-bundled highlight.js.
  Each hunk is highlighted as two contiguous texts — the old side and the new
  side — rather than line by line, so a block comment or template literal is
  not restarted on every row, and the result is split back into lines with the
  open tags carried across the break. Paired removed/added lines get an
  **intra-line word highlight** so a one-character change reads as one
  character. Deliberately NOT Monaco: this pane is read-only, and a
  multi-megabyte editor would blow up an offline bundle to lose on scroll
  performance.
- **Unified vs side-by-side**: unified is one column with sticky line-number
  gutters and horizontal scroll (code keeps its shape); side-by-side is a
  four-column CSS grid, so a pair stays aligned even when a long line wraps.
  The choice is a preference in defaults, shared by every diff pane.
- **Next/previous change** steps *change blocks* (a `@@` hunk can hold
  several), and rolls over into the adjacent FILE when the open one runs out —
  entering it at its first or last change so walking a diff reads continuously.
  It steps from a remembered index, not from the scroll position, so a fast
  double-press advances twice instead of re-picking the change the smooth
  scroll has not reached yet; your own next scroll hands it back.
- **Live**, on both platforms: a `git-status:` pane re-checks the working tree
  every 2s and updates only when the file list actually moved, so an edit or a
  `git add` in another pane shows up without a reload and without a flicker. A
  commit or a range is a fixed pair of trees and is not polled. A poll rather
  than a file watcher because the thing being watched is a whole REPOSITORY: a
  watcher would have to cover every tracked file, the index and HEAD, and would
  still miss a `git add` made in another checkout of the same repo.
  The poll **skips its turn** while nobody can see the pane (window covered or
  minimized, tab not showing, pane stashed) and catches up once when shown
  (T2913), and a tick that lands while a listing is still running is dropped
  rather than queued (T1654) - the same two gates Mac 6c854957d added. Mac also
  moved patches onto their own queue; the win32 probe still has one worker
  slot, so a click on a file waits behind a running listing (T3114).
- The nav bar **stays pinned open** in a diff pane (it carries the change and
  layout controls, and shows the revspec). macOS only — the win32 nav bar has
  no diff controls to pin it open FOR yet (T817).

The four bullets above this one — the file tree, the unified⇄side-by-side
choice, next/previous change, and the pinned nav bar — are the Mac's chrome and
are the whole of what T464/T817 owe Windows. Everything else in this section
(the four spec forms, repository resolution, the working-tree sections, the
scale rule, the rendering, and the live poll) holds on both.

### Viewer feedback is gone (both platforms)

Mac removed the selection Quote / Copy popover and the feedback composer in
51905d81f (2026-11-29); Windows followed in T3961 (the bar and the nav-bar
button) and T3962 (the dead code: `ViewerFeedbackBar/Send/Web.zig`, the
composer planes, `RegionSelector.zig`, the worktree probe that only chose
where a report was filed, and the harnesses that tested them). Selecting text
in a viewer is plain WebView2 selection and Ctrl+C copies it. What stays: a
viewer's **origin directory** (diff panes run git against it, panes opened from
links and popups inherit it, the session manifest persists it), and - until the
last T3958 slice - the pure `viewer_feedback_{doc,images,page,report}.zig`,
which `src/apprt/gtk/` still imports from `../win32/`.

### A dead renderer

A page's renderer can die (memory pressure, a page that runs itself into the
ground) - both platforms load the pane's page again instead of leaving it blank
(Mac `webViewWebContentProcessDidTerminate`, win32 `ProcessFailed`, T3107), at
most 3 times a minute so a page that kills its renderer on every load is not
respawned forever. Past that cap the win32 pane closes the controller and shows
its error card ("This page keeps crashing"); the browser process itself exiting
shows the same card with "The viewer's browser process stopped" (re-creating the
controller in place is T3115). The policy is `viewer_process.zig`; the live
test kills the renderer with DevTools `Page.crash`.

A page that is only BUSY is not dead (T3147). WebView2 reports it
`RenderProcessUnresponsive` once, about 15 s after it failed to take input, and
never again for that hang; the pane spends nothing on it and leaves the page
alone. It pings the page (`ExecuteScript("0")`, which completes only once the
page is free) and, if there is still no answer 30 s later, ends the renderer
with `Page.crash` so the dead-renderer path above reloads it - a `Reload` alone
queues behind the stuck thread and never lands. Mac has no counterpart (WebKit
reports only a terminated process).
