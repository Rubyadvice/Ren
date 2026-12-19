import AppKit
import SwiftUI
import WebKit

/// Passively observes trackpad pinch-in (`.magnify`) gestures to toggle Ren's
/// distraction-free fullscreen mode (hiding/showing the floating toolbar, matching
/// iOS Ren) while preserving native `WKWebView` pinch-to-zoom in and out.
///
/// Crucially, every `.magnify` event (`.began`, `.changed`, `.ended`, `.cancelled`)
/// is always forwarded untouched to `WKWebView`. Swallowing events mid-gesture
/// leaves `WKWebView`'s magnification controller without a matching `.ended` event,
/// which permanently shifts the page viewport.
struct PinchFullscreenMonitor: NSViewRepresentable {
    let enabled: Bool
    let onToggleFullscreen: () -> Void

    func makeNSView(context: Context) -> PinchView { PinchView() }

    func updateNSView(_ view: PinchView, context: Context) {
        view.configure(enabled: enabled, onToggleFullscreen: onToggleFullscreen)
    }

    final class PinchView: NSView {
        private static let triggerThreshold: CGFloat = -0.18
        private static let releaseThreshold: CGFloat = -0.13
        private static let unzoomedTolerance: CGFloat = 1.01

        private var enabled = false
        private var onToggleFullscreen: (() -> Void)?
        private var monitor: Any?
        private var cumulative: CGFloat = 0
        private var triggered = false
        private var gestureOwnedByWebView = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(enabled: Bool, onToggleFullscreen: @escaping () -> Void) {
            self.enabled = enabled
            self.onToggleFullscreen = onToggleFullscreen
            if !enabled {
                resetGesture()
            }
            refreshMonitor()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { stopMonitoring() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refreshMonitor()
        }

        private func refreshMonitor() {
            guard enabled, window != nil else {
                stopMonitoring()
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow,
                      event.window == nil || event.window === window else { return event }
                self.observe(event, in: window)
                return event
            }
        }

        private func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            resetGesture()
        }

        private func resetGesture() {
            cumulative = 0
            triggered = false
            gestureOwnedByWebView = false
        }

        private func observe(_ event: NSEvent, in window: NSWindow) {
            let activeWebView = locateWebView(in: window, at: event.locationInWindow)
            let isPageZoomed = (activeWebView?.magnification ?? 1.0) > Self.unzoomedTolerance

            if event.phase.contains(.began) {
                resetGesture()
                // If the page is currently zoomed in, the entire pinch gesture belongs
                // to WKWebView so zooming back out to 1.0 never triggers fullscreen.
                if isPageZoomed {
                    gestureOwnedByWebView = true
                    return
                }
            }

            if event.phase.contains(.cancelled) {
                resetGesture()
                return
            }

            if gestureOwnedByWebView {
                if event.phase.contains(.ended) {
                    resetGesture()
                }
                return
            }

            if triggered {
                if event.phase.contains(.ended) {
                    resetGesture()
                }
                return
            }

            cumulative += event.magnification

            // If the user spreads fingers to zoom in (or WebKit has started magnifying),
            // yield the rest of this gesture to WKWebView.
            if isPageZoomed || event.magnification > 0.005 || cumulative > 0.015 {
                gestureOwnedByWebView = true
                if event.phase.contains(.ended) {
                    resetGesture()
                }
                return
            }

            if cumulative <= Self.triggerThreshold {
                triggered = true
                onToggleFullscreen?()
                return
            }

            if event.phase.contains(.ended) {
                let shouldToggle = cumulative <= Self.releaseThreshold
                resetGesture()
                if shouldToggle {
                    onToggleFullscreen?()
                }
            }
        }

        private func locateWebView(in window: NSWindow, at locationInWindow: NSPoint) -> WKWebView? {
            guard let contentView = window.contentView else { return nil }
            if let hit = contentView.hitTest(locationInWindow) {
                var current: NSView? = hit
                while let view = current {
                    if let wk = view as? WKWebView { return wk }
                    current = view.superview
                }
                if let nested = findVisibleWebView(in: hit) {
                    return nested
                }
            }
            return findVisibleWebView(in: contentView)
        }

        private func findVisibleWebView(in view: NSView) -> WKWebView? {
            if view.isHidden || view.alphaValue <= 0.01 { return nil }
            if let wk = view as? WKWebView { return wk }
            for sub in view.subviews.reversed() {
                if let found = findVisibleWebView(in: sub) { return found }
            }
            return nil
        }
    }
}
