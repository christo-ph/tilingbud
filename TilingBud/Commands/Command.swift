// SPDX-License-Identifier: GPL-3.0-or-later
//
//  Command.swift
//  TilingBud
//
//  One command language for the `tilingbud` tool, the command server and shortcut bindings
//  (`window --space 3 --follow`). Names follow yabai's where an equivalent exists.
//

import Foundation

/// A space by its number, or the neighbor of a reference space (no wrap at either end)
nonisolated enum SpaceTarget: Hashable {
    case index(Int)
    case next
    case prev
    /// The space the display showed before its current one
    case recent
    /// The space with this name in `[[space]]`, wherever it is now
    case name(String)

    var text: String {
        switch self {
        case .index(let number): return "\(number)"
        case .next: return "next"
        case .prev: return "prev"
        case .recent: return "recent"
        case .name(let name): return name.contains(where: \.isWhitespace) ? "\"\(name)\"" : name
        }
    }
}

/// A window a command names, seen from the focused window
nonisolated enum WindowTarget: Hashable {
    case id(Int)
    /// The nearest window in a direction
    case direction(LayoutDirection)
    /// The window focused before the focused one on its space
    case recent
    /// The arranged windows of the space in reading order (top to bottom, left to right); next and prev wrap around
    case next, prev, first, last
    /// The window under the pointer
    case mouse
    /// The next or previous window in stack order of a `stacked` space (`stack.next`, `stack.prev`)
    case stack(next: Bool)
    /// The next or previous floating window of the space in focus order (`floating.next`, `floating.prev`)
    case floating(next: Bool)
    /// The window given this name with `window --label`, on whichever space it is
    case label(String)
    /// The N-th window of the space in the order it lists its windows; in `scroll` the window of the N-th column
    /// (`index:N`)
    case index(Int)

    static let selectorNames = ["recent", "next", "prev", "first", "last", "mouse", "stack.next", "stack.prev",
                                "floating.next", "floating.prev", "index:N"]

    init?(_ word: String) {
        if let direction = LayoutDirection(rawValue: word) { self = .direction(direction); return }
        switch word {
        case "recent": self = .recent
        case "next": self = .next
        case "prev": self = .prev
        case "first": self = .first
        case "last": self = .last
        case "mouse": self = .mouse
        case "stack.next": self = .stack(next: true)
        case "stack.prev": self = .stack(next: false)
        case "floating.next": self = .floating(next: true)
        case "floating.prev": self = .floating(next: false)
        default:
            if word.hasPrefix("index:") {
                guard let number = Int(word.dropFirst("index:".count)), number > 0 else { return nil }
                self = .index(number)
            } else if let id = Int(word) {
                guard id > 0 else { return nil }
                self = .id(id)
            } else {
                guard !word.isEmpty, !word.hasPrefix("-") else { return nil }
                self = .label(word)
            }
        }
    }

    var text: String {
        switch self {
        case .id(let id): return "\(id)"
        case .direction(let direction): return direction.rawValue
        case .recent: return "recent"
        case .next: return "next"
        case .prev: return "prev"
        case .first: return "first"
        case .last: return "last"
        case .mouse: return "mouse"
        case .stack(let next): return next ? "stack.next" : "stack.prev"
        case .floating(let next): return next ? "floating.next" : "floating.prev"
        case .label(let name): return name
        case .index(let number): return "index:\(number)"
        }
    }

    /// How a title names the window
    /// The window a target names, for command titles
    var phrase: String {
        switch self {
        case .id(let id): return String(localized: "window \(id)")
        case .direction(.west): return String(localized: "the window to the left")
        case .direction(.east): return String(localized: "the window to the right")
        case .direction(.north): return String(localized: "the window above")
        case .direction(.south): return String(localized: "the window below")
        case .recent: return String(localized: "the last used window")
        case .next: return String(localized: "the next window")
        case .prev: return String(localized: "the previous window")
        case .first: return String(localized: "the first window")
        case .last: return String(localized: "the last window")
        case .mouse: return String(localized: "the window under the pointer")
        case .stack(let next): return next ? String(localized: "the next window of the stack") : String(localized: "the previous window of the stack")
        case .floating(let next): return next ? String(localized: "the next floating window") : String(localized: "the previous floating window")
        case .label(let name): return String(localized: "the window labeled \(name)")
        case .index(let number): return String(localized: "window \(number) of the space")
        }
    }
}

/// A layout mode, or a step through `[tiling] layout_cycle`, or back to the mode before
nonisolated enum LayoutChoice: Hashable {
    case mode(LayoutMode)
    case next
    case prev
    case recent
    /// Back to the layout saved for the space in the configuration
    case reset
    /// Writes the space's current mode into the configuration as its own layout (`[[space]] layout`)
    case save

    init?(_ word: String) {
        switch word {
        case "next": self = .next
        case "prev": self = .prev
        case "recent": self = .recent
        case "reset": self = .reset
        case "save": self = .save
        default:
            guard let mode = LayoutMode(rawValue: word) else { return nil }
            self = .mode(mode)
        }
    }

    var text: String {
        switch self {
        case .mode(let mode): return mode.rawValue
        case .next: return "next"
        case .prev: return "prev"
        case .recent: return "recent"
        case .reset: return "reset"
        case .save: return "save"
        }
    }
}

/// A display by its number (as `query --spaces` lists it in `display`), or the neighbor of the reference display
nonisolated enum DisplayTarget: Hashable {
    case number(Int)
    case next
    case prev
    /// The display that had the focus before the current one
    case recent

    var text: String {
        switch self {
        case .number(let number): return "\(number)"
        case .next: return "next"
        case .prev: return "prev"
        case .recent: return "recent"
        }
    }
}

/// What `app --open` opens and how
nonisolated struct AppOpening: Hashable {
    /// A name or bundle identifier
    var app: String
    /// A document to open in the app (`--file`), `~` for the home folder
    var file: String?
    /// A link to open in the app (`--url`)
    var url: String?
    /// Start arguments, used when the app starts (`--args`)
    var arguments: [String] = []
    /// Another instance even when the app runs (`--new`)
    var newInstance = false

    var text: String {
        var parts = ["app", "--open", Command.quoted(app)]
        if let file { parts += ["--file", Command.quoted(file)] }
        if let url { parts += ["--url", Command.quoted(url)] }
        if newInstance { parts.append("--new") }
        if !arguments.isEmpty { parts += ["--args"] + arguments.map(Command.quoted) }
        return parts.joined(separator: " ")
    }
}

/// What `space --layout-save` saves: the arrangement of a space under a name, with the choices of the layout
nonisolated struct LayoutSaving: Hashable {
    var name: String
    /// Save over a layout of that name (`--replace`)
    var replace = false
    /// Each place keeps the document or link its window shows (off with `--no-details`)
    var keepsDetails = true
    /// Applying the layout opens what its free places wait for (off with `--no-open`)
    var opensApps = true
    /// Windows that take no place float on the space while the layout arranges it (`--float-others`)
    var floatsOthers = false
    /// When TilingBud starts, the spaces keeping the layout get what is missing opened (`--open-at-launch`)
    var opensAtLaunch = false
    /// The space keeps the layout from now on (`layout_preset`, off with `--no-keep`): layouts are made for a space
    var keepsForSpace = true
    /// The space by its number; nil for the focused space
    var space: Int?
    /// The places as the save window edited them, in reading order; nil keeps them as the windows describe them. Only
    /// the save window sets them, so the command text leaves them out
    var places: [PlaceMatch]?

    var text: String {
        var parts = ["space", "--layout-save", Command.quoted(name)]
        if replace { parts.append("--replace") }
        if !keepsDetails { parts.append("--no-details") }
        if !opensApps { parts.append("--no-open") }
        if floatsOthers { parts.append("--float-others") }
        if opensAtLaunch { parts.append("--open-at-launch") }
        if !keepsForSpace { parts.append("--no-keep") }
        if let space { parts.append("\(space)") }
        return parts.joined(separator: " ")
    }
}

nonisolated enum Command: Hashable {
    /// `space --focus <target> [--display <display>]`; numbers count per display, on the active display unless
    /// `display` names another
    case focusSpace(SpaceTarget, display: DisplayTarget? = nil)
    /// `display --focus <n|next|prev|recent>`: the last active window of that display, or its shown space
    case focusDisplay(DisplayTarget)
    /// `window --display <n|next|prev|recent> [--follow|--no-follow]`: moves the focused window to the space shown on
    /// that display
    case moveWindowToDisplay(DisplayTarget, follow: Bool?)
    /// `space --toggle gaps`: no gaps on the focused space, or the configured ones again (not written to the file)
    case toggleGaps
    /// `space --inner-gap <n|+n|-n|reset> --outer-gap <n|+n|-n|reset>` (either or both): points between the windows and at the
    /// edges of the focused space until TilingBud restarts (not written to the file); `reset` is the configured value
    case setSpaceGaps(inner: GapChange?, outer: GapChange?)
    /// `space --create`
    case createSpace
    /// `space --destroy [<index>]`; nil is the focused space
    case destroySpace(Int?)
    /// `space --swap <target>`: exchanges the windows and settings of the focused space and another space of its display
    case swapSpace(SpaceTarget)
    /// `space --move <target>`: brings the focused space's windows and settings to another place of its display by
    /// swapping with each space in between
    case moveSpaceContent(SpaceTarget)
    /// `space --tile [<index>]`; nil is the focused space
    case tileSpace(Int?)
    /// `space --balance`: every window of the focused space gets an equal area
    case balanceSpace
    /// `space --raise-floating`: every floating window of the focused space comes to the front, in its order, and the
    /// one focused most recently gets the focus
    case raiseFloating
    /// `space --toggle auto-balance`: flips `[tiling] auto_balance`
    case toggleAutoBalance
    /// `space --toggle control-bar`: shows the focused space's control bar, or hides it, until `[control_bar] show`
    /// changes or TilingBud restarts
    case toggleControlBar
    /// `window --space <target> [--display <display>] [--follow|--no-follow] [--app] [--id <window id>]`; `follow` nil
    /// takes the configured default, `windowID` nil the focused window, `display` nil the window's display
    case moveWindow(to: SpaceTarget, follow: Bool?, wholeApp: Bool, windowID: Int?, display: DisplayTarget? = nil)
    /// `window --toggle float [--app] [--id <window id>]`: the focused window (or that one) is left out of the layout,
    /// or arranged again, until it closes; with `app` the app's rule gets or loses `float = true`
    /// `grid`: where a window that floats now goes (`window --toggle float --grid …`)
    case toggleFloat(app: Bool = false, windowID: Int? = nil, grid: FloatingPlacement.Grid? = nil)
    /// `window --menu`: the window menu at the focused window
    case windowMenu
    /// `window --focus <window id|west|east|north|south>`: gives the window the focus, showing its space
    case focusWindow(WindowTarget)
    /// `window --swap <target>`: exchanges the focused window's place with another arranged window
    case swapWindow(WindowTarget)
    /// `window --warp <target>`: moves the focused window into the area of another arranged window (`bsp`)
    case warpWindow(WindowTarget)
    /// `window --stack <target>`: puts the focused window into the cell of another arranged window (`bsp`), first in
    /// their stack
    case stackWindow(WindowTarget)
    /// `window --unstack`: takes the focused window out of its stack into a cell of its own (`bsp`)
    case unstackWindow
    /// `window --toggle native-fullscreen [--id <window id>]`: macOS full screen on a space of its own, or back
    case toggleNativeFullScreen(windowID: Int?)
    /// `space --toggle mission-control|show-desktop`, `window --toggle expose`
    case toggleMissionControl(MissionControlMode)
    /// `window --toggle zoom-parent|zoom-fullscreen`: the focused window covers its parent split or the whole space,
    /// or goes back to its place
    case toggleZoom(fullscreen: Bool)
    /// `window --toggle split`: the split around the focused window turns between side by side and on top (`bsp`)
    case toggleSplit
    /// `window --toggle all-spaces [--id <window id>]`: the window's app on every space, or back on the shown space only;
    /// macOS assigns spaces per app. A window on all spaces always floats
    case toggleAllSpaces(windowID: Int? = nil)
    /// `window --grid <rows>:<cols>:<x>:<y>:<w>:<h>`: places the focused floating window on cells of a grid
    case gridWindow(FloatingPlacement.Grid)
    /// `window --center`: puts the focused floating window in the middle of its space
    case centerWindow
    /// `window --move <dx> <dy>`: moves the focused floating window by points
    case moveWindowBy(dx: Int, dy: Int)
    /// `window --close [--id <window id>]`: closes the focused window (or that one) as its close button does
    case closeWindow(Int?)
    /// `window --minimize [--id <window id>]` and `window --deminimize --id <window id>`
    case minimizeWindow(Int?, minimized: Bool)
    /// `window --insert <direction>`: the next new window splits the focused window on that side (`bsp`)
    case preselect(LayoutDirection)
    /// `window --swap main`: exchanges the focused window with the first main window (`main`)
    case swapWithMain
    /// `space --main-count <+n|-n>`: more or fewer main windows on the focused `main` space
    case changeMainCount(Int)
    /// `space --main-ratio <+x|-x>`: a larger or smaller main area on the focused `main` space
    case changeMainRatio(Double)
    /// `window --resize <direction> <points>`: moves the focused window's edge (negative shrinks)
    case resizeWindow(LayoutDirection, points: Int)
    /// `window --ratio <share|+x|-x>`: the focused window's share of the split around it (bsp) or the main area's share
    /// (main), as a value from 0.1 to 0.9 or changed by `x` when `relative`
    case setRatio(Double, relative: Bool)
    /// `window --ratio next|prev`: the focused window's share (or the main area's) set to the next or previous value of
    /// `[tiling] ratio_steps`, counted from the step nearest to the share now
    case stepRatio(forward: Bool)
    /// `window --height <share|+x|-x>`: the focused window's share of its `scroll` column's height, from 0.1 to 0.9 or
    /// changed by `x` when `relative`
    case setHeight(Double, relative: Bool)
    /// `window --height next|prev`: that share set to the next or previous value of `[tiling] scroll_heights`
    case stepHeight(forward: Bool)
    /// `space --layout <mode|next|prev|recent> [<index>]`: the layout mode of the focused space, or of space `index`
    case setLayout(LayoutChoice, space: Int?)
    /// `space --layout-save <name> [--replace] [--no-details] [--no-open] [--float-others] [<index>]`: saves the
    /// arrangement of the focused space, or of space `index`, as a saved layout, as the variant for its display; an
    /// existing layout only with `replace`
    case saveLayoutPreset(LayoutSaving)
    /// `space --layout-apply <name> [<index>]`: arranges the focused space, or space `index`, by a saved layout and
    /// opens what it waits for when the layout says so
    case applyLayoutPreset(String, space: Int?)
    /// `space --layout-clear [<index>]`: ends the saved layout applied to the focused space, or to space `index`; its
    /// windows are arranged as usual
    case clearLayoutPreset(space: Int?)
    /// `space --layout-open <app> [<index>]`: opens a window for the first free place of the focused space's layout,
    /// or of space `index`, that waits for `app` (name or bundle identifier), as applying the layout does for every
    /// free place
    case openLayoutPlace(app: String, space: Int?)
    /// `space --overview [<index>]`: shows every window of the focused space, or of space `index`, to scale where its
    /// layout puts it (a `scroll` row at full length), to jump to one
    case showOverview(space: Int?)
    /// `space --layout-choose`: shows the saved layouts with their sketches to arrange the focused space by one
    case chooseLayoutPreset
    /// `space --layout-save` without a name: asks for the name and the choices to save the focused space with
    case askToSaveLayoutPreset
    /// `window --promote`: the focused window becomes the priority window of its space
    case promoteWindow
    /// `space --rotate 90|180|270`: rotates the arrangement of the focused `bsp` space clockwise
    case rotateSpace(Int)
    /// `space --mirror x|y`: mirrors the arrangement of the focused `bsp` space across an axis as in yabai (x: top and bottom swap, y: left and right)
    case mirrorSpace(SplitAxis)
    /// `query --spaces [<fields>]`; no fields means all (yabai: `query --spaces index,label`)
    case querySpaces(fields: [String])
    /// `window --label [<name>]`: names the focused window for this session, so window targets take the name; without a
    /// name the window loses its label
    case labelWindow(String?)
    /// `space --label [<name>]`: writes the name of the focused space's `[[space]]` entry; without a name it is removed
    case labelSpace(String?)
    /// `query --displays [<fields>]`; no fields means all
    case queryDisplays(fields: [String])
    /// `query --windows [<fields>] [--space <index>] [--all]`; `all` adds the windows on another level than normal
    /// windows
    case queryWindows(space: Int?, fields: [String], all: Bool = false)
    /// `query --capabilities`
    case queryCapabilities
    /// `query --window [<window id>]`: what TilingBud sees of a window (the focused one for nil) and why it is
    /// arranged or left alone
    case inspectWindow(Int?)
    /// `config --reload`
    case reloadConfig
    /// `rules --apply`
    case applyRules
    /// `rules --add [--one-shot] <key=value>…`: writes a `[[rule]]` with these entries and applies the rules; with
    /// `oneShot` the rule is applied once to the open windows and not written
    case addRule([String], oneShot: Bool)
    /// `rules --remove <index|app>`: the rule with this index (`query --rules`), or every rule of the app
    case removeRule(String)
    /// `query --rules`
    case queryRules
    /// `query --signals`: the signals of the configuration; the command server can list them, never add or run them
    case querySignals
    /// `refresh`
    case refresh
    /// `settings`: opens the Settings window, also the way in while the menu bar item is hidden
    case openSettings
    /// `doctor`: the report for a support ticket (`DiagnosticReport`)
    case doctor
    /// `update --check`: looks for a new version and answers with it, or that TilingBud is current
    case checkForUpdate
    /// `update`: the update window with Install and Relaunch; fails for a copy installed with Homebrew
    case installUpdate
    /// `help`, or `<domain> --help`: the commands of every domain, or of one
    case help(domain: String?)
    /// `app --open <name or bundle id> [--file <path>|--url <url>] [--new] [--args <arguments…>]`: starts the app or
    /// brings it to the front
    case openApp(AppOpening)
    /// `key --send <combination>`: a key press to the app in front, in the combination syntax of `[shortcuts]`
    case sendKey(KeyCombo)
    /// `key --type <text>`: types the text in the app in front
    case typeText(String)
    /// `shortcuts --mode <name|default>`: turns a mode of `[shortcuts.mode.<name>]` on, or off for nil
    case setShortcutMode(String?)
    /// `query --shortcuts`: the bindings and the mode that is on
    case queryShortcuts

    /// The canonical command string, as written to the configuration
    var text: String {
        switch self {
        case .focusSpace(let target, let display): return "space --focus \(target.text)" + Self.displayText(display)
        case .focusDisplay(let target): return "display --focus \(target.text)"
        case .moveWindowToDisplay(let target, let follow):
            return "window --display \(target.text)" + (follow.map { $0 ? " --follow" : " --no-follow" } ?? "")
        case .toggleGaps: return "space --toggle gaps"
        case .setSpaceGaps(let inner, let outer):
            return (["space"] + [inner.map { "--inner-gap \($0.text)" }, outer.map { "--outer-gap \($0.text)" }].compactMap { $0 }).joined(separator: " ")
        case .createSpace: return "space --create"
        case .destroySpace(let index): return "space --destroy" + (index.map { " \($0)" } ?? "")
        case .swapSpace(let target): return "space --swap \(target.text)"
        case .moveSpaceContent(let target): return "space --move \(target.text)"
        case .tileSpace(let index): return "space --tile" + (index.map { " \($0)" } ?? "")
        case .balanceSpace: return "space --balance"
        case .raiseFloating: return "space --raise-floating"
        case .toggleAutoBalance: return "space --toggle auto-balance"
        case .toggleControlBar: return "space --toggle control-bar"
        case .moveWindow(let target, let follow, let wholeApp, let windowID, let display):
            var parts = ["window", "--space", target.text]
            if let display { parts += ["--display", display.text] }
            if let follow { parts.append(follow ? "--follow" : "--no-follow") }
            if wholeApp { parts.append("--app") }
            if let windowID { parts += ["--id", "\(windowID)"] }
            return parts.joined(separator: " ")
        case .toggleFloat(let app, let windowID, let grid): return "window --toggle float" + (app ? " --app" : "") + (windowID.map { " --id \($0)" } ?? "") + (grid.map { " --grid \($0.text)" } ?? "")
        case .windowMenu: return "window --menu"
        case .focusWindow(let target): return "window --focus \(target.text)"
        case .swapWindow(let target): return "window --swap \(target.text)"
        case .warpWindow(let target): return "window --warp \(target.text)"
        case .stackWindow(let target): return "window --stack \(target.text)"
        case .unstackWindow: return "window --unstack"
        case .toggleNativeFullScreen(let windowID): return "window --toggle native-fullscreen" + (windowID.map { " --id \($0)" } ?? "")
        case .toggleMissionControl(let mode): return (mode == .expose ? "window" : "space") + " --toggle \(mode.rawValue)"
        case .toggleZoom(let fullscreen): return "window --toggle \(fullscreen ? "zoom-fullscreen" : "zoom-parent")"
        case .toggleSplit: return "window --toggle split"
        case .toggleAllSpaces(let windowID): return "window --toggle all-spaces" + (windowID.map { " --id \($0)" } ?? "")
        case .gridWindow(let grid): return "window --grid \(grid.text)"
        case .centerWindow: return "window --center"
        case .moveWindowBy(let dx, let dy): return "window --move \(dx) \(dy)"
        case .closeWindow(let id): return "window --close" + (id.map { " --id \($0)" } ?? "")
        case .minimizeWindow(let id, let minimized): return "window --\(minimized ? "minimize" : "deminimize")" + (id.map { " --id \($0)" } ?? "")
        case .preselect(let direction): return "window --insert \(direction.rawValue)"
        case .swapWithMain: return "window --swap main"
        case .changeMainCount(let delta): return "space --main-count \(delta > 0 ? "+" : "")\(delta)"
        case .changeMainRatio(let delta): return "space --main-ratio \(delta > 0 ? "+" : "")\(delta.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))))"
        case .resizeWindow(let direction, let points): return "window --resize \(direction.rawValue) \(points)"
        case .setRatio(let value, let relative):
            let number = value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never))
            return "window --ratio " + (relative && value > 0 ? "+" : "") + number
        case .stepRatio(let forward): return "window --ratio \(forward ? "next" : "prev")"
        case .setHeight(let value, let relative):
            let number = value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never))
            return "window --height " + (relative && value > 0 ? "+" : "") + number
        case .stepHeight(let forward): return "window --height \(forward ? "next" : "prev")"
        case .setLayout(let choice, let space): return "space --layout \(choice.text)" + (space.map { " \($0)" } ?? "")
        case .saveLayoutPreset(let saving): return saving.text
        case .applyLayoutPreset(let name, let space): return "space --layout-apply \(Self.quoted(name))" + (space.map { " \($0)" } ?? "")
        case .clearLayoutPreset(let space): return "space --layout-clear" + (space.map { " \($0)" } ?? "")
        case .openLayoutPlace(let app, let space): return "space --layout-open \(Self.quoted(app))" + (space.map { " \($0)" } ?? "")
        case .showOverview(let space): return "space --overview" + (space.map { " \($0)" } ?? "")
        case .chooseLayoutPreset: return "space --layout-choose"
        case .askToSaveLayoutPreset: return "space --layout-save"
        case .promoteWindow: return "window --promote"
        case .rotateSpace(let degrees): return "space --rotate \(degrees)"
        case .mirrorSpace(let axis): return "space --mirror \(axis == .horizontal ? "y" : "x")"
        case .querySpaces(let fields): return "query --spaces" + Self.fieldsText(fields)
        case .queryDisplays(let fields): return "query --displays" + Self.fieldsText(fields)
        case .labelWindow(let name): return "window --label" + (name.map { " " + Self.quoted($0) } ?? "")
        case .labelSpace(let name): return "space --label" + (name.map { " " + Self.quoted($0) } ?? "")
        case .queryWindows(let space, let fields, let all):
            return "query --windows" + Self.fieldsText(fields) + (space.map { " --space \($0)" } ?? "") + (all ? " --all" : "")
        case .queryCapabilities: return "query --capabilities"
        case .inspectWindow(let id): return "query --window" + (id.map { " \($0)" } ?? "")
        case .reloadConfig: return "config --reload"
        case .applyRules: return "rules --apply"
        case .addRule(let pairs, let oneShot):
            return "rules --add" + (oneShot ? " --one-shot" : "") + pairs.map { " " + Self.quoted($0) }.joined()
        case .removeRule(let rule): return "rules --remove " + Self.quoted(rule)
        case .queryRules: return "query --rules"
        case .querySignals: return "query --signals"
        case .refresh: return "refresh"
        case .openSettings: return "settings"
        case .doctor: return "doctor"
        case .checkForUpdate: return "update --check"
        case .installUpdate: return "update"
        case .help(let domain): return domain.map { "\($0) --help" } ?? "help"
        case .openApp(let opening): return opening.text
        case .sendKey(let combo): return "key --send \(combo.description)"
        case .typeText(let text): return "key --type \(Self.quoted(text))"
        case .setShortcutMode(let name): return "shortcuts --mode \(name.map(Self.quoted) ?? "default")"
        case .queryShortcuts: return "query --shortcuts"
        }
    }

    /// A word as the tokenizer reads it back: quoted when it holds a space or a quote
    static func quoted(_ word: String) -> String {
        guard word.isEmpty || word.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) else { return word }
        return word.contains("\"") ? "'\(word)'" : "\"\(word)\""
    }

    private static func displayText(_ display: DisplayTarget?) -> String {
        display.map { " --display \($0.text)" } ?? ""
    }

    private static func fieldsText(_ fields: [String]) -> String {
        fields.isEmpty ? "" : " " + fields.joined(separator: ",")
    }

    /// Readable description for Settings and menus, in the app's language (the command text stays English)
    var title: String {
        switch self {
        case .focusSpace(let target, let display):
            let base: String
            switch target {
            case .index(let number): base = String(localized: "Switch to space \(number)")
            case .next: base = String(localized: "Switch to next space")
            case .prev: base = String(localized: "Switch to previous space")
            case .recent: base = String(localized: "Switch to the last used space")
            case .name(let name): base = String(localized: "Switch to space \(name)", comment: "a space name")
            }
            return display.map { String(localized: "\(base) on display \($0.text)", comment: "a command title and a display") } ?? base
        case .focusDisplay(let target):
            switch target {
            case .number(let number): return String(localized: "Focus display \(number)")
            case .next: return String(localized: "Focus the next display")
            case .prev: return String(localized: "Focus the previous display")
            case .recent: return String(localized: "Focus the last used display")
            }
        case .moveWindowToDisplay(let target, let follow):
            let base: String
            switch target {
            case .number(let number): base = String(localized: "Move the window to display \(number)")
            case .next: base = String(localized: "Move the window to the next display")
            case .prev: base = String(localized: "Move the window to the previous display")
            case .recent: base = String(localized: "Move the window to the last used display")
            }
            return Self.withFollow(base, follow)
        case .toggleGaps: return String(localized: "Turn the gaps of the space off or on")
        case .setSpaceGaps(let inner, let outer):
            switch (inner, outer) {
            case let (inner?, outer?): return String(localized: "Space inner gaps \(inner.phrase), outer gaps \(outer.phrase)")
            case let (inner?, nil): return String(localized: "Space inner gaps \(inner.phrase)")
            case let (nil, outer?): return String(localized: "Space outer gaps \(outer.phrase)")
            case (nil, nil): return String(localized: "Space gaps")
            }
        case .createSpace: return String(localized: "Create a new space")
        case .destroySpace(let index): return index.map { String(localized: "Remove space \($0)") } ?? String(localized: "Remove the current space")
        case .swapSpace(let target): return String(localized: "Swap this space with space \(target.text)")
        case .moveSpaceContent(let target): return String(localized: "Move this space to space \(target.text)")
        case .tileSpace(let index): return index.map { String(localized: "Tile space \($0)") } ?? String(localized: "Tile current space")
        case .balanceSpace: return String(localized: "Balance window sizes of the space")
        case .raiseFloating: return String(localized: "Bring the floating windows of the space to the front")
        case .toggleAutoBalance: return String(localized: "Turn automatic balancing on or off")
        case .toggleControlBar: return String(localized: "Show or hide the control bar")
        case .moveWindow(let target, let follow, let wholeApp, let windowID, let display):
            let base: String
            switch (target, wholeApp ? nil : windowID) {
            case (.index(let number), _) where wholeApp: base = String(localized: "Move all windows of the focused app to space \(number)")
            case (.next, _) where wholeApp: base = String(localized: "Move all windows of the focused app to the next space")
            case (.prev, _) where wholeApp: base = String(localized: "Move all windows of the focused app to the previous space")
            case (.recent, _) where wholeApp: base = String(localized: "Move all windows of the focused app to the last used space")
            case (.index(let number), let id?): base = String(localized: "Move window \(id) to space \(number)")
            case (.next, let id?): base = String(localized: "Move window \(id) to the next space")
            case (.prev, let id?): base = String(localized: "Move window \(id) to the previous space")
            case (.recent, let id?): base = String(localized: "Move window \(id) to the last used space")
            case (.index(let number), nil): base = String(localized: "Move focused window to space \(number)")
            case (.next, nil): base = String(localized: "Move focused window to the next space")
            case (.prev, nil): base = String(localized: "Move focused window to the previous space")
            case (.recent, nil): base = String(localized: "Move focused window to the last used space")
            case (.name(let name), _) where wholeApp: base = String(localized: "Move all windows of the focused app to space \(name)", comment: "a space name")
            case (.name(let name), let id?): base = String(localized: "Move window \(id) to space \(name)", comment: "a window number and a space name")
            case (.name(let name), nil): base = String(localized: "Move focused window to space \(name)", comment: "a space name")
            }
            let onDisplay = display.map { String(localized: "\(base) on display \($0.text)", comment: "a command title and a display") } ?? base
            return Self.withFollow(onDisplay, follow)
        case .toggleFloat(let app, let windowID, let grid):
            let base: String
            switch (app, windowID) {
            case (true, let id?): base = String(localized: "Toggle floating for the app of window \(String(id))", comment: "a window number")
            case (true, nil): base = String(localized: "Toggle floating for the focused app")
            case (false, let id?): base = String(localized: "Toggle floating for window \(String(id))", comment: "a window number")
            case (false, nil): base = String(localized: "Toggle floating for the focused window")
            }
            return grid.map { String(localized: "\(base), on the grid \($0.text)", comment: "a command title and a grid") } ?? base
        case .windowMenu: return String(localized: "Open the window menu at the focused window")
        case .focusWindow(let target): return String(localized: "Focus \(target.phrase)", comment: "focus + the window a target names")
        case .toggleZoom(let fullscreen):
            return fullscreen ? String(localized: "Fill the space") : String(localized: "Fill the parent area")
        case .toggleSplit: return String(localized: "Toggle split direction")
        case .toggleAllSpaces(let windowID):
            return windowID.map { String(localized: "Toggle all spaces for the app of window \(String($0))", comment: "a window number") }
                ?? String(localized: "Toggle all spaces for the focused app")
        case .gridWindow(let grid): return String(localized: "Move & resize the window to the grid \(grid.text)")
        case .centerWindow: return String(localized: "Center the window")
        case .setRatio(let value, let relative):
            return relative ? (value > 0 ? String(localized: "Enlarge the window's share") : String(localized: "Shrink the window's share"))
                            : String(localized: "Set the window's share to \(Int((value * 100).rounded())) %")
        case .stepRatio(let forward): return forward ? String(localized: "Next width step") : String(localized: "Previous width step")
        case .setHeight(let value, let relative):
            return relative ? (value > 0 ? String(localized: "Make the window taller in its column") : String(localized: "Make the window shorter in its column"))
                            : String(localized: "Set the window's height in its column to \(Int((value * 100).rounded())) %")
        case .stepHeight(let forward): return forward ? String(localized: "Next height step") : String(localized: "Previous height step")
        case .moveWindowBy(let dx, let dy): return String(localized: "Move the window by \(dx), \(dy) points")
        case .closeWindow(let id): return id.map { String(localized: "Close window \($0)") } ?? String(localized: "Close the focused window")
        case .minimizeWindow(let id, let minimized):
            switch (minimized, id) {
            case (true, let id?): return String(localized: "Minimize window \(id)")
            case (true, nil): return String(localized: "Minimize the focused window")
            case (false, let id?): return String(localized: "Unminimize window \(id)")
            case (false, nil): return String(localized: "Unminimize the focused window")
            }
        case .preselect(let direction):
            switch direction {
            case .west: return String(localized: "Insert next window left")
            case .east: return String(localized: "Insert next window right")
            case .north: return String(localized: "Insert next window above")
            case .south: return String(localized: "Insert next window below")
            }
        case .swapWithMain: return String(localized: "Swap with the main window")
        case .changeMainCount(let delta):
            return delta > 0 ? String(localized: "Add \(delta) windows to the main area") : String(localized: "Remove \(-delta) windows from the main area")
        case .changeMainRatio(let delta): return delta > 0 ? String(localized: "Expand main area") : String(localized: "Shrink main area")
        case .swapWindow(let target): return String(localized: "Swap with \(target.phrase)", comment: "swap + the window a target names")
        case .warpWindow(let target): return String(localized: "Move the window into the area of \(target.phrase)", comment: "warp + the window a target names")
        case .stackWindow(let target): return String(localized: "Stack the window onto \(target.phrase)", comment: "stack + the window a target names")
        case .unstackWindow: return String(localized: "Take the window out of its stack")
        case .toggleNativeFullScreen: return String(localized: "Toggle macOS full screen")
        case .toggleMissionControl(.missionControl): return String(localized: "Toggle Mission Control")
        case .toggleMissionControl(.showDesktop): return String(localized: "Toggle Show Desktop")
        case .toggleMissionControl(.expose): return String(localized: "Toggle App Exposé")
        case .resizeWindow(let direction, let points):
            let name = direction.localizedName
            return points >= 0 ? String(localized: "Grow \(name) by \(points) points") : String(localized: "Shrink from \(name) by \(-points) points")
        case .setLayout(let choice, let space):
            let name: String
            switch choice {
            case .mode(let mode): name = String(localized: "Layout \(mode.shortName)")
            case .next: name = String(localized: "Next layout")
            case .prev: name = String(localized: "Previous layout")
            case .recent: name = String(localized: "Back to the last used layout")
            case .reset: name = String(localized: "Back to the saved layout")
            case .save: name = String(localized: "Save the layout for the space")
            }
            return space.map { String(localized: "\(name) for space \($0)", comment: "a layout choice and a space number") } ?? name
        case .saveLayoutPreset(let saving): return String(localized: "Save the arrangement as layout \(saving.name)")
        case .applyLayoutPreset(let name, _): return String(localized: "Arrange by layout \(name)")
        case .clearLayoutPreset: return String(localized: "Stop using the saved layout of the space")
        case .openLayoutPlace(let app, _): return String(localized: "Open \(app) for its place in the layout")
        case .showOverview: return String(localized: "Show an overview of the space's windows")
        case .chooseLayoutPreset: return String(localized: "Choose a saved layout")
        case .askToSaveLayoutPreset: return String(localized: "Save the arrangement as a layout…")
        case .promoteWindow: return String(localized: "Make main window")
        case .rotateSpace(let degrees): return String(localized: "Rotate the layout by \(degrees)°")
        case .mirrorSpace(let axis):
            return axis == .horizontal ? String(localized: "Flip the layout horizontally") : String(localized: "Flip the layout vertically")
        case .querySpaces: return String(localized: "List spaces")
        case .queryDisplays: return String(localized: "List displays")
        case .labelWindow(let name): return name.map { String(localized: "Label the window \($0)") } ?? String(localized: "Remove the window's label")
        case .labelSpace(let name): return name.map { String(localized: "Name the space \($0)") } ?? String(localized: "Remove the space's name")
        case .queryWindows(let space, _, _): return space.map { String(localized: "List windows of space \($0)") } ?? String(localized: "List windows")
        case .queryCapabilities: return String(localized: "List features")
        case .inspectWindow(let id): return id.map { String(localized: "Explain window \($0)") } ?? String(localized: "Explain the focused window")
        case .reloadConfig: return String(localized: "Reload the configuration")
        case .applyRules: return String(localized: "Apply window rules now")
        case .addRule(_, let oneShot): return oneShot ? String(localized: "Apply a window rule once") : String(localized: "Add a window rule")
        case .removeRule(let rule): return String(localized: "Remove window rule \(rule)")
        case .queryRules: return String(localized: "List window rules")
        case .querySignals: return String(localized: "List signals")
        case .refresh: return String(localized: "Refresh the menu bar")
        case .openSettings: return String(localized: "Open Settings")
        case .doctor: return String(localized: "Report for support")
        case .checkForUpdate: return String(localized: "Check for updates")
        case .installUpdate: return String(localized: "Install the update")
        case .help(let domain): return domain.map { String(localized: "List the \($0) commands") } ?? String(localized: "List the commands")
        case .openApp(let opening): return String(localized: "Open \(opening.app)", comment: "an app name")
        case .sendKey(let combo): return String(localized: "Send the keys \(combo.displayString)")
        case .typeText(let text): return String(localized: "Type \"\(text)\"")
        case .setShortcutMode(let name?): return String(localized: "Shortcut mode \(name)", comment: "a mode name")
        case .setShortcutMode(nil): return String(localized: "Back to the default shortcuts")
        case .queryShortcuts: return String(localized: "List shortcuts")
        }
    }

    private static func withFollow(_ title: String, _ follow: Bool?) -> String {
        switch follow {
        case true?: return String(localized: "\(title) and follow", comment: "a move command title, then the focus goes along")
        case false?: return String(localized: "\(title) and stay", comment: "a move command title, the focus stays")
        case nil: return title
        }
    }
}

/// A new value for a space's inner or outer gap: points, a change by points, or back to the configured value
nonisolated enum GapChange: Hashable {
    case points(Double)
    case by(Double)
    case reset

    /// "8", "+2", "-2" or "reset"
    init?(_ word: String) {
        if word == "reset" { self = .reset; return }
        guard let value = Double(word), value.isFinite else { return nil }
        if word.hasPrefix("+") || word.hasPrefix("-") {
            guard value != 0 else { return nil }
            self = .by(value)
        } else {
            self = .points(value)
        }
    }

    /// The value after the change from `current`, within `range` (0 to 200 points for the inner gap)
    func applied(to current: CGFloat, configured: CGFloat, within range: ClosedRange<Double> = AppConfig.gapRange) -> CGFloat {
        switch self {
        case .points(let value): return min(max(value, range.lowerBound), range.upperBound)
        case .by(let delta): return min(max(current + delta, range.lowerBound), range.upperBound)
        case .reset: return configured
        }
    }

    /// The outer gap after the change, edge by edge, within 0 to 1000 points
    func applied(to current: EdgeGaps, configured: EdgeGaps) -> EdgeGaps {
        let range = AppConfig.outerGapRange
        return EdgeGaps(top: applied(to: current.top, configured: configured.top, within: range),
                        right: applied(to: current.right, configured: configured.right, within: range),
                        bottom: applied(to: current.bottom, configured: configured.bottom, within: range),
                        left: applied(to: current.left, configured: configured.left, within: range))
    }

    var text: String {
        let format = { (value: Double) in value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)) }
        switch self {
        case .points(let value): return format(value)
        case .by(let delta): return (delta > 0 ? "+" : "") + format(delta)
        case .reset: return "reset"
        }
    }

    /// For titles: "8 pt", "+2 pt", "as configured"
    var phrase: String { self == .reset ? String(localized: "as configured") : String(localized: "\(text) pt") }
}
