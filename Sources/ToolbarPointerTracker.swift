import AppKit
import SwiftUI

struct ToolbarPointerTracker: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onChange = onChange
    }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?

        private var monitor: Any?
        private var area: NSTrackingArea?
        private var pointerInside = false

        // This view only measures the toolbar. It must leave clicks and drags
        // to the controls drawn in front of it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window, let window {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification,
                                                          object: window)
                pointerInside = false
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, monitor == nil else { return }

            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                self?.track(event)
                return event
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area, area.rect == bounds { return }
            if let area { removeTrackingArea(area) }
            guard !bounds.isEmpty else {
                area = nil
                return
            }
            let next = NSTrackingArea(rect: bounds,
                                      options: [.mouseEnteredAndExited, .activeInKeyWindow, .enabledDuringMouseDrag],
                                      owner: self, userInfo: nil)
            area = next
            addTrackingArea(next)
        }

        override func mouseEntered(with event: NSEvent) { track(event) }
        override func mouseExited(with event: NSEvent) { track(event) }

        private func track(_ event: NSEvent) {
            guard let window, window.isKeyWindow, event.window === window else { return }
            let location = convert(event.locationInWindow, from: nil)
            report(bounds.contains(location))
        }

        @objc private func windowResignedKey(_ notification: Notification) { report(false) }

        private func report(_ inside: Bool) {
            guard inside != pointerInside else { return }
            pointerInside = inside
            onChange?(inside)
        }
    }
}
