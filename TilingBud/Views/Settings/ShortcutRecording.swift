// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutRecording.swift
//  TilingBud
//
//  Recording new keys for a command in Settings, on the Shortcuts page and in a space's details: while it records,
//  TilingBud's shortcuts are suspended and the next key press is taken. The new keys replace the command's old ones;
//  keys another command has move over after asking. Closing the window resumes the shortcuts, which ends recording.
//

import SwiftUI
import AppKit
import Combine

/// What keys are recorded for: an action in `[shortcuts]` or in a mode's table
struct ShortcutTarget: Hashable {
    var action: ShortcutAction
    var table = "shortcuts"
}

@MainActor
final class ShortcutRecording: ObservableObject {
    /// The action whose keys are being recorded
    @Published private(set) var target: ShortcutTarget?
    /// Why the last press was not taken
    @Published var warning: String?
    /// Keys that another action has, with the commands that do the same as the target; they wait for the user's answer
    @Published var pendingMove: (combo: KeyCombo, target: ShortcutTarget, sameAs: Set<Command>, from: ShortcutAction)?

    /// The command of `[shortcuts]` whose keys are being recorded
    var recording: Command? { target?.table == "shortcuts" ? target?.action.command : nil }

    /// Commands that do the same as the recorded one in other words (a space by number and by name); their keys
    /// are replaced too
    private var recordingSameAs: Set<Command> = []
    private var monitor: Any?
    private let configuration: ConfigStore
    private let controller: ShortcutController
    private var suspension: AnyCancellable?

    convenience init() {
        self.init(configuration: .shared, controller: .shared)
    }

    init(configuration: ConfigStore, controller: ShortcutController) {
        self.configuration = configuration
        self.controller = controller
        suspension = controller.$isSuspended.sink { [weak self] suspended in
            if !suspended, self?.target != nil { self?.stop() }
        }
    }

    /// Starts recording for the command of `[shortcuts]`, or stops when it is recording for it already
    func toggle(_ action: Command, sameAs: Set<Command> = []) {
        toggle(ShortcutTarget(action: .command(action)), sameAs: sameAs)
    }

    /// Starts recording for the target, or stops when it is recording for it already
    func toggle(_ target: ShortcutTarget, sameAs: Set<Command> = []) {
        self.target == target ? stop() : start(target, sameAs: sameAs)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard target != nil else { return }
        target = nil
        controller.resume()
    }

    /// Removes every key of the command and of the commands that do the same
    func clear(_ action: Command, sameAs: Set<Command> = []) {
        let commands = sameAs.union([action])
        for binding in configuration.config.shortcuts where binding.command.map(commands.contains) == true {
            configuration.removeValue(forKey: binding.key, inTable: "shortcuts")
        }
    }

    /// The question while keys wait to move over from another action
    var pendingMoveTitle: String {
        guard let pendingMove else { return "" }
        return String(localized: "\(pendingMove.combo.displayString) is the shortcut of \"\(pendingMove.from.title)\". Use it for \"\(pendingMove.target.action.title)\" instead?")
    }

    func confirmMove() {
        if let pendingMove { assign(pendingMove.combo, to: pendingMove.target, sameAs: pendingMove.sameAs) }
        pendingMove = nil
    }

    private func start(_ target: ShortcutTarget, sameAs: Set<Command>) {
        stop()
        self.target = target
        recordingSameAs = sameAs
        warning = nil
        controller.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
            return nil   // the key press is used up by recording
        }
    }

    private func handle(_ event: NSEvent) {
        guard let target else { return }
        if event.keyCode == 53 { stop(); return }   // escape

        // NSEvent's modifier flags have the bits of CGEvent's
        let combo = KeyCombo(keyCode: Int(event.keyCode), eventFlagBits: UInt64(event.modifierFlags.rawValue))
        stop()

        guard KeyCombo.parse(combo.description) == combo else {
            warning = String(localized: "This key cannot be used in a shortcut.")
            return
        }
        // In a mode the other shortcuts are off, so plain keys are fine there
        guard !combo.modifiers.isEmpty || combo.isFunctionKey || target.table != "shortcuts" else {
            warning = String(localized: "Add at least one modifier key (⌃ ⌥ ⇧ ⌘).")
            return
        }
        place(combo, for: target, sameAs: recordingSameAs)
    }

    /// Binds the keys to the command of `[shortcuts]` and the commands that do the same
    func place(_ combo: KeyCombo, for action: Command, sameAs: Set<Command>) {
        place(combo, for: ShortcutTarget(action: .command(action)), sameAs: sameAs)
    }

    /// Binds the keys to the target and the commands that do the same; asks first when another action has them
    func place(_ combo: KeyCombo, for target: ShortcutTarget, sameAs: Set<Command>) {
        if let other = bindings(in: target.table).first(where: { $0.combo == combo && !ShortcutAssignment.isOwn($0, action: target.action, sameAs: sameAs) }) {
            pendingMove = (combo, target, sameAs, other.action)
        } else {
            assign(combo, to: target, sameAs: sameAs)
        }
    }

    /// The bindings of `[shortcuts]` or of a mode's table
    private func bindings(in table: String) -> [ShortcutBinding] {
        let config = configuration.config
        return table == "shortcuts" ? config.shortcuts
            : config.shortcutModes.first { ShortcutTable.modePrefix + $0.name == table }?.bindings ?? []
    }

    /// The new keys take over the options of the action's earlier binding (apps, pass)
    private func assign(_ combo: KeyCombo, to target: ShortcutTarget, sameAs: Set<Command>) {
        let bindings = bindings(in: target.table)
        let change = ShortcutAssignment.assign(combo, to: target.action, sameAs: sameAs, bindings: bindings)
        var binding = ShortcutBinding(combo: combo, action: target.action, line: 0)
        if let earlier = bindings.first(where: { ShortcutAssignment.isOwn($0, action: target.action, sameAs: sameAs) }) {
            binding.passesKey = earlier.passesKey
            binding.apps = earlier.apps
            binding.exceptApps = earlier.exceptApps
            binding.everyMode = earlier.everyMode
        }
        for key in change.removedKeys { configuration.removeValue(forKey: key, inTable: target.table) }
        configuration.setValue(ShortcutTable.value(of: binding), forKey: combo.description, inTable: target.table)
    }
}

/// The commands of a space's shortcut rows, on the Shortcuts page and in a space's details: switching to the space,
/// moving the focused window there and moving it there with the space shown. A row records with the space's reference
/// and also holds the shortcuts that reach the space another way, by number or by name.
struct SpaceShortcutRows {
    let reference: SpaceTarget
    let references: [SpaceTarget]

    var switchCommand: Command { .focusSpace(reference) }
    var moveCommand: Command { Self.move(to: reference, follow: nil) }
    var followCommand: Command { Self.move(to: reference, follow: true) }
    var switchCommands: Set<Command> { Set(references.map { .focusSpace($0) }) }
    var moveCommands: Set<Command> { Set(references.map { Self.move(to: $0, follow: nil) }) }
    var followCommands: Set<Command> { Set(references.map { Self.move(to: $0, follow: true) }) }

    private static func move(to space: SpaceTarget, follow: Bool?) -> Command {
        .moveWindow(to: space, follow: follow, wholeApp: false, windowID: nil)
    }
}

/// The shortcut of one command, recorded where the command is explained (a space's details, a Layout section); the
/// Shortcuts page lists the same shortcuts. `sameAs` holds commands that do the same and count as its shortcuts.
struct ShortcutRecorderField: View {
    @ObservedObject private var configuration = ConfigStore.shared
    @ObservedObject var recorder: ShortcutRecording
    let command: Command
    var sameAs: Set<Command> = []

    var body: some View {
        let matching = sameAs.union([command])
        let combos = configuration.config.shortcuts.filter { $0.command.map(matching.contains) == true }.map(\.combo)
        HStack {
            ShortcutField(combos: combos, isRecording: recorder.recording == command) {
                recorder.toggle(command, sameAs: matching)
            }
            Button {
                recorder.clear(command, sameAs: matching)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove the shortcut")
            .opacity(combos.isEmpty ? 0 : 1)
            .disabled(combos.isEmpty)
        }
    }
}

extension View {
    /// Asks before keys move over from another command (`ShortcutRecording.pendingMove`)
    func confirmsShortcutMove(_ recorder: ShortcutRecording) -> some View {
        confirmationDialog(recorder.pendingMoveTitle, isPresented: Binding(get: { recorder.pendingMove != nil },
                                                                           set: { if !$0 { recorder.pendingMove = nil } })) {
            Button("Move Shortcut") { recorder.confirmMove() }
        } message: {
            Text("The other action keeps no shortcut.")
        }
    }
}
