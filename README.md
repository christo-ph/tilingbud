# TilingBud

[![License: GPL v3](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)
[![Sponsor](https://img.shields.io/badge/sponsor-%E2%9D%A4-ea4aaa?logo=githubsponsors)](https://github.com/sponsors/christo-ph)

A tiling window manager for macOS that works on the real Mission Control spaces, with System Integrity Protection on.
TilingBud lives in the menu bar: it shows your spaces and their windows, arranges the windows of each space by itself,
and moves and focuses windows across spaces and displays. No scripting addition, no SIP changes.

Website and documentation: **[tilingbud.com](https://tilingbud.com)**

## Features

- **Spaces in the menu bar**: one pill per space with the icons of its windows, on every display's menu bar.
- **Layouts per space**: split (columns and rows), main and secondary, stacked, and a scrolling row of columns; or off,
  so a space is left alone. Drag windows to rearrange them.
- **Saved layouts**: keep a space's arrangement and bring its windows back to their places, also after a restart.
- **Windows across spaces and displays**: move, focus and swap windows, switch spaces fast, keep spaces on their display.
- **Mission Control spaces or workspaces**: the real spaces, or workspaces of TilingBud's own on one space per display,
  which switch instantly; recommended from macOS 27.3 on, where macOS moves windows between spaces only by a drag.
- **Rules**: per app or window, send it to a space, float it, keep it on all spaces.
- **Shortcuts**: global key bindings for every command, modes like skhd, apps and shell lines; Caps Lock as Control and
  Escape.
- **Control Bar**: a bar per space with its windows, layout and actions, for the mouse.
- **Window borders** around the focused window.
- **Display profiles**: different settings per display, for example an ultrawide.
- **Signals**: run a shell command when windows, spaces, displays or apps change.
- **Command line**: `tilingbud` controls everything the app can do, with JSON queries for scripts.
- **Plain text settings**: `~/.config/TilingBud/config.toml`, reloaded on change and edited by the Settings window.
- English and German.

Coming from another tool? See the guides for [yabai](https://tilingbud.com/switching/from-yabai/),
[AeroSpace](https://tilingbud.com/switching/from-aerospace/) and
[snapping tools](https://tilingbud.com/switching/from-snapping-tools/), and the
[comparison](https://tilingbud.com/compare/).

## Installing

Download the DMG from [tilingbud.com/download](https://tilingbud.com/download/), open it and drag TilingBud into
Applications. Releases are signed and notarized and update themselves.

With Homebrew, which also installs the `tilingbud` command:

```sh
brew install --cask christo-ph/tap/tilingbud
```

On first launch TilingBud asks for Accessibility (System Settings › Privacy & Security › Accessibility). Screen
Recording is optional and only adds the titles of other apps' windows. The `tilingbud` command is installed from the
app (Settings › Command Line). Step by step: [Install](https://tilingbud.com/getting-started/install/) and
[The first five minutes](https://tilingbud.com/getting-started/first-five-minutes/).

## Usage

Settings live in `~/.config/TilingBud/config.toml`; the Settings window edits the same file. A few lines:

```toml
[tiling]
layout = "bsp"
inner_gap = 8

[[rule]]
app = "Calculator"
float = true
```

```sh
tilingbud space --focus 2
tilingbud window --space 3 --follow
tilingbud query --windows id,app,floating
```

Reference: [configuration](docs/configuration.md) and [command line](docs/cli.md), also on
[tilingbud.com](https://tilingbud.com/reference/configuration/).

## Supported macOS versions

TilingBud supports the current macOS and the one before it, from macOS 26 on. It uses private SkyLight functions where
macOS offers no public way; each is checked at runtime, and a missing one turns off only its feature. What works on
which build is recorded in [docs/macos-compatibility.md](docs/macos-compatibility.md). Each release names the macOS
builds it was tested on, in its release notes and in `tilingbud doctor`.

## Building

Requirements: Xcode 27 and [just](https://github.com/casey/just).

```sh
just run      # build, quit a running copy, open the new build
xcodebuild test -scheme TilingBud -destination 'platform=macOS' -testLanguage en -only-testing:TilingBudTests
```

Without the maintainer's Apple Development certificate, build and test ad-hoc signed:

```sh
XCODE_XCCONFIG_FILE=ci/adhoc-signing.xcconfig xcodebuild test -scheme TilingBud -destination 'platform=macOS' \
    -testLanguage en -only-testing:TilingBudTests
```

An ad-hoc signed build counts as a new app for macOS, so the Accessibility grant has to be given again after each build.
To keep it, sign with your own Apple Development team: `DEVELOPMENT_TEAM=<your team id>` on the `xcodebuild` line.
Scripts that sign read the team from `TILINGBUD_TEAM`.

## Contributing

Bug reports, macOS findings and pull requests are welcome.

- Report a bug with the [bug report form](https://github.com/christo-ph/tilingbud/issues/new?template=bug_report.yml): it asks for the output of `tilingbud doctor`, which names your
  macOS build and which features work.
- A finding about macOS (what works, what does not, on which build) goes into
  [docs/macos-compatibility.md](docs/macos-compatibility.md).
- Run `just setup` once after cloning: the pre-commit hook checks that record.
- New behaviour comes with tests; tests never touch the real desktop unless they are opt-in live tests.

## Support

TilingBud is free. If it saves you time, you can support its development on
[GitHub Sponsors](https://github.com/sponsors/christo-ph). Thank you!

## Thanks

TilingBud builds on what other window managers and tools worked out before it:

- [yabai](https://github.com/asmvik/yabai): how to read spaces and windows from the window server, many command names
  and behaviours.
- [AeroSpace](https://github.com/nikitabobko/AeroSpace): setting window frames reliably through Accessibility.
- [InstantSpaceSwitcher](https://github.com/jurplel/InstantSpaceSwitcher): fast space switches through the Dock swipe.
- [AltTab](https://github.com/lwouis/alt-tab-macos): focusing a window on another space.
- [vorssaint-utils](https://github.com/vorssaint/vorssaint-utils): handing the activation to another app, focusing a
  window on another space, Accessibility timeouts and Chromium apps.
- [JankyBorders](https://github.com/FelixKratz/JankyBorders): window borders.
- [Amethyst](https://github.com/ianyh/Amethyst), [OmniWM](https://github.com/OmniNull/OmniWM),
  [Paneru](https://github.com/karinushka/paneru), [Hyprland](https://github.com/hyprwm/Hyprland),
  [bspwm](https://github.com/baskerville/bspwm) and [skhd](https://github.com/koekeishiya/skhd): ideas for layouts,
  shortcuts and behaviour.
- [Sparkle](https://github.com/sparkle-project/Sparkle): updates.

Licences of code taken from other projects: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

TilingBud is free software: you can redistribute it and/or modify it under the terms of the
[GNU General Public License v3.0 or later](LICENSE).
