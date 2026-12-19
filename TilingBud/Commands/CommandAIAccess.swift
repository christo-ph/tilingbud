// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandAIAccess.swift
//  TilingBud
//
//  What an AI app may run through `tilingbud mcp`. The app decides it, so no version of the tool can loosen it, and
//  every new command has to be placed here to compile.
//

import Foundation

/// How a command is treated when an AI app sends it
nonisolated enum CommandAIAccess: Equatable {
    /// Runs as from the command line
    case allowed
    /// Runs only through `run_destructive`, which the AI app confirms with the user first
    case destructive
    /// Never runs for an AI app; the text names what it cannot run
    case refused(String)
}

nonisolated extension Command {

    /// Commands that send keys or text could reach a shell through Terminal, and a file, link or arguments handed to
    /// an app could start actions there; closing a window, removing a space or rule and saving over a layout are
    /// destructive. Everything else changes windows and spaces, or the configuration Settings can change back.
    var aiAccess: CommandAIAccess {
        switch self {
        case .sendKey: return .refused("key --send")
        case .typeText: return .refused("key --type")
        case .openApp(let opening):
            guard opening.file == nil, opening.url == nil, opening.arguments.isEmpty else {
                return .refused("app --open with --file, --url or --args")
            }
            return .allowed
        case .closeWindow, .destroySpace, .removeRule: return .destructive
        case .saveLayoutPreset(let saving): return saving.replace ? .destructive : .allowed
        case .focusSpace, .focusDisplay, .moveWindowToDisplay, .toggleGaps, .setSpaceGaps, .createSpace, .swapSpace,
             .moveSpaceContent, .tileSpace, .balanceSpace, .raiseFloating, .toggleAutoBalance, .toggleControlBar,
             .moveWindow, .toggleFloat, .windowMenu, .focusWindow, .swapWindow, .warpWindow, .stackWindow,
             .unstackWindow, .toggleNativeFullScreen, .toggleMissionControl, .toggleZoom, .toggleSplit,
             .toggleAllSpaces, .gridWindow, .centerWindow, .moveWindowBy, .minimizeWindow, .preselect, .swapWithMain,
             .changeMainCount, .changeMainRatio, .resizeWindow, .setRatio, .stepRatio, .setHeight, .stepHeight,
             .setLayout, .applyLayoutPreset, .clearLayoutPreset, .openLayoutPlace, .showOverview, .chooseLayoutPreset,
             .askToSaveLayoutPreset, .promoteWindow, .rotateSpace, .mirrorSpace, .querySpaces, .labelWindow,
             .labelSpace, .queryDisplays, .queryWindows, .queryCapabilities, .inspectWindow, .reloadConfig,
             .applyRules, .addRule, .queryRules, .querySignals, .refresh, .openSettings, .doctor, .checkForUpdate,
             .installUpdate, .help, .setShortcutMode, .queryShortcuts:
            return .allowed
        }
    }

    /// The domain and first flag of the command (`window --close`), without values: what the log may show of it
    var domainAndFlag: String {
        text.split(separator: " ").prefix(2).joined(separator: " ")
    }
}
