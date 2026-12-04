# Resource use

What TilingBud costs per chip and macOS build. Every new macOS build, patch or major, is measured once, as the
behaviors in [macos-compatibility.md](macos-compatibility.md).

## Method

`just resources` (about seven minutes; it quits TilingBud and switches spaces, so the desktop is not usable meanwhile):

- builds Release, signed like Debug so the Accessibility grant applies, and launches it with a configuration of its own
  (`XDG_CONFIG_HOME` points at a temporary directory; the user's `~/.config/TilingBud` stays untouched);
- runs five scenarios, each settling 20 s and measured 60 s: idle with the menu bar per display (`own`), idle with the
  menu bar of the active display (`active`), idle with borders off, an Activity Monitor window moved for 10 s through
  Accessibility, ten space switches through the build's own `tilingbud`;
- reports per scenario CPU seconds per minute, wake-ups per second (idle and interrupt wake-ups of `proc_pid_rusage`),
  the energy impact `top` shows (a relative score, reported but not budgeted) and the memory footprint, headed by macOS
  version, build, SIP state, chip, power source, Low Power Mode, display count and load average, in
  `/tmp/tilingbud_resources.txt`;
- fails when an idle scenario exceeds a budget of the table below for this chip and build.

A budget is the first measurement of a chip and build plus 25 %; changing it later needs a reason in this file.

## Budgets

| Chip | build | scenario | CPU s/min | wake-ups/s | footprint MB |
|---|---|---|---|---|---|
| Apple M3 Ultra | 26A434 | idle, own menu bar | 2.49 | 12.6 | 38 |
| Apple M3 Ultra | 26A434 | idle, active menu bar | 2.96 | 12.8 | 40 |
| Apple M3 Ultra | 26A434 | idle, borders off | 2.73 | 13.4 | 41 |
| Apple M3 Ultra | 26B131 | idle, own menu bar | 0.34 | 0.4 | 43 |
| Apple M3 Ultra | 26B131 | idle, active menu bar | 0.33 | 0.4 | 44 |
| Apple M3 Ultra | 26B131 | idle, borders off | 0.31 | 0.4 | 44 |
