import AppKit
import SwiftUI

struct PinchMinimizeMonitor: NSViewRepresentable {
    let enabled: Bool
    let onBegan: () -> Void
    let onProgress: (CGFloat) -> Void
    let onMinimize: () -> Void

    func makeNSView(context: Context) -> PinchView { PinchView() }

    func updateNSView(_ view: PinchView, context: Context) {
        view.configure(enabled: enabled, onBegan: onBegan, onProgress: onProgress, onMinimize: onMinimize)
    }

    final class PinchView: NSView {
        private static let triggerThreshold: CGFloat = -0.18
        private static let releaseThreshold: CGFloat = -0.13

        private var enabled = false
        private var onBegan: (() -> Void)?
        private var onProgress: ((CGFloat) -> Void)?
        private var onMinimize: (() -> Void)?
        private var monitor: Any?
        private var cumulative: CGFloat = 0
        private var triggered = false
        private var trackingPinchIn = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(
            enabled: Bool,
            onBegan: @escaping () -> Void,
            onProgress: @escaping (CGFloat) -> Void,
            onMinimize: @escaping () -> Void
        ) {
            self.enabled = enabled
            self.onBegan = onBegan
            self.onProgress = onProgress
            self.onMinimize = onMinimize
            if !enabled {
                resetGesture(notifyZero: false)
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
                return handle(event) ? nil : event
            }
        }

        private func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            resetGesture(notifyZero: true)
        }

        private func resetGesture(notifyZero: Bool) {
            let wasTracking = trackingPinchIn
            cumulative = 0
            triggered = false
            trackingPinchIn = false
            if notifyZero && wasTracking {
                onProgress?(0)
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            if event.phase.contains(.began) {
                cumulative = 0
                triggered = false
                trackingPinchIn = false
            }

            if event.phase.contains(.cancelled) {
                resetGesture(notifyZero: true)
                return false
            }

            if triggered {
                if event.phase.contains(.ended) {
                    resetGesture(notifyZero: false)
                }
                return true
            }

            cumulative += event.magnification

            if cumulative < -0.015 {
                if !trackingPinchIn {
                    trackingPinchIn = true
                    onBegan?()
                }
                let progress = min(1, max(0, cumulative / Self.triggerThreshold))
                onProgress?(progress)

                if cumulative <= Self.triggerThreshold {
                    triggered = true
                    trackingPinchIn = false
                    // Do NOT reset progress to 0 before minimizing; BrowserView hands off
                    // synchronously from the pinched scale to MinimizingTabFlightView.
                    onMinimize?()
                    return true
                }
            } else if trackingPinchIn {
                onProgress?(0)
                trackingPinchIn = false
            }

            if event.phase.contains(.ended) {
                let shouldMinimize = trackingPinchIn && cumulative <= Self.releaseThreshold
                if shouldMinimize {
                    resetGesture(notifyZero: false)
                    onMinimize?()
                    return true
                }
                resetGesture(notifyZero: true)
            }

            return trackingPinchIn
        }
    }
}
