// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ConfigDefaults.swift
//  TilingBud
//
//  The commented configuration file that is created on first launch.
//

import Foundation

enum ConfigDefaults {

    /// Text of the default `config.toml`.
    static func fileContents() -> String {
        """
        # TilingBud configuration
        #
        # This file is read at startup and again whenever you save it: changes apply
        # immediately. A mistake in one line is reported (Settings > Configuration File) and
        # does not stop the rest from working. Every key with its values:
        # https://tilingbud.com/reference/configuration/

        # Window rules ([[rule]]) also act on the windows that are open when TilingBud
        # starts, not only on windows that open later.
        apply_rules_at_launch = true

        # When a display goes away, macOS removes its first space and puts that space's windows on the main
        # display's first space. TilingBud then adds a stand-in space with the same name and windows on the main
        # display and removes it when the display returns (experimental: it goes through Mission Control).
        stand_in_first_spaces = false

        # "native": the Mission Control spaces. "virtual": workspaces of TilingBud's own on the one space each display
        # shows; the windows of the workspaces not shown wait at the edge of their display, and a switch is instant.
        # Takes effect at the next start of TilingBud.
        spaces = "native"

        [tiling]
        # Space between windows (0 to 200 points) and at the screen edges (0 to 1000). outer_gap also takes
        # one value per edge: [top, right, bottom, left], e.g. a wide right edge for widgets. The control bar keeps it to its edge.
        inner_gap = 8
        outer_gap = 8
        # When the focus moves to another display, move the pointer there too (to the focused window).
        mouse_follows_focus = true
        # The window under the pointer gets the focus: "autoraise" also brings it to the front, "autofocus" leaves it
        # where it is; "off" (default) leaves the focus to clicks.
        # focus_follows_mouse = "off"
        # Keep spaces arranged automatically: "bsp" splits into columns and rows, "main" keeps
        # a main area and a secondary area beside it, "stacked" puts all windows on one frame with an icon
        # bar, "scroll" puts them in columns in a row wider than the screen, "off" leaves windows alone. One space
        # only: its [[space]] entry below.
        layout = "bsp"
        # Share of the existing window when a new window splits its area (0.1 to 0.9).
        split_ratio = 0.5
        # Where a new window goes: "second" (right of or below the focused window) or "first".
        new_window_placement = "second"
        # A window taken out of the layout (window --toggle float): "center" puts it in the middle half, "stay" leaves
        # it where it was, "last" where it floated the last time. Back in the layout it goes to its "previous" place
        # or, with "focused", beside the focused window.
        # float_position = "center"
        # tile_position = "previous"
        # Give all windows equal areas again whenever one joins or leaves.
        auto_balance = false
        # A window dragged within its space (title bar or drag modifier) keeps the place it is let go at and its
        # neighbors make room; false puts it back in its place.
        drag_keeps_place = true
        # When a window's area is split for a new window: side by side while the area is at least this many
        # times as wide as high, else on top of each other (1 as yabai; 0.5 keeps windows side by side longer,
        # 2 stacks them sooner). The same rule arranges a space the first time and on Tile.
        split_width_multiplier = 1.0
        # The modes space --layout next and prev step through.
        layout_cycle = ["bsp", "main", "stacked"]
        # The shares window --ratio next and prev step through (0.1 to 0.9), from the one nearest to the window's now.
        ratio_steps = [0.5, 0.667, 0.333]
        # "main" layout: side of the main area ("auto" is left on a wide display, top on a tall one),
        # its share of the space (0.1 to 0.9) and how many windows it holds (1 to 10).
        main_position = "auto"
        main_ratio = 0.5
        main_count = 1
        # "scroll" layout: width of a new column as a share of the screen (0.1 to 1), the widths window --ratio next
        # and prev step through, and whether focusing a column scrolls by as little as needed ("nearest") or puts it
        # in the middle ("center"). A horizontal swipe with 3 or 4 fingers scrolls the row (0 off; macOS switches
        # spaces with one of these counts), and so does the scroll wheel with scroll_modifier held ("option", ...).
        # scroll_width = 0.5
        # scroll_widths = [0.5, 0.667, 1.0]
        # scroll_heights = [0.333, 0.5, 0.667]   # window --height next and prev, for windows sharing a column
        # scroll_reveal = "nearest"
        # scroll_swipe_fingers = 0
        # scroll_modifier = ""
        # A layout can have gaps of its own instead of inner_gap and outer_gap: bsp_inner_gap, bsp_outer_gap,
        # main_inner_gap, main_outer_gap, stacked_inner_gap, stacked_outer_gap, scroll_inner_gap, scroll_outer_gap
        # (same values as above).
        # stacked_outer_gap = 40
        # Docked zone for floating windows a rule docks to an edge (dock = "right"): "auto" keeps a strip
        # only while such a window is on the space, "always" keeps dock_size points (100 to 1000) on every
        # edge a rule docks to, so the tiled windows do not move when the window opens or closes.
        dock_zone = "auto"
        dock_size = 340

        # Name and layout of single spaces: set them in Settings > Spaces, which writes one
        # [[space]] entry per space with the space's Mission Control identifier:
        # [[space]]  # space 2
        # id = "2E83F7F5-4BFC-4165-A598-E4FFEB4B024A"
        # name = "Mail"
        # icon = "envelope"               # an SF Symbol or one emoji, shown where a label lists "icon"
        # layout = "off"
        # display = ["Monitor 27", "main"]   # the display it belongs on: the first connected one, else the main display
        # layout_preset = "mail"          # arranged by the saved layout layouts/mail.json

        [borders]
        # Colored frames around windows: the focused one gets an orange to red gradient.
        enabled = true
        # width = 4                      # points of line outside the window, 1 to 20
        # radius = 16                    # one corner radius for all windows (0 to 40); without it each window's own
        # focused_color = ["#F5AF19", "#F12711"]   # "#RRGGBB" or "#RRGGBBAA"; two colors draw a gradient from the top left
        # unfocused_color = "#80808080"  # also draw a border around the windows without focus
        # order = "below"                # "below": behind the window, never over its content; "above": in front
        # follow_without_events = false  # also follow windows on a timer, for a macOS version whose move events fail

        [control_bar]
        # A bar at the edge of a space with its layout, its windows, its floating windows and actions.
        # show = "docked"                # "docked": a strip along the edge with the windows beside it; "always" floating
        #                                #   on every space, "auto" floating while a floating window is covered or the
        #                                #   space is stacked,
        #                                #   "hover" floating while the pointer rests at the edge, or "off"
        # size = 32                      # thickness of the bar in points (24 to 56); its buttons are 8 pt smaller
        # background_opacity = 0.4       # 0 to 1; 0 hides the background, only the buttons stay
        # border = false                 # a thin line around the bar
        # theme = "soft"                 # corners as [menu_bar] theme: "soft", "square" or "rounded"
        # edge = "left"                  # "left", "right", "top" or "bottom"
        # sections = ["space", "layout", "presets"]   # at the bar's start
        # sections_center = ["mode", "windows", "floating"]     # in its middle; "mode" is the shortcut mode that is on
        # sections_end = ["actions"]     # at its end; a section in the middle or at the end makes the bar span its edge
        # label = ["number", "name"]     # parts of the space section: "number", "icon", "name", "shortcut"
        # label_block = "first"          # parts on a block: "first", "label" (every part) or "none"
        # block_color = "auto"           # the block's color: "auto" (follows the look), "accent" or "#RRGGBB"
        # Entries of the Actions section: balance, auto-balance, gaps, arrange, raise-floating, overview
        # actions = ["balance", "gaps", "arrange", "raise-floating", "overview"]
        # replaces_stack_bar = true      # a stacked space lists its windows in the bar
        # covered_floating = true        # with show = "auto", a covered floating window brings the bar
        # all_spaces_windows = true      # windows on all spaces count as floating windows of the space shown
        # icon_grouping = "per_app"      # "per_app" (one icon with a count, resting on it lists the windows) or "per_window"

        [menu_bar]
        # What the menu bar item shows. Every option is also in Settings > Menu Bar.
        # show = "spaces"                # "spaces", "current" (only the shown space), "icon" (TilingBud's symbol) or "off"
        # label = ["number", "name"]   # parts of a pill's label in this order; also "shortcut", "layout" (a symbol), "icon"
        # theme = "soft"                 # "soft", "square" or "rounded" corners
        # segmented = false              # the pills of a display as segments of one bar
        # label_block = "first"          # parts on a block at the pill's left edge: "first", "label", "pill", "none"
        # block_color = "auto"           # the block's color: "auto" (follows the look), "accent" or "#RRGGBB"
        # show_icons = true              # an app icon per window or per app in each pill
        # icon_grouping = "per_app"      # "per_app" (one icon with a count) or "per_window"
        # highlight_active_icon = true   # the focused window's icon larger and fully opaque
        # show_sticky_windows = false    # icons of windows on all spaces on every pill
        # compact_icons = false          # icons overlap to save room
        # show_window_title = false      # the focused window's title on the pill of the shown space
        # title_width = 160              # points the title takes (60 to 400)
        # hover_panel_width = 300        # widest the window list on hover gets (200 to 600)
        # left_margin = 0                # room before the first and after the last pill (-8 to 8)
        # right_margin = 0
        # displays = "own"               # with several displays: "own" spaces per menu bar, or "active", "all"
        # auto_shrink = true             # on a narrow menu bar shrink the pills instead of macOS hiding them

        [keyboard]
        # caps_lock_control_escape = false   # in every app: Caps Lock is Control, tapped alone Escape; Escape is Caps Lock
        # tap_ms = 250                       # longest tap of Caps Lock that sends Escape (50 to 500 ms)
        # shortcut_hints = false             # a shortcut that runs shows its keys and what it does for a moment
        # drag_windows = false               # hold drag_modifier and drag a window from anywhere inside it, in every app
        # drag_modifier = "option"           # "option", "control", "command", "shift", "fn" or "control_command"
        # right_drag = "resize"              # dragging with the right button: "resize" or "none"

        [updates]
        # check = true                       # look for a new version at launch and once a day
        # install = "ask"                    # "ask" before downloading, or "automatic": download and install on quit

        [mcp]
        # enabled = false                    # AI apps (Claude and others) may read and arrange spaces and windows

        [performance]
        # title_update_interval = 2      # seconds: window titles that change all the time update at most this often
        # poll_interval = 5              # seconds: the window state is read again in case an event was missed

        # Global keyboard shortcuts: the keys (in quotes) and a command as the tilingbud tool takes it.
        # Modifiers ctrl, alt (opt), shift, cmd for either side, or lctrl, ralt, … for one side.
        # Settings > Shortcuts records keys and lists the commands.
        [shortcuts]
        "alt+t" = "window --toggle float"   # take the focused window out of the layout and put it back
        # Show desktop 1 to 10 (macOS's own "Switch to Desktop" keys, which are off until switched on)
        "ctrl+1" = "space --focus 1"
        "ctrl+2" = "space --focus 2"
        "ctrl+3" = "space --focus 3"
        "ctrl+4" = "space --focus 4"
        "ctrl+5" = "space --focus 5"
        "ctrl+6" = "space --focus 6"
        "ctrl+7" = "space --focus 7"
        "ctrl+8" = "space --focus 8"
        "ctrl+9" = "space --focus 9"
        "ctrl+0" = "space --focus 10"
        # Move the focused window to desktop 1 to 10 and stay
        "ctrl+alt+1" = "window --space 1"
        "ctrl+alt+2" = "window --space 2"
        "ctrl+alt+3" = "window --space 3"
        "ctrl+alt+4" = "window --space 4"
        "ctrl+alt+5" = "window --space 5"
        "ctrl+alt+6" = "window --space 6"
        "ctrl+alt+7" = "window --space 7"
        "ctrl+alt+8" = "window --space 8"
        "ctrl+alt+9" = "window --space 9"
        "ctrl+alt+0" = "window --space 10"
        # ... and go along with it
        "ctrl+alt+shift+1" = "window --space 1 --follow"
        "ctrl+alt+shift+2" = "window --space 2 --follow"
        "ctrl+alt+shift+3" = "window --space 3 --follow"
        "ctrl+alt+shift+4" = "window --space 4 --follow"
        "ctrl+alt+shift+5" = "window --space 5 --follow"
        "ctrl+alt+shift+6" = "window --space 6 --follow"
        "ctrl+alt+shift+7" = "window --space 7 --follow"
        "ctrl+alt+shift+8" = "window --space 8 --follow"
        "ctrl+alt+shift+9" = "window --space 9 --follow"
        "ctrl+alt+shift+0" = "window --space 10 --follow"
        # "ctrl+alt+right" = "space --focus next"
        # "alt+h" = "window --focus west"
        # "shift+alt+h" = "window --swap west"
        # "alt+space" = "space --layout next"
        # "alt+d" = "display --focus next"
        # "alt+return" = "app --open iTerm"                 # start an app or bring it to the front
        # "rctrl+f" = "open ~"                              # any other value is a shell command (only from this file)
        # "ctrl+alt+m" = ["space --focus 3", "open -a Mail"]   # several in order
        # "ctrl+alt+h" = { command = "window --focus west", except_apps = ["iTerm2"] }   # also apps = [...], pass = true
        # exclude_apps = ["Factorio"]                       # no TilingBud shortcut while one of these is in front
        # [shortcuts.mode.resize]                           # a mode: shortcuts --mode resize, Escape leaves
        # "h" = "window --resize west 50"

        # Other values on some displays, e.g. the laptop on its own or an iPad as display. The
        # conditions (when.*) all have to hold; the values are keys of [tiling], [menu_bar],
        # [borders] and [control_bar], all_spaces.layout and space.<name>.layout. When the display changes, its own values return.
        # [[display_profile]]
        # name = "laptop alone"
        # when.builtin = true            # also when.display = "Name", when.kind = "builtin", "external",
        #                                #   "sidecar" or "airplay", when.uuid, when.shape = "superwide" (32:9),
        #                                #   "ultrawide" (21:9), "landscape" (16:9 to 4:3), "square", "portrait"
        #                                #   or "tall" (upright ultrawide), when.min_width / when.max_width (points),
        #                                #   when.min_pixels / when.max_pixels, when.scale, when.min_diagonal /
        #                                #   when.max_diagonal (inches), when.displays = 1 or ">=2",
        #                                #   when.connected = ["Monitor 27"]
        # when.displays = 1
        # tiling.inner_gap = 2
        # all_spaces.layout = "stacked"
        # space.Code.layout = "bsp"

        # Window rules: what happens to the windows of an app, set in Settings > Apps.
        # A rule needs app, bundle (bundle identifier) or title (a regular expression on the window
        # title), and one or more of: space = 3 (with display = 2 or a display name), float = true
        # (never arranged), all_spaces = true, always_on_top = true (TilingBud's own windows only: macOS
        # does not let another app keep a window on top), border = false, dock = "right" (floats at that
        # edge, and tiled windows leave room for it; "left", "top", "bottom" too), list = true (also list
        # the app's windows TilingBud leaves out for their level or as panels). Later rules win.
        # [[rule]]
        # app = "Slack"
        # space = 3
        #
        # [[rule]]
        # app = "Safari"
        # title = "^Downloads"
        # float = true
        #
        # [[rule]]
        # app = "Mail"
        # slot = "mail.1"                 # the first place of the saved layout "mail", on the space that keeps it

        # TilingBud's Settings window floats above the others on every space; change or
        # remove this rule as you like
        [[rule]]
        app = "TilingBud"
        float = true
        all_spaces = true
        always_on_top = true

        # iPhone Mirroring's phone is docked to the right edge, where tiled windows leave room for it,
        # on every space, without a border (a rectangle does not fit its phone shape)
        [[rule]]
        app = "iPhone Mirroring"
        dock = "right"
        all_spaces = true
        border = false

        # The iOS Simulator and the Android Emulator keep their device's shape: docked to the right edge, the tiled
        # windows of their space leave them room instead of stretching them
        [[rule]]
        bundle = "com.apple.iphonesimulator"
        dock = "right"
        border = false

        [[rule]]
        title = "^Android Emulator - "
        dock = "right"
        border = false

        # The Phone app's call window comes and goes with a call: arranged, the other windows would make room for a
        # moment and move back
        [[rule]]
        app = "Phone"
        float = true

        # System Settings has a fixed width: arranged, it would take a place, refuse it and float a moment later
        [[rule]]
        bundle = "com.apple.systempreferences"
        float = true

        """
    }
}
