// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DragMonitors.swift
//  TilingBud
//
//  The mouse as the layout needs it: a divider dragged or a window moved by the user is checked once the button is
//  up, and a window dragged onto another one is inserted there while a preview shows where.
//  A drag with the modifier held reaches no app and no mouse monitor: the window dragger reports it.
//

import AppKit

@MainActor
final class DragMonitors {

    private let preview: DropPreviewController
    private var monitors: [Any] = []

    /// - Parameter focus: Gives a window dragged with the modifier the focus
    init(layout: LayoutManager, windowDragger: WindowDragger, focus: @escaping (Int) -> Void) {
        let currentFrame = { (id: Int) in BorderController.systemLiveInfo(id)?.frame }
        let preview = DropPreviewController(
            layout: layout, overlay: DropPreviewWindow(), currentFrame: currentFrame,
            followDrags: { onDrag in
                let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { event in
                    guard let point = event.cgEvent?.location else { return }
                    MainActor.assumeIsolated { onDrag(point) }
                }
                return { if let monitor { NSEvent.removeMonitor(monitor) } }
            })
        self.preview = preview
        windowDragger.onStarted = { [weak layout, weak preview] windowID, point, moves in
            layout?.mousePressed(currentFrame: currentFrame)
            if moves { preview?.mouseDown(at: point) }
            focus(windowID)
        }
        windowDragger.onMoved = { [weak preview] point in preview?.mouseDragged(to: point) }
        windowDragger.onEnded = { [weak layout, weak preview] windowID, point in
            preview?.mouseUp()
            layout?.mouseReleased(currentFrame: currentFrame, pointer: point, pressed: windowID)
        }
        if let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak layout, weak preview] event in
            guard let point = event.cgEvent?.location else { return }
            MainActor.assumeIsolated {
                layout?.mousePressed(currentFrame: currentFrame)
                preview?.mouseDown(at: point)
            }
        }) { monitors.append(down) }
        if let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak layout, weak preview] event in
            let point = event.cgEvent?.location
            MainActor.assumeIsolated {
                let pressed = preview?.dragged
                preview?.mouseUp()
                layout?.mouseReleased(currentFrame: currentFrame, pointer: point, pressed: pressed)
            }
        }) { monitors.append(up) }
    }

    deinit {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
    }
}
