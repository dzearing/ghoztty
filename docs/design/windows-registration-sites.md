# Windows registration sites — what a Ghoztty build may write outside itself

**T1151.** This is the inventory the build-mode isolation rule (T350) never
had. That rule covers **endpoints** — the IPC pipe, the agent pipe, the state
directory — so a debug build cannot drive the user's terminal. It says nothing
about **registrations**: writes to `HKCU`, to the user's profile, or to anything
else the shell acts on for them. Those are invisible to every lane, because a
unit test can see the key name and the command string but never the decision to
write them.

Two real incidents made the class worth enumerating rather than meeting one
site at a time:

- **T1124** — the staging release under `zig-out-release\` rewrote
  `HKCU\Software\Classes\ghoztty\shell\open\command` to a scratch path. For
  days, clicking a `ghoztty://` link would have run a half-built exe.
- **T1146** — the agent autostart `Run` entry had the same shape and a worse
  blast radius, since the entry survives a reboot.

## The rule

> **A build that lives in a source checkout registers nothing.**

The one place that answers "is this exe build output?" is
`src/os/source_checkout.zig` (`inSourceCheckout`) — an exe with a `build.zig`
in any ancestor directory. It lives under `src/os/` rather than under the win32
apprt because the **agent** needs the same answer (`adopt.zig` retires the
user's standalone MSI product), and the agent does not import the apprt;
`src/apprt/win32/source_checkout.zig` re-exports it for the call sites that
already used that name.

Several sites carry a **stricter** gate instead: they act only from the
canonical install directory `%LOCALAPPDATA%\Programs\Ghoztty`
(`install_location.isInstallDir`). That implies the checkout rule — build
output is never the canonical install — so it satisfies this inventory. Which
of the two a site uses is not a matter of taste; the next section is the rule.

## Which gate a self-heal uses (T1213)

The launch-time self-heals ask ONE function,
`install_location.selfHealAllowed(arena, gate, exe_dir)`
(`src/apprt/win32/install_location.zig`), and name the gate they want. Before
T1213 each spelled its own check, and two of them meant "installed in the usual
place" while the other two meant "at least not a scratch build" — with nothing
written down, the next self-heal would have copied whichever neighbour its
author read first.

The deciding question is **who owns the thing being written**:

| Gate | Use it when the write… | Who may write | Sites |
|------|------------------------|---------------|-------|
| `.not_build_output` | **names one exe and replaces what was there** — the last copy launched wins, and launching the copy you want puts it back — or is an offer whose one answer every copy shares | the installed release **and** a portable unpack; never build output, never a copy an archive tool extracted into `%TEMP%` to run it | `url_scheme` (the `ghoztty://` handler), `LocalAgent` (the agent `Run` value), `PathInstaller` (the owned user-PATH entry), `AgentIntegration` (first-run Claude offer) |
| `.installed_release` | **is about the installed release itself** — a write that would accumulate if every copy made it | the installed release only | none since T2169; kept for the next write that genuinely accumulates |

`.not_build_output` is the Mac behavior: the Mac app re-points its
`~/.local/bin/ghoztty` link at whichever bundle launched, refusing only a
temporary location (a mounted DMG, an App Translocation path) and Debug builds.
The Windows temporary locations are an Explorer zip preview
(`%TEMP%\Temp<n>_<name>.zip\`), 7-Zip's `%TEMP%\7zO…\` and WinRAR's
`%TEMP%\Rar$…\` (`install_location.isTemporaryExtraction`), and `PathInstaller`
and `AgentIntegration` refuse a Debug build unless their seam says `force`.

Until T2169 the PATH self-heal and the first-run offer sat behind
`.installed_release`, because the PATH write was an APPEND: every copy would
have added an entry nothing removes, and the earliest one kept winning. T2169
made it ONE owned value instead: the directory written is recorded at
`HKCU\Software\Ghoztty\PathEntry` (`PathEntry-debug` for the debug lineage), the
next launch from another copy drops that recorded entry and writes its own
AHEAD of the installed release's entry, and a launch from the install drops the
recorded entry and leaves the MSI's own. Entries nobody recorded are never
touched. So the copy launched last owns `ghoztty`, as on Mac, and both sites
moved to `.not_build_output`.

The agent's `adopt.zig` cannot import the win32 apprt and asks
`source_checkout.inSourceCheckout` directly; that is the same answer as
`.not_build_output`, and `install_location` computes that gate by calling it.

Three launch-time self-heals spell their escape hatches the same way, on
purpose: `off`/`0` disables, `force` skips every gate, `gate` skips only the
build-mode gate so an acceptance script can prove the LOCATION gate refuses
without anyone launching a release build at the user's endpoints.

## The inventory

Each row is a write that OUTLIVES the process and that the OS, the shell, or
another program reads on the user's behalf. `test\win32\registration-sites.ps1`
asserts that this table covers every such site in the tree, so a new
registration added without a row goes red.

| # | Site | What it writes | Gate | Seam |
|---|------|----------------|------|------|
| 1 | `src/apprt/win32/url_scheme.zig` (`register`) | `HKCU\Software\Classes\ghoztty[-debug]` — the `ghoztty://` protocol handler, `shell\open\command` naming this exe | **location** (`inSourceCheckout`) + build-mode lineage in the class name | `GHOZTTY_URL_SCHEME` |
| 2 | `src/apprt/win32/LocalAgent.zig` (`ensureAutostart` / `writeAutostart`) | `HKCU\...\CurrentVersion\Run` — the agent Windows starts at sign-in | **location** (`inSourceCheckout`) + build-mode (debug uses a lineage-suffixed value name and only under a hook) | `GHOZTTY_AGENT_AUTOSTART` |
| 3 | `src/apprt/win32/PathInstaller.zig` (`ensureOnPath`) | `HKCU\Environment\Path` — the ONE owned entry the `ghoztty` CLI resolves from, re-pointed by the last launch, plus a `WM_SETTINGCHANGE` broadcast; and its record at `HKCU\Software\Ghoztty\PathEntry[-debug]` | **location** (`inSourceCheckout` + temporary extraction) + build-mode (Debug only under `force`) | `GHOZTTY_PATH_SELFHEAL` |
| 4 | `src/apprt/win32/AgentIntegration.zig` (`setupEnabled` → `agent_integration_service.install` → `BannerScriptInstaller`, `HookComponent`, `SkillComponent`) | `%USERPROFILE%\.config\ghoztty\hooks\*.sh` and the coding agent's own hook/skill config under `%USERPROFILE%` | **location** (`inSourceCheckout` + temporary extraction) + build-mode (Debug only under `force`) for the automatic first-run offer | `GHOZTTY_CLAUDE_SETUP` |
| 5 | `src/remote/agent/adopt.zig` (`maybeStart`) | uninstalls the standalone **Ghoztty Agent** MSI product (`msiexec /x`) and rewrites `HKCU\...\Run\GhozttyAgent` | **location** (`inSourceCheckout`) + build-mode — location gate added by T1151 | both `GHOSTTY_ADOPT_INSTALL_DIR` and `GHOSTTY_ADOPT_UNINSTALL_CMD` |

### Deliberately ungated, with the reason

| Site | What it writes | Why no location gate |
|------|----------------|----------------------|
| `src/apprt/win32/AgentIntegrationsDialog.zig`, `src/apprt/win32/ipc_agent_integration.zig` → `agent_integration_service.install` → `src/apprt/win32/BannerScriptInstaller.zig` | the same `%USERPROFILE%` hook/skill files as row 4 | An **explicit user action** (a dialog button, a CLI verb) is a request, not a self-heal, and the files it writes name the stable home paths — never a build directory (T867). A dev build performing it leaves nothing pointing into the checkout. |
| `src/apprt/win32/ArpOrphanSweep.zig` (T2679) | deletes dead `Ghoztty` rows under `HKCU\...\CurrentVersion\Uninstall` (and HKLM where writable) that earlier in-app updates left behind | **Deletes, never writes**: it only removes keys naming a product Windows Installer no longer knows (`arp_orphan.zig` decides), so nothing it leaves can point into a checkout, whichever copy runs it. Build-mode gated: a Debug build sweeps only the identity named by `GHOZTTY_ARP_SWEEP_NAME` under `force`, never the release rows; `GHOZTTY_ARP_SWEEP=0` disables it. |
| `src/apprt/win32/setup_main.zig`, `src/apprt/win32/setup_sbs.zig` (T4157, `Ghoztty-Setup.exe` / `uninstall.exe`) | the side-by-side install's Start-menu shortcut, owned user-PATH entry and Apps and Features row under `HKCU\...\CurrentVersion\Uninstall`; on uninstall, deletes those plus the `Run` value and `ghoztty://` class when they name this root | An **explicit user action**: the user ran the installer or chose Uninstall. Every path it writes names the install root it was told to lay out (`%LOCALAPPDATA%\Programs\Ghoztty` by default), never the setup image's own folder, so a repo build of Setup writes nothing pointing into the checkout. `setup-sbs.ps1` drives it against a sandbox root and a redirected identity. |
| `src/apprt/win32/msi_migrate.zig` (T4164/T4165, MSI to side-by-side conversion) | retires the MSI product (`msiexec /x`, which takes its Start-menu shortcut, PATH entry and Apps and Features row), then writes the side-by-side ones through `setup_sbs`; at every later start of a side-by-side copy `tidyRoot` finishes a placement a `msi-migrate.pending` marker says was interrupted (the same shortcut under `%APPDATA%\...\Start Menu\Programs`, PATH entry and row) and deletes the aside files | Reachable only from the **update path of a copy that IS the root of an installed MSI product** (`productAt`): it lays out that product's own root, never the running image's folder, so it cannot point anything into a checkout. A Debug build refuses the shipping product outright (`refuseProduct`) and its `GHOZTTY_MSI_MIGRATE` entry is Debug-only, for `msi-migrate.ps1`'s sandbox product. |
| `src/remote/agent/msi_ca.zig` | deletes `schtasks /TN GhozttyAgent` and `%APPDATA%\...\Startup\ghoztty-agent.cmd` | Reachable only as an **MSI custom action**, i.e. from inside `msiexec` running an installer package. A repo build cannot enter it. |
| `scripts\go-loop-*.ps1`, `scripts\install-ownership.ps1` and the other repo scripts | the loop's own `HKCU\...\Run` entry and its per-user scheduled task | **Development infrastructure the loop owns**, not the app. These are run deliberately by name; nothing in them is a launch-time self-heal, and none of them is reachable by launching a build. |

### The state directory is a different class

`%LOCALAPPDATA%\ghoztty\*` — `session-layout.json`, `window_memory`,
`viewer_prefs`, `host_defaults`, the WebView2 profile, `updates\`, the log — is
**not** in this inventory. Those are the endpoints T350 already covers: every
one of them is lineage-suffixed (`-debug`) so a debug build has its own, and
nothing outside Ghoztty reads them. A repo **release** build does share the
user's state files, which is one more reason `-Doptimize=Debug` is mandatory
for development builds (`docs/claude/build.md`); it is not a registration and
gating it on location would break the portable and dev-install shapes that are
supposed to keep their own state.

## Which path a registration names (T4119)

A registration is a launch Windows performs LATER, after any number of updates.
Under the side-by-side install (T4088) the running image lives in
`<root>\app-<v>\`, the folder an update stops using and garbage collection
deletes, while a stable launcher of the same name sits at `<root>\`. So the path
written into a registration comes from `internal_os.self_exe.stableExePathAlloc`
(or `stableExeDirPathAlloc(alloc, "<sibling>")` for a sibling such as
`ghoztty.com` or `ghoztty-agent.exe`): the root launcher when it is there, else
the running image. `productExePath*` stays the answer for a launch made NOW (the
on-demand agent spawn starts this build's own agent). Rows 1, 2, 3 and 5 follow
this; `test\win32\sbs-registrations.ps1` proves it on a real side-by-side root.

## When you add a registration

1. Ask the location question at the site with
   `install_location.selfHealAllowed`, choosing the gate by the ownership rule
   above — do not invent a second mechanism, and do not spell a path compare
   or a checkout walk at the site. (The agent, which cannot reach the apprt,
   uses `source_checkout.inSourceCheckout`.)
2. Give it an env seam using the `off` / `force` / `gate` vocabulary, so the
   refusal can be demonstrated without a release build at the user's endpoints.
3. Add a row above.
4. Assert it in `test\win32\registration-sites.ps1` and, if the behavior has
   its own harness, there too.
