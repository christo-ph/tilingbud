// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutOpenerTests.swift
//  TilingBudTests
//
//  Opening what the free places of a saved layout wait for, on a fake desktop: apps start with their document, a
//  running app gets one new window per place from its menu, an app that opens its own window leaves no empty one
//  behind, an app with one window brings it over, and every window comes to the layout's space.
//

import XCTest
@testable import TilingBud

@MainActor
final class LayoutOpenerTests: XCTestCase {

    /// The apps and their windows; a new window appears where the real app would make one
    private final class Desktop {
        var running: [String: pid_t] = [:]
        var windows: [pid_t: Set<Int>] = [:]
        var nextWindow = 100
        /// Processes whose "New Window" entry was chosen
        var newWindowRequests: [pid_t] = []
        var opened: [AppOpening] = []
        var closed: [Int] = []
        var handedOver: [(from: Int, to: Int)] = []
        var broughtHere: [Int] = []
        /// Apps that open a document in a window of their own, as an editor opens a folder
        var ownWindowApps: Set<String> = []
        /// Apps that never show a window
        var silentApps: Set<String> = []
        /// Apps without a "New Window" entry, as Reminders, by process
        var singleWindowApps: Set<pid_t> = []
        /// Windows on another space than the layout's
        var elsewhere: Set<Int> = []
        /// Windows that cannot be moved to the layout's space
        var stuck: Set<Int> = []
        private var nextPID: pid_t = 50

        func addWindow(_ pid: pid_t) {
            windows[pid, default: []].insert(nextWindow)
            nextWindow += 1
        }

        func opener() -> LayoutOpener {
            var apps = AppLauncher()
            apps.runningApps = { [unowned self] in
                running.map { AppLauncher.RunningApp(name: $0.key, bundleID: nil, url: URL(fileURLWithPath: "/Applications/\($0.key).app"), pid: $0.value) }
            }
            apps.installedApps = { ["Safari", "iTerm", "Code", "Silent"].map { URL(fileURLWithPath: "/Applications/\($0).app") } }
            apps.urlForBundleID = { _ in nil }
            apps.open = { [unowned self] url, opening in
                opened.append(opening)
                let name = url.deletingPathExtension().lastPathComponent
                guard !silentApps.contains(name) else {
                    running[name] = running[name] ?? nextPID
                    nextPID += 1
                    return
                }
                if let pid = running[name] {
                    if ownWindowApps.contains(name) { addWindow(pid) }
                } else {
                    running[name] = nextPID
                    addWindow(nextPID)
                    nextPID += 1
                }
            }
            var timing = LayoutOpener.Timing()
            timing.step = .milliseconds(5)
            timing.start = .milliseconds(60)
            timing.window = .milliseconds(60)
            timing.ownWindow = .milliseconds(30)
            return LayoutOpener(apps: apps,
                                windowsOfApp: { [unowned self] pid in windows[pid] ?? [] },
                                openNewWindow: { [unowned self] pid in
                                    guard !singleWindowApps.contains(pid) else { return false }
                                    newWindowRequests.append(pid)
                                    addWindow(pid)
                                    return true
                                },
                                closeWindow: { [unowned self] id in
                                    closed.append(id)
                                    for pid in windows.keys { windows[pid]?.remove(id) }
                                },
                                handOver: { [unowned self] from, to in handedOver.append((from, to)) },
                                isHere: { [unowned self] in !elsewhere.contains($0) },
                                bringHere: { [unowned self] id in
                                    guard !stuck.contains(id) else { return false }
                                    if elsewhere.remove(id) != nil { broughtHere.append(id) }
                                    return true
                                },
                                timing: timing)
        }
    }

    func testTwoPlacesOfARunningAppGetTwoNewWindowsEachWithItsPage() async {
        let desktop = Desktop()
        desktop.running["Safari"] = 10
        desktop.windows[10] = [1]
        let places = [PlaceMatch(app: "Safari", url: "https://a.example"), PlaceMatch(app: "Safari", url: "https://b.example")]
        let notOpened = await desktop.opener().open(places).notOpened
        XCTAssertEqual(notOpened, [])
        XCTAssertEqual(desktop.newWindowRequests, [10, 10], "one new window per place, from the menu")
        XCTAssertEqual(desktop.opened.map(\.url), ["https://a.example", "https://b.example"])
        XCTAssertEqual(desktop.windows[10]?.count, 3, "the window that was there stays")
        XCTAssertEqual(desktop.closed, [])
            }

    /// Reminders on another space: ⌘N made a reminder, not a window, and the window stayed there
    func testTheOnlyWindowOfAnAppWithoutANewWindowEntryComesOver() async {
        let desktop = Desktop()
        desktop.running["Reminders"] = 30
        desktop.windows[30] = [7]
        desktop.elsewhere = [7]
        desktop.singleWindowApps = [30]
        let report = await desktop.opener().open([PlaceMatch(app: "Reminders")])
        XCTAssertEqual(report, LayoutOpener.Report(broughtOver: ["Reminders"]), "said so, not counted as opened")
        XCTAssertEqual(desktop.broughtHere, [7])
        XCTAssertTrue(desktop.newWindowRequests.isEmpty)
    }

    func testAWindowThatOpenedElsewhereComesOverAndOneThatCannotIsNamed() async {
        let desktop = Desktop()
        desktop.running["Safari"] = 10
        desktop.windows[10] = [1]
        desktop.elsewhere = [100]
        let first = await desktop.opener().open([PlaceMatch(app: "Safari")]).notOpened
        XCTAssertEqual(first, [])
        XCTAssertEqual(desktop.broughtHere, [100])
        desktop.stuck = [101]
        desktop.elsewhere = [101]
        let second = await desktop.opener().open([PlaceMatch(app: "Safari")]).notOpened
        XCTAssertEqual(second, ["Safari"], "it stays on the other space")
    }

    func testAnAppWithOneWindowHereAlreadyGivesItToNoSecondPlace() async {
        let desktop = Desktop()
        desktop.running["Reminders"] = 30
        desktop.windows[30] = [7]
        desktop.singleWindowApps = [30]
        let notOpened = await desktop.opener().open([PlaceMatch(app: "Reminders")]).notOpened
        XCTAssertEqual(notOpened, ["Reminders"])
        XCTAssertTrue(desktop.broughtHere.isEmpty)
    }

    func testARunningAppWithoutWindowsAndWithoutTheEntryIsOpenedAgain() async {
        let desktop = Desktop()
        desktop.running["Safari"] = 10
        desktop.singleWindowApps = [10]
        desktop.ownWindowApps = ["Safari"]
        let notOpened = await desktop.opener().open([PlaceMatch(app: "Safari")]).notOpened
        XCTAssertEqual(notOpened, [])
        XCTAssertEqual(desktop.opened.count, 1, "opened again, as the Dock does")
    }

    func testAnAppThatDoesNotRunStartsAndASecondPlaceOfItGetsANewWindow() async {
        let desktop = Desktop()
        let notOpened = await desktop.opener().open([PlaceMatch(app: "iTerm", file: "~/code/demo"), PlaceMatch(app: "iTerm")]).notOpened
        XCTAssertEqual(notOpened, [])
        XCTAssertEqual(desktop.opened.map(\.file), ["~/code/demo"], "it starts with the folder")
        XCTAssertEqual(desktop.newWindowRequests.count, 1, "the second place gets a new window")
        XCTAssertEqual(desktop.windows.values.first?.count, 2)
    }

    func testARunningAppOpensAFolderInAWindowOfItsOwnWithoutAnEmptyOne() async {
        let desktop = Desktop()
        desktop.running["Code"] = 20
        desktop.windows[20] = [1]
        desktop.ownWindowApps = ["Code"]
        let folder = FileManager.default.temporaryDirectory.path
        let notOpened = await desktop.opener().open([PlaceMatch(app: "Code", file: folder)]).notOpened
        XCTAssertEqual(notOpened, [])
        XCTAssertEqual(desktop.newWindowRequests, [], "no window from the menu")
        XCTAssertEqual(desktop.opened.map(\.file), [folder])
        XCTAssertEqual(desktop.closed, [])
        XCTAssertEqual(desktop.windows[20], [1, 100])
    }

    func testAPlaceWithAProjectOpensItInAWindowOfItsOwnAndThenItsFile() async {
        let desktop = Desktop()
        desktop.running["Code"] = 20
        desktop.windows[20] = [1]
        desktop.ownWindowApps = ["Code"]
        let place = PlaceMatch(app: "Code", file: "~/p/notes.md", project: "~/p")
        let notOpened = await desktop.opener().open([place]).notOpened
        XCTAssertEqual(notOpened, [])
        XCTAssertEqual(desktop.opened.map(\.file), ["~/p", "~/p/notes.md"], "the project first, then its file")
        XCTAssertEqual(desktop.newWindowRequests, [], "no empty window from the menu")
        XCTAssertEqual(desktop.closed, [])
    }

    func testAnAppThatDoesNotRunStartsWithTheProjectOfThePlace() async {
        let desktop = Desktop()
        let notOpened = await desktop.opener().open([PlaceMatch(app: "Code", file: "~/p/notes.md", project: "~/p")]).notOpened
        XCTAssertEqual(notOpened, [])
        XCTAssertEqual(desktop.opened.map(\.file), ["~/p", "~/p/notes.md"])
    }

    func testTheEmptyWindowGoesWhenTheAppOpensTheDocumentInAWindowOfItsOwn() async {
        let desktop = Desktop()
        desktop.running["Code"] = 20
        desktop.windows[20] = [1]
        desktop.ownWindowApps = ["Code"]
        let notOpened = await desktop.opener().open([PlaceMatch(app: "Code", file: "~/code/demo")]).notOpened
        XCTAssertEqual(notOpened, [])
        XCTAssertEqual(desktop.closed, [100], "the window the menu made is closed")
        XCTAssertEqual(desktop.windows[20], [1, 101])
        XCTAssertEqual(desktop.handedOver.map(\.from), [100], "its place goes to the document's window first")
        XCTAssertEqual(desktop.handedOver.map(\.to), [101])
    }

    func testAPlaceWhoseAppIsMissingOrShowsNoWindowIsNamed() async {
        let desktop = Desktop()
        desktop.silentApps = ["Silent"]
        let notOpened = await desktop.opener().open([PlaceMatch(app: "Gone"), PlaceMatch(app: "Silent"), PlaceMatch(app: "Safari")]).notOpened
        XCTAssertEqual(notOpened, ["Gone", "Silent"])
    }
}
