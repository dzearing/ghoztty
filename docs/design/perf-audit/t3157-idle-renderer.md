# T3157: every idle renderer wakeup is a cursor blink frame

**Verdict:** the renderer's idle cost is the blinking cursor. It is not a
spurious wake. With `--cursor-style-blink=false` the renderer thread does not
wake at all over a 30 s idle span, and the app drops from 22.6 to 2.5
Mcycles/s. Nothing is presented when nothing changed. T1935's change hash and
T2970's blink-matters gate already hold back frames with identical pixels, and
a blink tick changes the cursor's pixels.

## The A/B

Both runs used the Debug build at HEAD (4cd4dfe12 + this change), one window
with one pane at a cmd prompt, on the hidden test desktop:
`scripts\perf-baseline.ps1 -Build Debug -Phase idle -IdleSeconds 30`. The
display was asleep, so both runs pass `-AllowDisplayOff` and
`-AppEnv GHOZTTY_TEST_NO_OCCLUSION=1`. Without that knob a dark display marks
every window unseen, and the renderer never wakes (`t3157/t3157-idle-before.json`
has no renderer row at all). Because of the asleep display, the driver cycle
counts read high in absolute terms. The difference between the two runs is
what this audit relies on. Raw JSON: `t3157/`.

| group | blink on: wake/s | Mcyc/s | blink off: wake/s | Mcyc/s |
|---|---|---|---|---|
| ghoztty.exe [renderer] | 10.9 | 9.32 | **0** | **0** |
| nvoglv64.dll (GL driver) | 47.2 | 7.27 | 19.1 | 0.47 |
| nvwgf2umx.dll (D3D driver) | 73.0 | 4.35 | 64.9 | 0.99 |
| ghoztty.exe [main] | 8.3 | 1.46 | 7.6 | 0.88 |
| **app total** | 141.8 | **22.63** | 93.9 | **2.53** |

- A 600 ms blink gives 1.67 frames/s. The renderer's 10.9 context switches/s
  come to about 6.5 per blink frame: the timer fire, the wakeup, and the waits
  inside the GL present. They are not separate wakes.
- One blink frame costs about 5.6 Mcycles on the renderer thread in Debug.
  T3111 measured about 3.6 Mcycles in Release. The GL and D3D drivers add
  another ~6.5 Mcycles for each frame. Blinking accounts for about 90% of the
  app's idle cycles.
- The main thread wakes about 8 times a second either way. That rate is the
  250 ms visibility and sidebar polls, and it does not depend on the renderer.

## T4243's question, answered from the same runs

T3119 measured the driver's own floor at about 84 wakeups/s: one nvwgf2umx
thread at about 64/s and two nvoglv64 threads at about 10/s each. It left 43/s
above that floor unattributed. The blink A/B accounts for about 36 of those
43. Turning the blink off takes nvwgf2umx from 73.0 to 64.9/s, which is the
floor. It takes nvoglv64 from 47.2 to 19.1/s, also the floor. The rest is
run-to-run noise around the floor. Per blink frame, the drivers add about 22
wakeups and about 6.5 Mcycles. Caveat: the display was asleep. Presents still
ran, because occlusion was off, but a lit display may change the per-present
driver cost. T4262 measures lit when it profiles the blink frame.

## What is left

The blink is owed: the Mac draws it too, and the setting
`cursor-style-blink` already turns it off. What can still be cut is the cost
of one blink frame. A blink frame currently rebuilds the whole frame and
presents the whole surface. The follow-up task profiles where a blink frame's
cycles go (frame rebuild, GL draw, present) and cheapens it.

## Instrument change

`perf-baseline.ps1 -AppArg --name=value[,...]` passes extra app command-line
arguments for config A/B runs. The arguments are recorded in the JSON as
`parameters.app_args`.
