# Feature-ideas ledger

Every idea ever suggested in the digest's **Feature ideas** tab, dated. The
daily generator (go.md step 0.7) reads this FIRST and must not re-suggest
anything here — an old idea may return only with a materially new angle,
marked as such. Append-only; one dated section per day, in the same commit
as the digest that showed them.

## 2026-08-09

- Jump to any pane (fuzzy switcher)
- Reopen closed tab/pane (Ctrl+Shift+T)
- Smart paste guard (multi-line paste warning + prompt stripping)
- Layout presets (save/spawn named split layouts)
- Watch rules (user-defined pane notifications)
- Broadcast typing (input to many panes at once)
- Keyboard copy mode (mouse-free selection)
- Scrollback search with a results minimap
- Pre-warmed instant first window

## 2026-08-10

- Clickable file paths in terminal output
- Command blocks (per-command jump, fold, copy)
- Select-and-act toolbar in terminal panes
- Open a pane's scrollback as a viewer document
- Search across every open pane at once
- Drag-and-drop a file onto a pane to insert its path
- Dim inactive panes
- A pane whose shell died stays readable, with restart in place

## 2026-08-11

- Per-project window identity (accent color + badge from the repo/worktree)
- Drag a tab to reorder, tear out, or move to another window
- Notify me when this pane finishes (toast + tab badge + exit status)
- "What happened while I was away" return summary banner
- Tab titles that name the running command and its outcome
- A badge naming the pane's machine and shell flavor (WSL / pwsh / cmd / remote)
- Copy terminal output as markdown (fenced block + the command)
- Spill older scrollback to disk so a long-lived pane keeps hours of history

## 2026-08-12

- A command palette that also searches panes, directories and saved layouts
- Undo the last layout change (reopen the pane/split/divider you just lost)
- Zoom a pane to fill the window and back, without disturbing the split tree
- Detach a running pane into its own window (and re-attach it later)
- Command-boundary and error markers in the scrollbar
- Confirm before closing a pane that is busy (and never when it is idle)
- Paint the window before restore/chooser/daemon work finishes
- Derive activity state from the output stream instead of polling the pane tail

## 2026-08-13

- Anchor a line while output streams underneath it
- Follow the Windows light/dark setting, instantly
- Collapse repeated output lines into one row with a count
- Quick-look the file path or URL under the cursor
- A per-pane timestamp gutter you can toggle
- Drop a pane onto an edge to split
- Remote panes that reconnect visibly after sleep
- Never a blank window over RDP (renderer fallback)

## 2026-08-14

- Build progress on the taskbar button
- An elevated (administrator) pane looks elevated
- Recent projects and saved layouts on the taskbar jump list
- Open this pane's folder in Explorer or your editor
- Copy the selection as an image
- Predictive echo on remote panes
- Snap groups that survive a restart

## 2026-08-15

- A drop-down terminal on a global hotkey (quake mode)
- Paste guard for multi-line text
- Pictures in the terminal (inline-graphics protocol on Windows)
- A "new build is ready" toast with restart-and-restore
- Search everything you ever ran (persistent cross-day command history)
- Safe mode after a crash loop (plain launch: default config, no restore)
- Locked side-by-side scrolling for two panes

## 2026-08-16

- A real settings window (native GUI config editor)
- WSL distros as first-class shells (auto-detected, path translation)
- "A pane is waiting on you" alert (stuck-at-prompt detection)
- Theme browser with live preview
- Acrylic window background (Windows translucency)
- Record a pane as a shareable replay
- Screen-reader support (UI Automation for Narrator/NVDA)

## 2026-08-17

- Split a pane and keep the half-typed command
- A "recording" indicator and one-click transcript export
- Per-pane environment badges (prod / subscription / branch)
- Instant scroll-to-bottom on typing
- A pane you can pin always-on-top
- Cold-start budget with a visible first frame
- Automatic crash breadcrumb in the feedback report

## 2026-08-18

- Type the same command into a whole group of panes (grouped broadcast)
- A per-pane task list built from what you actually ran
- Bring back the pane I closed by accident, with its scrollback
- Explain this error (plain-language reading of selected output)
- A quiet warning before a destructive command
- Remember where I was in this project (cwd + last command per pane)
- A pane that never blocks on a wedged program
- Show me what this build is (running vs installed version, in-app)

## 2026-08-19

- Pick up where the crash left off (restore prompt with a layout preview)
- A scrollback you can leave and come back to (named marks, across restarts)
- Compare two panes side by side (diff view of their output)
- Type into the terminal with the composer's editing (multi-line input line)
- Name a window after what it is for, and have it stick
- A pane that tells you what it is waiting on (working / input / network)
- Never a red suite as background noise (new failures louder than old ones)
- Open the window before the work (first frame before session attach)

## 2026-08-20

- Put my windows back on the right monitors (multi-monitor restore placement)
- Copy what that command printed, without selecting it (copy last output)
- Tell me how long that took, and whether it is slower than usual (per-command timing vs baseline)
- A link to a line of output that you can paste anywhere (deep link into scrollback)
- Follow the system's text size, not just its colors (Windows text scaling)
- A "why is this slow" readout you can actually send (frame time / backlog / RTT panel)
- A first run that finds your shells for you (guided shell-flavor setup)

## 2026-08-21

- Finish my command before I type it (inline autosuggestion from history)
- Press a key, every link on screen gets a label (hint-mode link/path jumping)
- My terminal looks the same on every machine I sign into (settings sync over the relay account)
- Let someone watch this pane (read-only live share link)
- A cheat sheet for the keys you have (searchable keybinding overlay)
- Zoom just this pane, and remember it (per-pane font size, persisted)
- Stay responsive when a pane floods (decoupled render rate under output floods)
- Tell me when a saved session's program has died (dead-session marker in the chooser)

## 2026-08-22

- Make Ghoztty the terminal Windows opens by default (default terminal host registration)
- "Open Ghoztty here" in the Explorer right-click menu
- Bring this session to the machine I am sitting at (session roaming over the relay)
- Find in the viewer pane (Ctrl+F for rendered docs, diffs and pages)
- A password prompt that does not look frozen (masked-input indicator)
- One key hides every piece of chrome (presentation mode)
- Mute a chatty pane (per-pane bell/notification control)
- Tab-completion for the ghoztty command itself (pwsh completer with live pane ids)

## 2026-08-23

- Copy a wrapped line and get one line (unwrap soft line breaks on copy)
- The port a pane just opened becomes a link (listening-port detection)
- Resizing the window rewraps what is already on screen (scrollback reflow)
- The wheel scrolls inside programs that do not handle it (alt-screen wheel translation)
- Snap Layouts from our own maximize button (Windows 11 snap flyout on custom chrome)
- Paste from a history of what you copied here (terminal clipboard ring)
- Drag a selection out of the pane (drag-and-drop selected output)
- Scrolling that feels like the rest of Windows (precision-touchpad momentum)

## 2026-08-30

- Print or share what a viewer pane is showing (PDF / self-contained HTML export)
- A viewer pane that keeps your place when the file changes
- Jump from a diff line into your editor at that line
- An outline for code files, like markdown gets (contents card of functions and types)
- Fold enormous output automatically (collapse a huge block to one expandable row)
- A shortlist of docs you keep opening in side panes (pinned quick-open)
- Zoom the viewer's content, and remember it per pane
- A viewer pane that survives its renderer crashing (reload card, keeps address and history)

## 2026-08-31

- Tell me plainly which build I am running, everywhere (one version string across About, --version, Apps and Features, and the update notification)
- A first-run welcome that proves the install worked
- Install without the scary warning (signed installer, no SmartScreen wall)
- Update quietly while I work, apply when I close
- Show me what changed in this version (human release note from the update notification and About)
- The installer asks the running Ghoztty to step aside (Restart Manager)
- A scripted clean-machine rehearsal (install, re-install over a running copy, read the version back everywhere)
- Let CI MSI build clear the packaging guard

## 2026-09-02

- Pipe anything into a viewer pane (`| ghoztty +view` renders a command's output as a document)
- Filter a pane while it is still streaming (live pattern filter over arriving output)
- Lock a pane so stray keys cannot reach it (read-only toggle for a production shell)
- A tray of every link and path a pane printed (clickable, newest first)
- Hovering a pane focuses it (opt-in focus-follows-mouse across splits)
- Hide the tab strip when there is only one tab
- Which pane is eating my CPU (per-pane child-process CPU/memory readout)
- Quieter on battery (power-aware render cadence when unplugged and unfocused)

## 2026-09-03

- Copy out of a remote or WSL pane and have it land in Windows (clipboard bridge for remote/WSL panes)
- Blur the secrets before you share it (secret redaction in screenshots and feedback captures)
- Turn what you just ran into a script (select command history, save a runnable .ps1/.sh)
- A scratch pad beside the shell (non-terminal notes pane, persisted with the session)
- Choose where a link opens (viewer pane vs browser, remembered per link kind)
- Tidy a window full of tabs (close others / close to the right, with a preview of what goes)
- Respect Windows high contrast (chrome and palette follow the OS high-contrast theme)

## 2026-09-04

- Run this one elevated, right here (per-command UAC elevation without a new window)
- Come back to the environment you left, not just the shell (restore activated virtualenv/conda/module state)
- What did that command change on disk? (per-command file-change and repo-status summary)
- Pick the shell from the new-tab button (split-button flavor menu on `+`)
- Flip back to the pane I was just in (last-focused pane toggle binding)
- Search a session you are not looking at (cross-session scrollback search with attach)
- A release you can verify byte for byte (published checksums plus reproducible builds)

## 2026-09-05

- Run this project's scripts without remembering them (palette offers package.json/justfile/Makefile targets from the pane's directory)
- Scrollback that survives a restart (bounded on-disk scrollback for persistent sessions)
- Know which machine you are about to type into (remote/WSL pane marking plus confirmation on dangerous commands)
- Do not close a window that is still working (close confirmation naming the running command, with keep-session-alive)
- The tab knows which branch you are on (git branch and dirty-state chip in the tab)
- Send a colleague your layout (export/import a named layout as a file)
- Rewind what a pane printed (scrubber replay over the last few minutes of output)

## 2026-09-06

- Put the release you are missing in front of you (About card names the version gap and its headline changes)
- Undo the pane you just closed (Ctrl+Shift+T for panes and windows, geometry and cwd restored)
- Name a window and get back to it from anywhere (global fuzzy jump across every window and pane)
- Type once into several panes (broadcast input toggle with marked receivers)
- A quiet mode for a demo (one switch: no tab strip, no notifications, bigger font, high contrast)
- Publish on a clock the loop cannot miss (daily release trigger on the supervisor tick, not the turn)
- A red harness counts as due (guard-due treats a failing last run as unrun)
- Warm the first frame (measure and cut double-click to first usable prompt)

## 2026-09-07

- Ship the evening's work, not the morning's (publish on the day's last good commit, not a clock)
- See what you are about to update to (update prompt names the changes, not a version number)
- Drag a pane out into its own window (and drop it back onto another window's strip)
- Zoom one pane to fill the window, temporarily (chord to swell the focused pane and back)
- A pane that remembers where it was looking (restore scrollback position, not just the text)
- Tell me when this finishes, whatever I am doing (per-pane toast on command exit, click to focus)
- A test that cannot pass while switched off (harness rule: prove a live-update assertion can fail)
- Say how far behind the installed build is (surface the commits-since-release gap in About)

## 2026-09-08

- Paste that shows you what you are about to paste (preview card for multi-line/long clipboard)
- A pane that tells you when it stopped needing you ("waiting on me" mark that clears at the prompt)
- Reopen the file I just saw scroll past (recent-paths tray built from pane output)
- Session names you did not have to invent (auto-named persistent sessions from cwd + command)
- Dim the panes that are not yours right now (contrast falloff on unfocused panes)
- A release the loop cannot forget to cut (publish on the day's last good commit, supervisor as backstop)
- Tell me the gap in the app, not the digest (About names commits and headline fixes waiting)
- A harness that has never gone red is not a harness (extend the demonstration rule to acceptance scripts)

## 2026-09-09

- Tell me what this release fixes, in my words (update prompt shows plain-language headlines from the tasks it carries)
- A pane that reads back what you pasted (one-line summary of a multi-line paste before you hit Enter)
- Search everything this window has printed (find-in-page for terminal scrollback, hits marked in the scrollbar)
- Bookmark this spot in the scrollback (drop a mark, jump back after a noisy command)
- A quiet hour (hold every notification until you turn it off, then say what was held)
- Publish the moment work is worth publishing (release on the day's last good commit, not a clock hour)
- Measure the pane, not the theory (standing pane-vs-conhost throughput benchmark script)
- A guard that reports its own age in the app (summarise guard-due to a count plus exceptions)

## 2026-09-12

- Explain what just went wrong, without leaving the terminal (select output, answer opens in a viewer pane)
- Every keybinding, one keypress away (searchable overlay built from the live config)
- Change a setting from the command palette (search and toggle settings in place)
- Windows come back where you left them, per monitor (placement keyed to the monitor layout)
- Type the split you want (exact ratio or column count instead of dragging)
- Protect a pane from an accidental close (pin a pane so Ctrl+W asks first)
- Tell me the instant a remote pane drops, and offer the way back (toast plus one-click reconnect)
- A crash that files its own report (next launch offers the captured stack with one button to send)

## 2026-09-13

- A second window onto the same pane (split-mirror of one shell)
- Move panes with the keyboard, not just a drag (keyboard half of rearrange mode)
- Tab groups (colour-labelled, collapsible, persisted)
- Click any crumb of the path to go there (working-directory breadcrumb in the pane header)
- A taskbar badge when a background window wants you
- A config reload that says what changed, and refuses a broken file without dropping you
- Copy with the colours intact (HTML/RTF clipboard flavours)

## 2026-09-14

- Throw a pane at a monitor (fling a dragged pane to an edge or display to place it)
- A layout you can draw (sketch a grid and have the window rearrange to match)
- Reopen the window I closed, not just the tab (whole-window undo with splits and cwds)
- A pane that starts where the last one finished (inherit env/ssh/sudo state into a split)
- Tell me which panes are actually doing something (cross-window running/idle/waiting board)
- A pane that names the machine in its own chrome (tinted header for remote and WSL panes)
- Open the same layout every morning (startup layouts with per-pane commands)
- Let a viewer pane follow the pane beside it (auto-re-render the file the shell last touched)

## 2026-09-15

- A release that cuts itself when enough has piled up (publish on a stranded-commit threshold, not only the clock)
- Show me what is in this update before I take it (update prompt names the headline fixes from the tasks it carries)
- Undo the last thing the terminal did to my layout (one chord reversing the last structural change)
- A pane that refuses to run the wrong command (production/remote panes hold a destructive command for one confirmation)
- Pin a line so it stays on screen (sticky pinned row in the pane, click to jump back)
- Diff two runs of the same command (viewer pane showing what changed between runs)
- Tell me which pane made that noise (mark the pane that fired a bell or notification until it is looked at)
- A window that remembers its font size (per-window zoom persisted across restarts)

## 2026-09-16

- Jump to the last command that failed (chord walks non-zero exits, marked in the scrollbar)
- Copy the output of the last command without selecting it (one chord, exact, no prompt lines)
- Type once, into every pane you chose (broadcast input to a marked set of panes)
- Drop a file onto a pane and get its path, quoted properly (per-shell quoting on drag-and-drop)
- Rename a tab by clicking its name (inline double-click rename)
- Follow the system when it goes dark (live light/dark theme switch with Windows)
- Scrollback that survives a restart (restored sessions bring back what they had printed)
- Tell me how long that took, after the fact (per-command duration recorded and queryable)

## 2026-09-17

- Name a session, not a folder (a chosen name shown in the chooser, the tab and +sessions)
- Go to a session by typing its name (fuzzy jump box across every reachable machine)
- A chooser that opens on what you used last (preselect the last machine and session)
- Copy a link to this session (a ghoztty:// link from the chooser's context menu)
- Say what a pane is waiting ON (idle at a prompt vs blocked on input, surfaced everywhere)
- Jump to the session eating the box (the CPU meter's number becomes a target)
- Tell me when the long one finishes (toast on completion past a threshold, with the exit code)
- A re-attach that catches you up (foldable notice listing what completed while you were gone)

## 2026-09-18

- Wake a machine that is asleep, from the chooser (magic packet plus wait-and-attach)
- Tell me when a machine comes back (watch an unreachable machine, notify on answer)
- Drop a file onto a remote pane and have it arrive there (drag-and-drop transfer over the open connection)
- Open a remote machine's file in a viewer pane beside it (remote paths in viewer panes)
- A machine row that says more than CPU (memory, disk and uptime in the chooser strip)
- Press a key, jump to any pane (hint labels on panes, not just on printed links)
- One desktop, one app launch, every due GUI check (batch the due GUI harnesses into one fixture)

## 2026-09-19

- Say which repository this pane is filing against (repository name in the viewer's own chrome)
- A pane that notices the folder underneath it changed (re-resolve on repository mutation, not at next navigation)
- Take back the last thing I sent to a pane (show what was delivered, offer to interrupt)
- A confirmation that shows the blast radius (name the sessions a close would end, and what is running in them)
- Show me today, as a timeline (cross-session view of what ran, how long, what failed)
- Search everything I have seen, not just this pane (scrollback search across open and restored sessions)
- Keep the line that names the failure, not the line that matches the pattern (anchored failure summaries)

## 2026-09-20

- Type what you want, not what it is called (palette matches on what a command does, not only its name)
- Run the last thing again, from anywhere (repeat-last-action entry at the top of the palette)
- See the update’s changes in the balloon itself (plain-language headlines on the update card)
- Hold this update until I am done (defer an update to the next window close, badge stops nagging)
- Tell me my shell is not fully wired up (one dismissible line when shell integration cannot attach)
- Show me the shell this pane actually started (executable, flavour and integration state on tab hover)
- A health card you can open (build, release gap, agent state and share staleness in one panel)

## 2026-09-23

- Warn me before Windows restarts under me (pending-update restart notice naming busy panes, with postpone)
- This shell is open in another window: go there, or open a copy (ask instead of silently picking when a session is already on screen)
- Mark the panes that will not come back (quiet not-persisted marker on a pane, with one-click keep)
- After a reboot, show me what ended and put it back (reboot-aware restore: machine-ended sessions vs ones you closed)
- Tell me how the app closed last time (new angle on crash-restore: quit / crash / killed / vanished, named on next launch)
- A day-long soak before every release (hours of real use on the release build; a silent disappearance holds the release)
- Rehearse the restart you are relying on (standing quit/relaunch check that every window and kept session returns, including one opened in the first second)

## 2026-09-24

- Mark the spot where output was lost (a visible scrollback line where the session keeper dropped unsaved output, with how much)
- A feedback draft that survives (unsent feedback text restored after a pane close, restart or crash)
- Hand this to the agent next door (new angle on the select-and-act toolbar: selected output lands quoted in the adjacent feedback/agent pane)
- See where a link goes before you click it (hover preview of a viewer link's destination)
- Spell-check in the feedback box (Windows spell-checker underlines and fixes in the web composer)
- A driver reset you do not see (keep the last good frame on screen while the drawing surface rebuilds)

## 2026-09-25

- Show me which of my shortcuts Windows takes first (new angle on the keybinding cheat sheet: mark OS-reserved bindings, offer an alternative)
- Repair from inside the app (Help > Repair Ghoztty runs the installer repair and restores windows)
- Know which machine a window is on in Alt+Tab (remote window titles lead with the machine name in the switcher and taskbar)
- Repair tells you what it fixed (one line after a repair naming what was put back, or that nothing was)
- A frame-rate readout in the Activity Monitor (per-pane drawing smoothness as a number)

## 2026-09-26

- Hold Alt to see what every button does (key-tip style labels on every chrome control at once)
- Your running sessions in the notification area (tray icon when no window is open, lists machines and live sessions, click to bring one back)
- Save what you just ran as a palette command (name a recent command, it becomes a palette entry)
- Change a shortcut from the palette row that shows it (new angle on the keybinding cheat sheet: rebind in place, with clash warning)
- A palette that learns what you use (frequency ranking per kind of pane on the empty palette)
- cmd.exe panes that know where each command starts and ends (full command marks for cmd: timing, jump to failure, copy last output)

## 2026-09-27

- Paste a screenshot, get a file (clipboard image saved to a file, its path typed into the pane)
- Resizing keeps you on the line you were reading (scrolled-up view anchored across split/divider/monitor changes)
- Text that stays readable over a see-through window (faint text edge over busy wallpaper when translucent)
- Peek through the window (hold a chord to fade the window almost clear)
- "Did you mean +split?" (closest-match suggestion for a mistyped CLI verb or flag)
- Restore big scrollbacks without the wait (last screen first, older history filled in behind)

## 2026-10-10

- Stay out of the way while a game is fullscreen (new angle on "a quiet hour": switches itself on while a fullscreen app owns the screen; holds toasts, flashes and new windows, says what it held)
- Take me to what just opened (a chord to the newest background-opened window/pane, soft tab mark until seen)
- A note on a session saying why you kept it (one line shown on the chooser card and tab tooltip)
- Copy just Claude's answer (one click copies a Claude Code reply block without margins, prompt or status line)
- New windows open on the monitor you are using (script-opened windows land where you are working)
- Stop drawing a window nobody can see (no redraw while fully covered or on another virtual desktop)

## 2026-10-11

- A parked pane that comes back when it needs you (a stashed pane restores itself on a question or on finishing, with a soft glow)
- The last thing each pane said, in the sidebar (each row shows the pane's last output line or Claude's pending question)
- Your project's color is its backdrop (new angle on per-project window identity: the window gradient's hue derives from the repository)
- Park a whole task at once (stash a named group of panes and restore the set with its layout)
- Parked panes cost nothing (stashed panes stop drawing and poll output less; caught up on restore)
- Readable glass, automatically (new angle on readable text over translucency: glass panes firm up while their output is dense)

## 2026-10-12

- "Pane closed - Undo", right where you closed it (a few-second note with an Undo button after a close, so undo is found when it is needed)
- Peek at a parked pane without bringing it back (hovering a stashed pane's sidebar row shows a live miniature)
- Busy panes lift off the desk (elevated cards rise with activity: higher when busy, higher still when waiting on you)
- Recently closed, at the foot of the sidebar (new angle on reopening a closed pane: greyed rows for the last minute's closes, click to restore)
- Cards shaped like Windows 11 windows (pane corner radius and shadow follow the system's own window chrome)
- An undo that outlives a crash (a just-closed pane's session is kept for the undo window, so undo works after a crash or restart)

## 2026-10-13

- The light finishes its lap (new angle on finish notices: a busy pane's border light runs one bright lap when it stops, then a faint edge until you look)
- Busy tabs glow too (a thin moving light under a tab whose pane is busy)
- Hover a link, see where it goes (hover card for URLs and file paths: page title, first lines, or not found)
- Copy a pane as a picture (new angle on copy-as-image: the whole pane card with corners and gradient)
- How long it has been working (busy pane's sidebar row shows elapsed time)
- A busy light that costs nothing (border light drawn by the compositor, not by redrawing the terminal)

## 2026-10-14

- The sidebar sorts by who needs you (one toggle orders sidebar rows: waiting on a question, then busy, then idle, across every window)
- Double-click a divider to even it out (equal halves; a second double-click restores your sizes)
- Nudge a divider from the keyboard, with snap points (key-driven resize that pauses at halves and thirds)
- A gradient you can keep (new angle on the window backdrop: reroll the random gradient or pin it across restarts)
- Drag a picture out of an image pane (new angle on dragging out of a pane: the image itself into chat, email or Explorer)
- A divider that never trails the mouse (panes show a clipped last frame during a drag and rewrap once on release)

## 2026-10-15

- Answer a question from the sidebar (a waiting pane's hover card shows the question and its choices; press 1/2/3 to answer in place)
- Light mode you can see and flip (a title-bar chip says effects are off for Remote Desktop or a weak GPU; click to bring glass back)
- Pause a runaway pane (freeze a CPU-hungry program in place, resume later)
- Twenty idle panes, one line (the sidebar folds idle panes into one "N idle" row)
- Your machines in the new-tab menu (new angle on picking the shell from the new-tab button: online signed-in machines listed there)
- Send only what changed over Remote Desktop (new angle on a usable window over RDP: redraw only changed rows so the link carries less)

## 2026-10-16

- Where new output began (a scrollback line marks where unseen output starts when you return to a pane; one key jumps there)
- Not really waiting? One click clears it (a false question ring is cleared from its sidebar row and logged)
- A restart you can trust before you click it (before Restart to update, say which sessions will come back)
- Which panes came back (new angle on marking panes that will not come back: after a restart each pane shows reconnected or new shell)
- Busy but silent (a busy pane with no output for ten minutes gets a "stuck?" mark in the sidebar)
- Restart in place (an update restarts only the window process; panes keep live sessions and redraw where they were)

## 2026-10-17

- Click an error, land on the line (a compiler/test file:line:col in pane output opens the code viewer at that line, highlighted)
- Every sidebar row shows its latest line (the pane's last printed line, dimmed, under its name)
- Do not let the PC sleep mid-job (keep Windows awake while any pane is busy, shown as a moon in the sidebar)
- Even out the whole window (new angle on evening out a divider: every pane in the window to equal size, again to restore)
- A huge paste cannot freeze the window (new angle on the paste preview: a big paste streams with progress, Esc stops it)
- Typing never waits on a save (session/layout saves fully off the input path, a slow disk delays a save, never a keystroke)

## 2026-10-18

- Copy a file in Explorer, paste its path (Ctrl+C on a file in File Explorer, paste into a pane, get its quoted full path)
- See the size while you drag (a divider drag or window resize shows each pane's columns x rows)
- Pinch to zoom on a touch screen (pinch changes a pane's text size; two-finger swipe scrolls smoothly)
- The emoji panel types into the pane (Win+. picks land in the shell as typed text)
- This pane's environment, in a side pane (a searchable list of the pane's environment variables)
- One pane cannot eat all your memory (a per-pane scrollback memory ceiling, with a sidebar note when it trims)
- A huge diff opens on its first screen (diff pane shows the first changed file at once and fills in as you scroll)

## 2026-10-20

- Peek at a folded pane (hovering a stacked-row strip shows a live preview without sliding the pane in)
- A folded pane tells you when it finishes (new angle on busy glow: a strip carries the busy light and lights up on finish or a question)
- Middle-click a strip to close it (like a browser tab, with the busy-pane confirmation)
- The focus glow in your Windows accent colour (focus glow and busy light follow the Windows accent setting, live)
- Respect Windows Focus sessions (new angle on a quiet hour: alerts wait as badges during Focus, show when it ends)
- Warn before a sign-in runs out (account menu warns a day before the Ghoztty sign-in expires and offers renewal)

## 2026-10-21

- Drag a strip to unfold it (drag a folded stacked-row strip toward the middle; the pane opens at the dropped width)
- A restart keeps your reading place (new angle on resizing keeping your line: after an update or reboot each pane returns scrolled where you were reading)
- Step through folded panes from the keyboard (one key slides the next folded pane in a row on show, Alt+Tab-style)
- Rename a pane from its strip (double-click a folded strip's title to rename in place)
- Folded panes cost nothing while idle (a folded pane stops drawing and rewrapping)
- A folded pane slides back in instantly (keeps its last picture while folded, so unfolding never waits on a redraw)

## 2026-10-22

- A strip shows the pane's last line (a folded strip's title is followed by the last line the pane printed)
- Keep this pane on show (mark a pane so a stacked row folds every other pane before it)
- Drop a folder on a pane's edge (new angle on drop-a-file-for-its-path: dropping a folder on an edge opens a split with a shell in that folder)
- A stuck program never freezes the window (a program that stops reading output stalls only its pane, which says so)
- The first key after the PC wakes is instant (panes repaint their last frame at once after sleep and catch up in the background)

## 2026-10-23

- Flip through a folder of pictures (arrow keys in an image pane step to the previous/next picture in the same folder)
- See what changed in a picture (a branch diff shows a changed image old and new side by side with a slider)
- Phone photos stand the right way up (image pane honours camera rotation; one key turns a quarter turn)
- The palette flags commands that interrupt you (restart, close-all, sign-out marked and sorted below safe matches)
- Uninstall asks what to keep (settings and saved sessions kept or removed; nothing else left behind)
- A huge picture opens at once (screen-sized version first, full detail as you zoom)

## 2026-10-24

- See the fold coming (while dragging a divider, the pane about to fold shows its strip outline before release)
- Animations follow your Windows setting (with Animation effects off, folds, slides and the busy light snap instead of moving)
- Unfold the whole row back as it was (one key restores every folded pane in a row to its pre-fold width)
- A cancelled update picks up where it stopped (resumable update download after Cancel or a dropped connection)
- Turn a portable copy into a real install (portable menu offers Install Ghoztty, carrying settings and saved sessions)
- Slides keep up on a big screen (fold/unfold paints at the monitor refresh rate with several 4K panes)

## 2026-10-25

- Tick off files as you review a diff (mark a diff file reviewed, it folds away, the list counts what is left, the mark holds until the file changes)
- Session cards show what was last on screen (the chooser's saved-session cards show their last two lines of output)
- Go back to the release before (About offers a one-click reinstall of the previous version, sessions intact)
- A pane says who opened it (a script- or agent-opened pane names its opener in the banner for a few seconds; click jumps back)
- Typing through an animation is never lost (keys typed during a fold, slide or resize arrive in order in the caret's pane)
- Idle windows cost nothing (a window with no output and no pointer stops repainting until something changes)

## 2026-10-26

- Choose a pane's colour yourself (right-click a sidebar icon to pick its hue; the colour stays with the pane across restarts)
- Updates wait for your work to finish (an accepted update holds until busy panes go idle and names the pane it is waiting for)
- A folded strip says what it is running (a pane folded into its strip shows the running command and a busy shine)
- Send a pane to another window from the sidebar (new angle on moving panes between windows: drag an all-windows row onto another window's heading)
- Glides keep their pace while output pours (fold and slide stay smooth beside a pane printing a fast build log)
- A drag can never strand a pane (an interrupted drag - lock, Alt+Tab, pointer lost - glides the pane back to where it started)

## 2026-10-27

- A new window in a project starts in that project (a project group's + opens in its folder with the same shell flavour its panes use)
- Find any pane by typing (type with the sidebar focused to narrow the list by name or folder; Enter jumps there)
- See which panes printed while you were away (an unread-output dot on a sidebar row, cleared on focus)
- Gather a project's panes into one window (project group "Bring together" moves its scattered panes into one window)
- The all-windows list stays instant with fifty windows (only on-screen rows drawn; open and scroll stay smooth)
- A + that cannot do what you asked says why (missing project folder: open in home and say where it looked)

## 2026-10-28

- A failed command marks its row (red mark on a pane's sidebar row when its last command fails, cleared on focus)
- Lay out a project's windows in one click (project group "Side by side" tiles its maximized windows across the screen)
- New windows open on the screen you are using (maximize on the monitor holding the window you came from)
- An update that will not start puts the old version back (automatic rollback when the new version fails to open, with a note in the window)
- A maximized window appears at full size (first frame already full-screen, no start-small-then-jump)

## 2026-10-29

- Know when your report is fixed (new angle on release notes: an update that carries a fix for something you reported says so in one line in the window)
- Show me that glitch (one key saves the last two seconds of the window as a clip with frame timings, for a report)
- Choose how often updates are offered (as they ship / once a day / once a week)
- An update that runs slower says so (folds and drags measured against the last version; a note offers the previous release)
- Smooth on both monitors (glides switch to the refresh rate of the screen a window moves onto, no stutter crossing)
- Windows you are not watching skip the animation (covered or minimized windows finish folds and slides in one step)

## 2026-10-30

- See the size while you drag (columns x rows badge on each pane during a divider or window-edge drag, catching at 80 and 120 columns)
- Hold my place while output keeps coming (scrolled-up view stays still in a busy pane; an "N new lines" chip jumps back)
- Dividers line up on their own (new angle on snapping dividers: a mouse-dragged divider snaps into line with a neighbouring split's divider)
- What Ghoztty itself is using (new angle on the per-pane readout: the app's own memory per window and pane, a window holding too much is marked)
- Closing things makes the app lighter, and you can see it (closed window/split memory returns within seconds; About shows the total drop)

## 2026-10-31

- Resize to a size you name (right-click a window edge, type 120x40 or pick a recent size; the window snaps to exactly that many columns and rows)
- Keep this pane's width when the window resizes (lock a pane's width; only the other panes absorb a window resize)
- How long since this pane printed anything (a "quiet 12m" note on the title strip and on folded blades)
- Drag a pane's name to swap two panes (drop a title strip on another pane; they trade places, keeping sizes)
- Smooth on a busy machine (under heavy system load, Ghoztty cuts its own animation work first so typing never waits)
- The window resizes at the speed of your screen (new angle on smooth resizes: a 120 Hz promise, and About reports late frames in your last resize)

## 2026-11-01

- See which of your coding agents know Ghoztty (a palette page listing every agent, whether its Ghoztty skill is installed and current; one button installs or updates)
- Make your own words clickable (user-defined patterns like T1234 or JIRA-88 become links to a tracker in every pane)
- A comfortable reading width in a wide pane (text wraps at a chosen width and sits centred in a very wide pane)
- Agent panes show how much room they have left (a context-fullness meter on an agent pane's strip, when the agent reports it)
- Typing never waits for a resize (keystrokes and output keep full speed during a window-edge or divider drag)
- "That felt slow" captures the last ten seconds (new angle on the slowness readout: a palette command saves the timing of what just happened into a feedback report)

## 2026-11-02

- A banner's history on hover (hover a pane banner to see its last ten statuses with times)
- Fold a banner down to a dot (a banner shrinks to a coloured dot on the strip that changes with the status)
- Dividers that work with a finger or a pen (wider grab areas and long-press menus on touch and pen)
- Choose a light resize (an outline-only drag setting for slow or remote machines; panes resize once on release)
- Keeps going through a graphics driver update or a dock change (no blank flash or restart when the GPU changes under the app)
- Sharp the moment a window crosses monitors (re-render at the new scale before the window lands)

## 2026-11-03

- Bring a whole group to the front (clicking a sidebar group header raises all its windows together, a per-project switch in place of Spaces)
- A count of waiting agents on the taskbar (new angle on pane notifications: taskbar button counts panes waiting on a question; click goes to the longest-waiting)
- A sidebar group's colour carries onto its windows (new angle on per-project identity: the user-chosen group colour tints its windows' tab strip)
- A resize shows the size it will land on (cols x rows label during divider and edge drags, soft snap at 80/120 columns)
- One stuck window cannot take the others with it (sidebar and other windows keep working; the stuck one is marked not responding with a restart action)
- Opens before you finish the keystroke (a start-up budget for the first prompt, with the last launch time in About)

## 2026-11-04

- Try a setting before you keep it (font/opacity/theme changes apply with Keep / Undo and a 15-second auto-revert, like a Windows display change)
- "What setting is this?" on right-click (right-click padding, cursor, tab or divider opens the exact Settings row that controls it)
- A project can bring its own look (a small per-folder Ghoztty file sets colours and a title prefix while a pane is in that folder)
- The shortcut guide warns about clashes (marks chords Windows or another running app already takes, offers a free alternative)
- A bad line in your config never stops the app (everything else loads; a banner names the line with a Fix in Settings button)
- A settings change repaints once, with no flash (theme or font switch redraws every window in a single frame)

## 2026-11-05

- Shortcuts reach your program when it wants them (first press of a chord Ghoztty and the pane's program both claim offers to send it to the program; remembered per program)
- Drag a pane to a window you cannot see (hovering a dragged pane over a sidebar row or taskbar button brings that window forward for the drop)
- Settings understands plain words (search "bigger text", "see-through", "stop beeping" finds the right setting)
- A copy that fails says so (clipboard held by another app: retry briefly, then name the holder instead of silently copying nothing)
- Moving a pane keeps everything it carries (program, scrollback, banner, zoom and session identity survive a cross-window move; the drop card warns if not)

## 2026-11-06

- Click a past command to run it again (click an earlier prompt line in scrollback; the command lands at the current prompt to edit or run)
- Talk to your agent (Windows voice typing, Win+H, types into the pane with a listening chip on the pane)
- Bring back what Clear wiped (cls / Ctrl+L keeps the cleared screen in scrollback behind a "cleared at" line)
- A chime when the agent is done (optional sound when a busy pane finishes or asks a question, via Windows sound settings)
- Save a pane's output to a file (right-click Save output: whole scrollback or the last command's output to a text file)
- Smooth for the people watching your screen share (animations paced to what a Teams/Zoom share can carry while sharing)

## 2026-11-07

- Line up the next command (type the next command while one runs; it waits in a chip and runs when the first ends, or only if it succeeded)
- Continue on your other PC (pane menu "Continue on..." opens the same live session on another signed-in machine)
- Open this link on your phone (right-click a link shows a QR code card)
- A pasted key stays hidden (new angle on secret redaction: pasted API keys/passwords show as dots on the live screen and in scrollback)
- Quiet while you focus (new angle on the demo quiet mode: Windows Focus / Do not disturb holds toasts and chimes, then one summary card)
- Stays light after days open (memory of a long-open window stays flat; Settings shows the number)

## 2026-11-08

- Pop a pane out on top (picture-in-picture: any pane floats above other apps in a small always-on-top window; click to return it to the layout)
- Run the line you selected (select a command in a viewer README or another pane's output; one key puts it at the neighbouring pane's prompt)
- Read only what is new (new angle on the unread-output dot: a faint "you were here" line inside the pane where the screen ended when you last looked)
- The taskbar preview shows your panes (new angle on taskbar badges: the hover preview maps each window's panes, names and busy/waiting state; click a pane to jump)
- Share a selection the Windows way (right-click Share sends selected text, with its command, through the Windows share panel)
- Many saved sessions never slow the first window (restore brings up the opened window's prompt first, the rest behind it without stalling typing)

## 2026-11-09

- Back in a second after a crash (new angle on crash restore: automatic relaunch re-attaches every live session, no prompt)
- The mouse's side buttons step back (back/forward mouse buttons move between earlier commands in a terminal pane and pages in a viewer pane)
- Status you can read without colour (busy/done/failed distinguished by shape as well as colour in the sidebar)
- Scroll two panes together (new angle on comparing panes: link two live panes so they scroll as one)
- A graphics driver fault costs one window, not all of them (the faulting window falls back to safe drawing; others carry on)

## 2026-11-10

- Tell me when it says this (watch a pane for a chosen phrase such as "listening on"; toast plus a lit sidebar row when it prints)
- Click an error, land on the line (new angle on clickable file paths: path:line:col in compiler output opens the editor at that line and column)
- A long line you can read (a very long single line shows folded with a character-count chip; unfold in place or open formatted in a side pane)
- Fold any command's output by hand (new angle on folding enormous output: a click beside any command folds its output to one line)
- A full disk cannot cost you your layout (saves are whole-or-nothing; a full disk keeps the last good layout and shows a saving-paused banner)
- A giant log opens at once (a multi-gigabyte log in a side pane shows its first screen immediately and is searchable while it loads)

## 2026-11-11

- Run it again after a restart (new angle on reboot-aware restore: the restored pane names the command it was running, one click re-runs it in the same folder)
- Stop a program that ignores Ctrl+C (a second Ctrl+C within a second offers to end the program and its children, keeping the shell)
- Undo a clear (one key brings back what a clear-screen wiped, in place)
- Select a column (Alt+drag rectangular selection for copying one column of tabular output)
- A table you can sort (table-shaped output or a CSV opens in a side pane as a sortable, filterable grid)
- Paste a path that fits this pane (new angle on WSL path translation: Windows and WSL paths translate and quote at paste time for the pane's shell)

## 2026-11-12

- Double-click picks the whole thing (double-click selects a whole path, URL, GUID or IP address instead of stopping at a slash or dash)
- A folder that is gone never holds up a new pane (a split whose folder is on an unreachable network drive opens at once in home with one line naming the folder)
- Keep my splits when Windows snaps the window (divider positions come back exactly after a Snap and unsnap)
- Mark where the PC slept (a faint "PC asleep 2h 10m" line in the scrollback where the machine slept)
- A pane waiting on you reaches your phone (a waiting pane on a locked PC shows its question through Windows Phone Link)
- Paste into a slow remote never drops a character (new angle on the huge-paste idea: a long paste into SSH/serial is paced to what the far end accepts)

## 2026-11-13

- Type before the shell is ready, and lose nothing (keys typed in a new pane's first second are held and delivered to the prompt in order)
- Bring your Windows Terminal setup with you (first-run import of Windows Terminal profiles: shells, starting folders, colour scheme, font)
- A link opens in the browser profile it belongs to (new angle on choosing where a link opens: a per-folder rule picks the Edge work or personal profile)
- Typing stays first in line when the PC is busy (input handling runs ahead of background work while every core is pinned)
- The first window reuses yesterday's glyphs (the glyph cache for your font size persisted to disk, so the first frame after a restart is sharp at once)

## 2026-11-14

- Windows Magnifier follows your typing (the zoomed view tracks the terminal cursor as you type, as it does in Notepad)
- A secret you copy stays off your other PCs (a copied key, token or password is kept out of Windows clipboard history and cloud sync)
- The touch keyboard comes up on a tablet (tapping a pane on a touch screen opens the docked Windows touch keyboard without covering the prompt)
- The terminal warms with Night light (text and bright viewer pages ease warmer when Windows Night light turns on)
- A private pane that opens with Windows Hello (a pane marked private blurs when the PC locks or you step away; face or fingerprint brings it back)
- A font you just installed shows up at once (the font list picks up newly installed fonts without a restart)

## 2026-11-15

- Ghoztty steps back when your PC runs short of memory (on the Windows low-memory signal, hidden/stashed panes and background viewers drop their caches first)
- Ghoztty reads as one app in Task Manager (one group, each pane's shell named by its pane title)
- A tab you come back to is there on the first frame (a background tab that gave its memory back shows its last picture at once, then catches up)
- A long path in the output still opens (clicking a path past the 260-character limit opens like any other)
- Each release says what it costs (What's New shows the release's measured memory and thread numbers against the last one)
- A slow week cannot creep in unnoticed (the app compares idle CPU and memory with its own past numbers after an update and offers a short report)

## 2026-11-16

- A remote window tells you when the link is slow (the connection pill reads "slow link" with the delay once round trips pass a few hundred ms)
- Restore names what it could not bring back (one quiet line after a restart listing panes that did not return - machine offline, folder gone - with Retry)
- Jump between your commands in PowerShell too (prompt-to-prompt chord in pwsh panes, as in fully integrated shells)
- Give a workspace a name and a colour (single-window mode's sidebar workspaces carry a user-chosen name and colour)
- An update never drops a live session (a release's new session agent takes over running shells without a reconnect)

## 2026-11-17

- See every workspace at once (one key lays out every single-window workspace as live tiles; click to switch)
- Flip back to the workspace you just left (one chord toggles between the last two workspaces)
- Turn on single-window mode without restarting (the setting folds open windows into workspaces live, and spreads them back out)
- Send a pane to another workspace from the keyboard (new angle on the pane-drag ideas: "Move pane to workspace..." by name, for one-window mode where the target is never on screen)
- Switching stays instant with many workspaces, and each release proves it (a release measures a switch with twenty workspaces and refuses a regression)
- Undocking never scrambles a hidden workspace (parked workspaces are re-laid for a new screen size or scale before they are shown)

## 2026-11-18

- Pop a workspace out into its own window (single-window mode: lift one workspace into a real window for a second monitor, fold it back in later)
- Hold the view still while output pours in (scrolling up pins the view while the program prints; a "N new lines" pill catches you up)
- See how long a pane has been quiet (tab and sidebar tile hover reads "quiet for 14 min" / "printing now")
- Start a new workspace in this folder (pane context menu: "New workspace here")
- Dumping a big log doesn't spin up the fans (output floods travel in large chunks end to end)
- The session service sleeps when nothing is printing (zero wakeups a second with no session output)
- A release can't make idle Ghoztty heavier (new angle on "each release says what it costs": the daily publish measures idle CPU and memory and holds back a regression)

## 2026-11-19

- A pane that cannot start shows the way out (new angle on "restore names what it could not bring back": a plain message with Retry and "Open a fresh shell here" inside the failed pane, never a raw error code)
- Copy a pane as a command (right-click gives the one ghoztty line that recreates the pane: folder, shell, name, place)
- Keys you type while a pane starts are kept (typing into a pane before its shell is ready is held and delivered once it is)
- The session service never falls behind the app (new angle on "an update never drops a live session": the app checks the running service build after an update and finishes or explains an unfinished hand-over)
- Relaunch is as quick as a new window, and each release proves it (new angle on "rehearse the restart": quit-and-reopen with kept sessions timed per release, a slower one held back)
- Every "in progress" has a clock (any update, hand-over or restore reported as underway gets a time limit and a plain note when it overruns)

## 2026-11-20

- A moved shortcut tells you where it went (after an update moves a chord, pressing the old one shows a note naming the new one for a few weeks)
- Take a session back with one click (new angle on "this shell is open in another window": the window that lost its session gets a Take it back button beside the notice)
- Quitting says what keeps running (closing the last window names how many sessions keep running and how many will end)
- Settings say when a change takes effect, and offer the restart (next-launch settings are marked as you change them, with Restart now that brings panes back)
- A busy PC never makes relaunch fail (new angle on "a pane that cannot start shows the way out": session waits stretch under load and retry once before any pane shows an error)
- Many panes restore visible-first (with many kept panes, the on-screen ones come back first and the rest follow)

## 2026-11-21

- Copy everything a bug report needs (one "Copy details" button in About and Help: version, session service build, Windows version, scales, GPU, pane and session counts)
- Choose which sessions a restart ends (new angle on "quitting says what keeps running": Restart Ghoztty and Background Sessions lists running shells with a tick box each)
- Jump to a hero tile by number (holding Alt numbers the preview cards; Alt+number brings that pane forward)
- A window goes back to its screen when you plug it back in (windows forced off a disconnected monitor return to it, same place and size, when it reconnects)
- An update puts every window back where it was (after the in-app update restart, each window reopens on the same monitor, size and maximized state)
- A settings change lands in one smooth frame (a font or theme change repaints each window once, no flash, however many panes)
- Closing a picture or document never freezes the window (a viewer still reading a big file is released in the background)

## 2026-11-22

- A pane that will not close tells you why (when exit or close leaves the pane open, a note names what holds it and offers Close anyway)
- A pane that closes by itself leaves a note (a pane that vanished without you closing it shows, for a few seconds, which program ended, how, and a Reopen button)
- Your Ghoztty setup follows you into Linux (the Linux Ghoztty in WSL reads the same settings, theme and shortcuts as the Windows app)
- An update proves it can open a pane before it takes over (the new version opens a pane and runs a command first; on failure you stay on the working version)
- A busy session service never slows your typing (new angle on "typing never waits": keys echo within a frame even when the session service is slow)
- The same script drives Ghoztty on every platform (a ghoztty CLI script runs unchanged on Windows, Mac and Linux, proven by one shared script per release)

## 2026-11-23

- A diff takes you back to where you were in each file (returning to a file in a diff pane lands on the change you last read, not its top)
- The focused pane turns solid on a see-through window (new angle on readable glass: the pane you type in goes opaque, the others stay translucent)
- Press and hold to see a picture's last save (an image pane that reloads on save shows the previous version while a key is held)
- A ghoztty:// link says which pane it opens (new angle on hover cards: names the pane and window, or says it is gone and offers a fresh one)
- Updated hook scripts say what changed (when Ghoztty refreshes agent hook scripts on start, a note names them and offers the difference)
- Carry Ghoztty on a USB stick (a portable copy keeps settings and saved sessions in its own folder and leaves the host PC untouched)
- Signing in never opens a window twice (relay windows replayed on sign-in focus any that are already open instead of duplicating them)

## 2026-11-24

- A link a program broke across lines still opens whole (a URL a TUI hard-wrapped with real line breaks opens as one link from any part)
- Keys you type never land in a pane a script just focused (typing in flight when a script moves focus keeps going to the pane you were typing in)
- A font picker that shows your own screen (Settings previews each font on the pane's real last lines, box drawing and ligatures included)
- Paste it again from a short list (a chord lists the last twenty things pasted into any pane, secrets left out)
- Settings follows your own edits (a hand edit of the config file while Settings is open updates the window and points at the changed line)
- Choose what a dropped file becomes (new angle on drag-and-drop: Shift+drop offers path, an @path agent mention, or the file's text)
- Opening and closing panes all day leaves the session service light (new angle on "stays light after days open": the background service, measured per release over a thousand open/close cycles)

## 2026-11-25

- See what you missed while the link was down (new angle on remote panes that reconnect visibly: the pane's history marks where the connection dropped and came back, with the time away, and flags output that arrived in between)
- Updates that change nothing you would see wait quietly (new angle on holding an update: a release carrying only test or Linux work rides along with the next Windows-visible one instead of being offered alone)
- A page from another machine says whose localhost it is (a viewer showing a page fetched through another machine leads its address bar with that machine's name)
- A new window opens on the screen your pointer is on (new windows from the keyboard or a script land on the monitor you are working on)
- A page from another machine reloads from what it already has (unchanged pictures and scripts of a remote page are kept on this PC, so a reload over a slow link fetches only what changed)

## 2026-11-26

- A WSL pane that is still waking says so (a cold-starting distro shows "Starting Ubuntu..." with the seconds counting, instead of a black pane you cannot tell from a broken one)
- Same folder, other side (one key opens a split beside a WSL pane on PowerShell in the same folder, path translated, and back again)
- The shell menu puts your favourites first (the new-tab chevron orders shells by use, and + can be set to open the shell you picked last)
- Make it my default, right from the menu (each shell in the new-tab menu carries "Use as default")
- Closing a distro's last pane can give its memory back (a quiet offer to shut that WSL distro down when its last pane closes)
- Windows you put away give their memory back (new angle on idle windows cost nothing: a window minimized or covered for minutes releases its drawing buffers and graphics memory, redraws on return)
- A slow-starting shell shows where the time went (a pane that takes over a second to reach its prompt says why in its header tooltip, e.g. the PowerShell profile's load time)

## 2026-11-27

- Every pane shows how old its shell is (hovering a pane's header says "bash, started 12 s ago" or "re-attached, running since 09:14", so a fresh shell and a reused one are told apart at a glance)
- The tab names the program, not only the title (while a shell runs vim, a test run or an agent, the tab shows that program's name with a small mark, and returns to the folder when it exits)
- Reopen this whole window on another shell (new angle on Restart Pane with Shell: one command rebuilds every split of the window on WSL or PowerShell, each in its translated folder)
- The new-tab menu shows which distros are awake (a running distro carries a dot, so you know which choice opens at once)
- Old copies clean up after themselves (an update keeps only the last two app versions and says how much space it freed)
- Opening the app never waits on the network (with no network or a sleeping network drive the window opens at once; sign-in and update checks catch up afterwards)

## 2026-11-28

- A new tab in a folder you were just in (the + menu lists the last five folders your panes worked in, any shell, WSL paths translated; one click opens a tab there)
- Name a split as you make it (right after Ctrl+D a small field on the new pane's header takes a name; Enter keeps it, Esc skips)
- Every sidebar action from the keyboard (rename, move, stash and close a sidebar row without the mouse, with a clear focus ring)
- An update you accept installs when you quit ("Update when I'm done": nothing restarts under you; the update goes in when the last window closes)
- A tab switch costs nothing when nothing changed (switching windows no longer redraws every pane or takes back memory an idle pane released)
- A busy remote page cannot hold up your remote typing (new angle on typing staying first: a big page from another machine travels behind your keystrokes on the same link)

## 2026-11-29

- Paste a Windows path into a WSL pane and it arrives as a Linux path (C:\Users\you\repo pasted or dropped into bash lands as /mnt/c/Users/you/repo, quoted for that shell; Ctrl+Shift+V pastes it verbatim)
- See which keys go to the program right now (holding Ctrl while a full-screen program runs shows which Ctrl shortcuts Ghoztty keeps and which the program gets)
- Scroll the pane under the pointer (the wheel scrolls whichever pane it is over without moving focus off the pane you are typing in)
- Shortcuts that fit your keyboard (on German or French layouts the shortcut guide shows your keyboard's own keys, and shortcuts built on [ or \ move to reachable keys)
- Updates that download only what changed (a daily release replaces only changed files, so a 40 MB download becomes a few MB)
- A full disk never costs you your session (on low disk the saved layout keeps its last good copy instead of a broken one, and a notice says why)

## 2026-11-30

- When WSL stops answering, one button brings it back (a WSL pane says "Linux isn't answering" with a Restart Linux button behind one admin prompt, then reopens your WSL panes in their folders)
- A pane too narrow to read folds itself (on a smaller screen a pane squeezed under about 40 columns folds into a strip instead of wrapping; dragging back unfolds it at its old width)
- Take back a paste you have not sent (Ctrl+Z right after a paste removes exactly the pasted text while the line is still unsent)
- Focus follows the pointer, if you want it (opt-in: resting the pointer on a pane makes it the typing pane; a drag across panes never moves focus)
- Ghoztty says when Windows is the slow part (the Activity Monitor names a stutter caused by the compositor or graphics driver falling behind, so you know which update fixes it)

## 2026-12-01

- A pane frozen by Ctrl+S says so (an XOFF-paused pane shows "Output paused (Ctrl+S). Press Ctrl+Q to resume", cleared when output flows again)
- Drag a file path out of the pane (a path printed in the pane drags onto Explorer, an email or a chat as the real file)
- Run a selected command in a new split (select a command in output, right-click "Run in a new split" in the same folder)
- Status marks that do not rely on colour (busy, waiting and failed marks get distinct shapes, plus a colour-blind-safe palette option)
- A typing-delay number you can see (the Activity Monitor shows key-press-to-screen time for the pane you type in)

## 2026-12-02

- A pane whose folder was deleted says so (the header strikes through a path that no longer exists; one click moves the shell to the nearest folder that does)
- A finished shell leaves a clear ending (an exited shell says "Exited with code 1 at 14:02"; Enter starts a fresh shell in the same folder, Ctrl+W closes)
- Moving between screens never blurs the text (a window dragged to a monitor at another scale redraws sharp on arrival and keeps each pane's column count)
- A paste lands where you are looking (a paste just after focus moved outlines the pane that received it)
- A memory limit for history that you set (one cap on all panes' scrollback memory; idle panes' oldest history trims first, marked where it was cut)

## 2026-12-03

- Open where there is room (the machine chooser offers "the quietest machine" first, from its live CPU and memory readings; one key opens there)
- A new window on another machine starts in the matching folder (opening a remote window from a project pane offers the same project on the target)
- A struggling machine says so on its windows (the machine pill turns amber and shows the number when a remote machine's CPU or memory is pinned)
- Call your machines what you call them (a short name set in the chooser shows on the pill, the window title and Alt+Tab)
- A graphics reset leaves a receipt (new angle on the driver-reset ideas: one quiet line says the display driver restarted and nothing was lost)

## 2026-12-04

- A document being rewritten shows you where (a viewer keeps your place when an agent rewrites the file and tints the changed sections, with a chip that jumps between them)
- The viewer remembers where you were reading (reopening a document returns to the paragraph you left, across restarts)
- Read two documents in step (two side-by-side viewers scroll together with one key)
- Pages follow Windows' light and dark switch (markdown and local pages re-theme live with no reload or lost scroll)
- Zoom a web page, and it stays zoomed (new angle on pinch to zoom: Ctrl+wheel or pinch zooms the viewer page, remembered per site or file)
- Twenty panes for the memory of five (panes on one font share glyph images and shaders; the Activity Monitor shows each pane's cost)

## 2026-12-05

- Queue the next command while this one runs (type into a busy pane; the command waits as a dimmed line and starts when the prompt returns, Esc takes it back)
- Copy from a web page as markdown (a selection in a viewer page copies headings, links and code blocks as markdown)
- Duplicate a pane, command and all ("split like this" opens the same folder and shell with the same command typed, waiting for Enter)
- Hear when a long command finishes (new angle on screen-reader support: a pane out of view announces a long command's end, exit code and duration)
- An update that checks itself, and steps back (new angle on going back to the release before: a post-update self-check that returns to the previous version on failure and says why)
- Low memory trims Ghoztty before Windows kills anything (idle panes release graphics and oldest history under memory pressure, with one line saying what was freed)

## 2026-12-06

- Open a command's output as a document (right-click a command's output; it opens in a viewer pane, searchable and foldable, kept after the history scrolls it away)
- Rerun when I save (right-click a command, "run again when files here change"; an eye on the sidebar row, Esc stops it)
- See exactly what a crash report sends (new angle on the crash report that files itself: "show me" opens the report in a viewer with removed parts marked)
- A frozen app comes back with every session (new angle on coming back after a crash: a frozen window restarts itself, re-attaches every session, and says it froze and when)
- A freeze tells you what froze (the launch after a hang names the part that stopped and whether a newer release fixes it)

## 2026-12-07

- Click a path printed before you changed folder (a relative path in old output opens from the folder the command ran in, not the current one)
- Why does it work in that pane? Compare two environments (new angle on this pane's environment in a side pane: two panes, only the variables that differ)
- Back to the folder I was just in (Alt+Left/Right walk the pane's folder history like Explorer's back button)
- Where the time went in this output (the scrollbar marks the pauses inside a long command's output; click to land on the line it waited after)
- Try the new version in one window first (new angle on seeing an update before you take it: side-by-side keeps both versions, so one window opens on the new one)
- The first launch after an update is as fast as any other (new angle on a pre-warmed first window: the unpacked update reads its own files in the background so a virus scan never lands on the first click)

## 2026-12-08

- Updates when it suits you (choose when update offers appear: at once, once a day at a set time, or next launch; a release fixing something you reported still offers at once)
- Follow a log file in a viewer pane (a `.log` viewer keeps up with new lines, coloured by level, with a filter box; scroll up to stop following)
- Which pane is flooding? (a pane printing heavily shows a rate chip like "40 MB/s"; hover names the program)
- A missing character says what would show it (hovering a missing-glyph box names the character and an installed font that has it, one click adds it as fallback)
- A new split is ready the instant it opens (one shell kept warm in the background so a split or new tab shows its prompt with no wait)
- Updates wait off a metered connection (an update on a metered network waits or asks before downloading)

## 2026-12-09

- Your selection stays put while output streams (a selection in a still-printing pane stays on the chosen words as new lines arrive; copy gets exactly those)
- Colour codes show their colour (a `#1e90ff` or `rgb(...)` in output gets a small swatch; hover shows it larger with other formats)
- Window edges land on whole cells (window edge drags move in whole character steps, so no empty sliver at the right or bottom)
- Quick look at a path (hover a printed file path and press Space for a popup of its first lines or picture, without opening a pane)
- The first window skips the font scan (the installed-font list is kept between launches and refreshed in the background)

## 2026-12-10

- Every new pane says which shell it opened (a "Command Prompt" / "PowerShell 7" / "Ubuntu" chip for the first second, so a misrouted shell is obvious before you type)
- Alt+Tab shows what each window is doing (a busy window's title leads with the running command and how long, e.g. "npm test · 3m")
- The palette remembers your shell per folder (a shell picked "with shell" in a folder is listed first there next time)
- A window keeps its columns when it changes monitor (moving between a 4K and a 1080p screen keeps the same columns x rows)
- A tab you have not opened for hours costs almost nothing (new angle on low-memory trims: time-based sleeping tabs park graphics memory and move old history to disk)

## 2026-12-12

- Tabs inside a pane show which one printed (new angle on the unread-output dot: a dot or spinner on a background pane-header tab)
- Type to filter the pane's ... menu (the header menu narrows as you type, Enter runs the top match)
- Close the other tabs here (right-click a pane tab: close others / close to the right, busy tabs still ask)
- Scroll the header to switch tabs (mouse wheel over a pane header steps through its tabs)
- The header's folder keeps the useful part (middle-ellipsis keeps the repo name and the last folder)
- Switching tabs in a pane never flashes blank (a tab going behind keeps its last frame for an instant return)

## 2026-12-13

- A crowded tab strip still reaches every tab (a narrow pane's tabs shrink to icons, then a "+3" chevron lists the rest)
- Undo says what it will put back (new angle on layout undo: a short note naming the move Ctrl+Shift+Z just reversed)
- Stack these panes as tabs, or spread them out again (one header-menu command each way)
- Drop a link onto a header to open it there (drag a URL or path from output onto a pane header, it opens as a viewer tab in that place)
- A warning before the disk fills (banner when the sessions/history drive runs low, naming what uses the space)
- Undo history survives a restart (new angle on layout undo: the last few layout moves are saved with the session)

## 2026-12-14

- Hover a pane tab to peek at it (a small live picture of a background pane-header tab on hover)
- A background tab wears its banner's colour (new angle on banner dots: a pane-header tab takes its pane's status colour)
- Pick several tabs and move them together (Ctrl+click pane tabs, then drag the group or close them at once)
- Middle-click a pane tab to close it (new angle on middle-click close: pane-header tabs, busy tabs still ask)
- An update checks for room first (space for the new and old copy before downloading, says how much it needs)
- A web page keeps up when its window changes monitor (a viewer page re-lays out in the same frame on a scale change)

## 2026-12-15

- A dev server's address becomes an Open button (a printed localhost address shows an Open chip on the pane header that opens the page in a viewer beside it)
- Ctrl+Tab goes back to the pane you used last (most-recently-used pane switching, with a short list while Ctrl is held and waiting panes marked)
- Bring back what you just cleared (one key restores output that Ctrl+L or cls wiped, for a minute)
- Old history is kept compressed (scrollback beyond the last few screens held compressed in memory)
- A new tab's shell is already waiting (one spare shell of the default kind kept started, handed over on Ctrl+T)

## 2026-12-16

- A closed pane names what it left running (programs a pane started that outlive it are named in the close note with End it / Keep)
- Long lines wrap at a space, not mid-word (word-boundary soft wrap for prose output on screen; copy keeps the original line)
- Redraw this pane (a header-menu command rebuilds a pane's picture from terminal state without touching the program)
- A web page pane stays signed in for its project (per-project cookie and sign-in storage for viewer panes)
- About says what Ghoztty is running right now (a census line of windows, panes, sessions and helpers, flagging old-version leftovers with End)
- Switching windows in "All in one window" mode is instant (new angle on tabs never flashing blank: each single-window workspace keeps its last picture)

## 2026-12-17

- A link's real address shows when its text says something else (new angle on hovering a link: a printed hyperlink whose text differs from its target shows the real address and flags the mismatch)
- One update prompt for a busy day (new angle on updating quietly: several same-day releases are offered once, at a quiet moment, with merged headlines; only a fix for your own report comes sooner)
- Search Settings (a search box finds any option by what it does and jumps to it, highlighted)
- A program's progress shows on its pane (new angle on taskbar build progress: program-reported progress runs as a thin bar along that pane's header)
- The theme follows the time of day (light by day, dark in the evening at chosen hours, with a fade, independent of the Windows setting)
- Steps aside when another app needs the graphics card (new angle on staying out of a fullscreen game's way: heavy GPU load from any app slows background-pane redraws, the typed-in pane stays full speed)

## 2026-12-18

- Status colours you can tell apart without colour (banner dots, sidebar marks and diff lines also carry a shape; a colour-blind-safe palette in Settings)
- Hover a number to read it another way (Unix time as a date, bytes as MB/GB, hex and decimal; one click copies the converted value)
- Copy lined-up output straight into a spreadsheet (new angle on the sortable table: column-shaped output also copies as cells for Excel)
- Find your text cursor at a glance (a short ring pulses around the text cursor on pane switch or a chord)
- Typing stays crisp while the PC compiles (new angle on glides keeping pace under load: the typed-in pane draws first when the CPU is saturated)

## 2026-12-19

- See what a full-screen program last showed (a chord brings back the last frame of vim, htop or a TUI after it exits)
- Pretty JSON on hover (a one-line JSON blob in output gets a Format button that opens it indented and foldable in a side pane)
- Line up two logs by time (click a timestamp in one pane; other timestamped panes scroll to the same moment)
- Hover a process number to act on it (a printed pid gets a hover card naming the program, with End and Show in Task Manager)
- Type a character by its name (a chord opens a search box: "degree", "em dash", "arrow right" types the character)
- Making a pane wider never stalls on old history (new angle on typing never waiting for a resize: visible screen re-wraps first, scrollback in the background)

## 2026-12-20

- Tell me when the output says it (a per-pane watch word; a matching line lights the pane header and flashes the taskbar button)
- A timer on a pane (remind me in N minutes from the pane header; the header counts down, then the pane flashes)
- Hold the picture, not the program (new angle on the Ctrl+S notice: a key freezes what the pane shows while the program keeps running; release catches up)
- File names in a listing act like links (new angle on dragging a path out: names printed by dir or ls get Open, Show in Explorer, Copy full path)
- Hear the result from across the room (a chord or per-pane setting reads a finished command's last lines aloud through Windows speech)
- Restored windows show their last picture at once (new angle on a workspace keeping its last picture: restored panes show their last frame while sessions reattach)

## 2026-12-21

- When did that line appear? (hover an output line's left edge for the time it arrived; a chord shows a time column for the pane)
- Remote panes notice when the network changes (new angle on visible reconnect: a Wi-Fi switch or VPN coming up reconnects remote panes at once, "network changed")
- A highlighter for output (mark selected output in a colour; marks persist in scrollback, show in the scrollbar, a key jumps between them)
- Keep a window on every virtual desktop (title-bar menu item pins a window to all Windows desktops)
- Nothing draws while the screen is off (new angle on not drawing a covered window: display asleep or PC locked stops frames, one catch-up frame on return)

## 2026-12-22

- Double-click a pane header to fill the window (same gesture as a Windows title bar; toggles hero mode)
- Copy a file in Explorer, paste its path (new angle on drop-a-file-for-its-path: Ctrl+C in Explorer, Ctrl+V in a pane types the quoted full path)
- Caps Lock warning at a password prompt (new angle on the masked-input indicator: a "Caps Lock is on" chip by the caret while input is hidden)
- Fix garbled characters in one click (mojibake in output gets a "show as UTF-8" offer)
- Taskbar previews show which pane needs you (taskbar thumbnails outline a busy or failed pane)
- Gentle white on HDR screens (terminal white held to SDR paper-white on an HDR display)

## 2026-12-23

- Visual Studio's build tools in one click (new-pane menu offers Developer PowerShell for each installed Visual Studio)
- Every button says what it does (hover any chrome button for its name and shortcut, one tooltip style from the shared button)
- An update that has waited too long asks (new angle on "a new build is ready": after a day with no idle moment, the title bar asks once - now or on close)
- Tab through every button in the window (new angle on sidebar keyboard actions: Tab/Shift+Tab through tab strip, pane header and strip buttons with a focus ring; Space presses)
- A busy day is one update, not nine (several releases in a day are offered once as the newest; reported fixes still arrive at once)

## 2026-12-24

- Send a command's output to a side pane (right-click a command's output, "Open beside": a searchable document next to the shell)
- The pane that made room says so (a swept-aside pane's strip shows "made room" briefly; one click swaps which pane folds)
- Look at every pane in a row at once (a chord spreads a crowded row into equal small pictures, folded panes included; click brings only that one out)
- Split to the right, just this once (Alt while splitting opens on the right without changing the left-first default)
- Another app's memory hunger cannot make typing stutter (new angle on low-memory trims: the keystroke path stays resident while another program holds most of the RAM)

## 2026-12-25

- Windows stay where you put them in the sidebar (rows keep their order while titles and status change; drag a row to move it)
- The PC is nearly out of memory, and Ghoztty says who (a title-bar note naming the program holding the most memory when the whole PC runs low)
- "Ran out of memory" instead of a bare exit code (the Process exited notice says the PC ran out of memory and names what held it)
- Pin a window to the top of the sidebar (new angle on pinning: pinned sidebar rows stay first, in pin order)
- A busy title repaints one row, not the whole sidebar (a title change repaints only its sidebar row)
## 2026-12-26

- Jump back to the last workspace (one chord flips between the two most recently used workspaces, Alt+Tab for workspaces)
- Type to find a window (typing with the left nav focused filters rows by title or folder; Enter jumps to the top match)
- See a workspace before you switch to it (hovering a left-nav workspace shows a small live picture of its panes)
- Middle-click a left-nav row to close it (new angle on middle-click to close: browser-tab gesture on sidebar rows, with the busy-pane warning)
- Switching back is instant (the workspace just left keeps its last picture, shown at once on return while panes catch up)

## 2026-12-27

- A workspace says when something inside it needs you (new angle on the taskbar badge: a left-nav workspace row marks a pane that finished, rang the bell, or has Claude waiting)
- Start a workspace from a folder (new angle on dropping a folder: drop on the left nav or "New workspace here" opens a workspace named after it with a shell there)
- Drop a file on a workspace to open it there (new angle on dragging to a hidden window: hovering a file over a left-nav workspace switches to it; drop opens a viewer pane)
- A command that ran out of disk says so (new angle on "ran out of memory": a full-drive build failure gets one line naming the drive and its free space)
- A frozen web page cannot freeze the window (a hung viewer page greys with "Page not responding - Reload" while typing, switching and the fade carry on)

## 2026-12-28

- Jump to a workspace by number (new angle on jumping to a hero tile by number: holding Ctrl+Alt numbers the left-nav workspaces; Ctrl+Alt+1-9 switches)
- Close a workspace, then get it back (new angle on reopening a closed window: closing from the left nav shows "Closed - Undo" for ten seconds, restoring panes, folders and sessions)
- Save a workspace as a starting point (new angle on layout presets: a new workspace from it opens the same panes, folders and commands)
- Keys typed during a switch go to the new workspace (new angle on typing through an animation: keys typed right after a left-nav click land in its focused pane, in order)
- A slow switch tells you its own time (optional "switched in 180 ms" note with copy details, so a report carries the box's real numbers)

## 2026-12-29

- Try a phone width without moving a divider (preview a page at 390 or 768 CSS pixels or a width you type, scaled to fit inside the existing viewer)
- Copy text from a screenshot (select an error message in an image pane and recognise the text on this PC, ready to copy)
- Check the contrast in a screenshot (pick the lettering and background in an image pane to see their contrast ratio and whether it passes for normal or large text)
- Measure a gap in a picture (drag between two edges in a zoomed image and read the distance in original image pixels)
- A save waits for you to finish the form (when a local HTML file changes while you have edits in a form, offer Reload instead of wiping your entries)
- A preview comes back when its server does (keep the last good local preview marked offline during a dev server restart and reopen it when the server answers again)

## 2026-12-30

- Show where the code went (pair a deleted block with its new location across files and highlight edits made during the move)
- Read the whole function (expand a diff change to its enclosing function and collapse it again without leaving the review)
- Make invisible edits legible (name differing tabs, trailing spaces and zero-width characters on otherwise identical diff lines, keeping the original text on copy)
- Find broken local links (list and jump to missing relative links, images and heading anchors in markdown without opening external sites)
- Read just the unchecked items (collect a markdown plan's open checkboxes by section, with a jump back to each item's instructions)
- Keep the table headings in sight (pin the heading row and first column while scrolling a wide markdown table)

## 2026-12-31

- See what a delete would remove (a wildcard delete typed at the prompt shows the match count and first few names before Enter)
- Catch a mistyped command (a not-found error offers the closest real command; one click puts the corrected line on the prompt)
- Look inside a zip without unpacking it (an archive's name opens its file list in a side pane; read one file or drag it out)
- Restore just the ones you need (Restore All lists saved workspaces with folders and a tick box each; unticked ones stay saved)
- Two workspaces, one folder (opening a workspace on a folder already open in another says so and offers to switch there)

## 2027-01-01

- Say who is holding the file (a delete or build that fails on a file in use names the program holding it; one click goes there if it is in a pane)
- Say who has the port (a server that can't start because its port is taken shows what is using it, with go to that pane or stop it after confirming)
- Know it's a permissions problem (new angle on running one command elevated: the failed command itself says it needed administrator rights and offers it)
- Hold Back to see where you've been (press and hold Back in a page pane for a list of visited pages, local files and websites together)
- Say why a page didn't load (server not running, no network or a bad certificate, named in the page pane with the one thing to try)
- The workspace you're about to open is ready (resting the pointer on a left-nav workspace readies its panes so the click shows a finished window)
