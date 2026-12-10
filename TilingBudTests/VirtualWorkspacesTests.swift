// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import TilingBud

final class VirtualWorkspacesTests: XCTestCase {

    private func desktop(_ id: Int, visible: Bool = false, focus: Bool = false, display: String = "D1",
                         type: Space.SpaceType = .float) -> Space {
        Space(id: id, index: id, label: "", type: type, display: display == "D1" ? 1 : 2, hasFocus: focus,
              isVisible: visible, displayIdentifier: display)
    }

    private func window(_ id: Int, on space: Int, x: Double = 100, focus: Bool = false,
                        state: WindowState = .shown, sticky: Bool = false) -> Window {
        Window(id: id, pid: id, app: "App", title: "", space: space,
               frame: .init(x: x, y: 50, w: 800, h: 600), hasFocus: focus, state: state, isSticky: sticky)
    }


    func testTheDesktopsBecomeWorkspacesAndWindowsFindTheirs() {
        var model = VirtualWorkspaces()
        let read = model.present(
            spaces: [desktop(1, visible: true, focus: true), desktop(2)],
            windows: [window(10, on: 1, focus: true), window(20, on: 2, state: .otherSpace)],
            isParked: { _ in false })

        XCTAssertEqual(read.spaces.map(\.index), [1, 2], "one workspace per desktop")
        XCTAssertEqual(read.spaces.map(\.isVisible), [true, false])
        XCTAssertEqual(read.spaces.map(\.stableID), ["workspace-1", "workspace-2"])
        XCTAssertEqual(read.windows.map(\.space), [VirtualWorkspaces.spaceID(of: 1), VirtualWorkspaces.spaceID(of: 2)])
        XCTAssertEqual(read.actions, [.gather(window: 20)], "the window of desktop 2 is brought over, into workspace 2")
    }

    func testAWindowOfAHiddenWorkspaceInViewIsParkedAndListedAsElsewhere() {
        var model = VirtualWorkspaces()
        _ = model.present(spaces: [desktop(1, visible: true, focus: true), desktop(2)], windows: [], isParked: { _ in false })
        model.assignment[30] = model.ids[1]
        let read = model.present(spaces: [desktop(1, visible: true, focus: true), desktop(2)],
                                 windows: [window(30, on: 1)], isParked: { _ in false })
        XCTAssertEqual(read.actions, [.park(window: 30)])
        XCTAssertEqual(read.windows.first?.state, .otherSpace, "nothing arranges it")

        let parked = model.present(spaces: [desktop(1, visible: true, focus: true), desktop(2)],
                                   windows: [window(30, on: 1)], isParked: { _ in true })
        XCTAssertTrue(parked.actions.isEmpty, "already parked")
    }

    func testTheFocusMovingToAParkedWindowShowsItsWorkspace() {
        var model = VirtualWorkspaces()
        let spaces = [desktop(1, visible: true, focus: true), desktop(2)]
        _ = model.present(spaces: spaces, windows: [window(10, on: 1, focus: true)], isParked: { _ in false })
        model.assignment[30] = model.ids[1]
        let read = model.present(spaces: spaces, windows: [window(10, on: 1), window(30, on: 1, focus: true)],
                                 isParked: { $0.id == 30 })
        XCTAssertEqual(read.actions, [.show(workspace: model.ids[1])])

        // The same window keeping the focus after a switch away from it is no reason to come back
        let again = model.present(spaces: spaces, windows: [window(10, on: 1), window(30, on: 1, focus: true)],
                                  isParked: { $0.id == 30 })
        XCTAssertTrue(again.actions.isEmpty)
    }

    func testNewWindowsJoinTheShownWorkspaceAndStickyAndFullScreenStayAsTheyAre() {
        var model = VirtualWorkspaces()
        let spaces = [desktop(1, visible: true, focus: true), desktop(2), desktop(7, type: .fullscreen)]
        _ = model.present(spaces: spaces, windows: [], isParked: { _ in false })
        _ = model.show(model.ids[1], on: "D1")
        let read = model.present(
            spaces: spaces,
            windows: [window(40, on: 1), window(41, on: 1, sticky: true), window(42, on: 7, state: .otherSpace)],
            isParked: { _ in false })
        XCTAssertEqual(model.assignment[40], model.ids[1])
        XCTAssertNil(model.assignment[41], "a window on all spaces belongs to none")
        XCTAssertEqual(read.windows.map(\.space), [VirtualWorkspaces.spaceID(of: model.ids[1]),
                                                   VirtualWorkspaces.spaceID(of: model.ids[1]), 7])
        XCTAssertEqual(read.spaces.last?.type, .fullscreen)
        XCTAssertEqual(read.spaces.last?.index, 3, "after the workspaces")
        XCTAssertTrue(read.actions.isEmpty)
    }

    func testEveryDisplayShowsItsOwnWorkspace() {
        var model = VirtualWorkspaces()
        let read = model.present(
            spaces: [desktop(1, visible: true, focus: true), desktop(5, visible: true, display: "D2")],
            windows: [], isParked: { _ in false })
        XCTAssertEqual(read.spaces.filter(\.isVisible).map(\.displayIdentifier), ["D1", "D2"])
        XCTAssertEqual(Set(model.shown.values).count, 2)
    }

    func testShowingAWorkspaceReportsTheOneThatGoes() {
        var model = VirtualWorkspaces()
        _ = model.present(spaces: [desktop(1, visible: true, focus: true), desktop(2), desktop(3)], windows: [],
                          isParked: { _ in false })
        let (first, second) = (model.ids[0], model.ids[1])
        XCTAssertEqual(model.show(second, on: "D1"), first)
        XCTAssertNil(model.show(second, on: "D1"), "already shown")
        XCTAssertEqual(model.home[second], "D1")
    }

    func testRemovingAWorkspaceHandsItsWindowsToTheOneBefore() {
        var model = VirtualWorkspaces()
        let (a, b) = (model.create(), model.create())
        model.assignment = [1: a, 2: b]
        XCTAssertEqual(model.remove(b), a)
        XCTAssertEqual(model.assignment[2], a)
        XCTAssertNil(model.remove(a), "the last one stays")

        let c = model.create()
        model.move(c, toPosition: 1)
        XCTAssertEqual(model.ids, [c, a])
    }

    func testParkingKeepsOnePointInViewAwayFromANeighbouringDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CGRect(x: 100, y: 50, width: 800, height: 600)

        let right = VirtualWorkspaces.parkingFrame(for: frame, edges: DisplayEdges(screen: screen, neighbours: []))
        XCTAssertEqual(right.minX, 1439)
        XCTAssertEqual(right.minY, 868, "in the bottom corner, 32 pt in view")
        let besideBelow = VirtualWorkspaces.parkingFrame(for: frame, edges: DisplayEdges(screen: screen, neighbours: [.bottom]))
        XCTAssertEqual(besideBelow.minY, 50, "a display below: at its height")
        XCTAssertTrue(VirtualWorkspaces.isParked(right, edges: DisplayEdges(screen: screen, neighbours: [])))

        let left = VirtualWorkspaces.parkingFrame(for: frame, edges: DisplayEdges(screen: screen, neighbours: [.right]))
        XCTAssertEqual(left.maxX, 1, "a display to the right: parked at the left")
        XCTAssertFalse(VirtualWorkspaces.isParked(frame, edges: DisplayEdges(screen: screen, neighbours: [])))
    }

    func testTheStateSurvivesARestart() throws {
        var model = VirtualWorkspaces()
        _ = model.present(spaces: [desktop(1, visible: true, focus: true), desktop(2)],
                          windows: [window(10, on: 1)], isParked: { _ in false })
        model.parked[10] = CGRect(x: 1, y: 2, width: 3, height: 4)
        let restored = try JSONDecoder().decode(VirtualWorkspaces.self, from: JSONEncoder().encode(model))
        XCTAssertEqual(restored, model)
    }
}
