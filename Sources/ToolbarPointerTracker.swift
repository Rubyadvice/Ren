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

        private var area: NSTrackingArea?
        private var pointerInside = false
        private weak var observedWindow: NSWindow?

        // This view only measures the toolbar. It must leave clicks and drags
        // to the controls drawn in front of it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== observedWindow, let observedWindow {
                NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification,
                                                          object: observedWindow)
                self.observedWindow = nil
                pointerInside = false
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, observedWindow !== window else { return }
            observedWindow = window
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard area == nil else { return }
            let next = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow, .enabledDuringMouseDrag],
                owner: self,
                userInfo: nil
            )
            area = next
            addTrackingArea(next)
        }

        override func mouseEntered(with event: NSEvent) { report(true) }
        override func mouseExited(with event: NSEvent) { report(false) }

        @objc private func windowResignedKey(_ notification: Notification) { report(false) }

        private func report(_ inside: Bool) {
            guard inside != pointerInside else { return }
            pointerInside = inside
            onChange?(inside)
        }
    }
}
