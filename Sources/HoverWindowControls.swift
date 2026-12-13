import AppKit
import SwiftUI

struct HoverWindowControls: NSViewRepresentable {
    let videoFullscreen: Bool

    func makeNSView(context: Context) -> TrackingView { TrackingView() }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.videoFullscreen = videoFullscreen
    }

    final class TrackingView: NSView {
        private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        private static let revealDepth: CGFloat = 8

        var videoFullscreen = false {
            didSet { if oldValue != videoFullscreen { hideControls() } }
        }

        private var monitor: Any?
        private var trackingArea: NSTrackingArea?
        private var previouslyAcceptedMouseMoves = false
        private var revealed = false
        private var cachedButtonBounds: NSRect = .null

        private var nativeFullscreen: Bool { window?.styleMask.contains(.fullScreen) == true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window, let window {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                NotificationCenter.default.removeObserver(self, name: nil, object: window)
                window.acceptsMouseMovedEvents = previouslyAcceptedMouseMoves
                if !nativeFullscreen { setButtonsHidden(false) }
                revealed = false
                cachedButtonBounds = .null
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, monitor == nil else { return }

            previouslyAcceptedMouseMoves = window.acceptsMouseMovedEvents
            window.acceptsMouseMovedEvents = true
            let notifications = NotificationCenter.default
            notifications.addObserver(self, selector: #selector(resetVisibility(_:)),
                                      name: NSWindow.didResignKeyNotification, object: window)
            notifications.addObserver(self, selector: #selector(windowWillEnterFullscreen(_:)),
                                      name: NSWindow.willEnterFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(resetVisibility(_:)),
                                      name: NSWindow.didExitFullScreenNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.track(event)
                return event
            }
            hideControls()
        }

        override func layout() {
            super.layout()
            cachedButtonBounds = .null
            if !nativeFullscreen { setButtonsHidden(!revealed || videoFullscreen) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard trackingArea == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { track(event) }
        override func mouseExited(with event: NSEvent) { track(event) }

        private func track(_ event: NSEvent) {
            guard let window, event.window === window, window.isKeyWindow, !nativeFullscreen, !videoFullscreen else { return }
            let location = event.locationInWindow
            let top = window.frame.height
            // Fast path: skip button geometry work when cursor is below the reveal strip and controls are hidden.
            if !revealed && location.y < top - Self.revealDepth { return }

            if cachedButtonBounds.isNull {
                var union = NSRect.null
                for type in Self.buttonTypes {
                    if let button = window.standardWindowButton(type) {
                        union = union.union(button.convert(button.bounds, to: nil))
                    }
                }
                cachedButtonBounds = union
            }
            guard !cachedButtonBounds.isNull else { return }

            // Enter at the top edge so reaching a page control from below leaves that control clickable.
            let bottom = revealed ? min(cachedButtonBounds.minY - 2, top - Self.revealDepth) : top - Self.revealDepth
            let hoverBounds = NSRect(x: 0, y: bottom, width: cachedButtonBounds.maxX + 8, height: top - bottom)
            let nextRevealed = hoverBounds.contains(location)
            guard nextRevealed != revealed else { return }
            revealed = nextRevealed
            setButtonsHidden(!revealed)
        }

        private func setButtonsHidden(_ hidden: Bool) {
            guard let window else { return }
            for type in Self.buttonTypes {
                guard let button = window.standardWindowButton(type), button.isHidden != hidden else { continue }
                button.isHidden = hidden
            }
        }

        private func hideControls() {
            revealed = false
            if !nativeFullscreen { setButtonsHidden(true) }
        }

        @objc private func resetVisibility(_ notification: Notification) { hideControls() }

        @objc private func windowWillEnterFullscreen(_ notification: Notification) {
            revealed = false
            setButtonsHidden(false)
        }
    }
}
