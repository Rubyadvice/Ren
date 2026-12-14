import AppKit
import SwiftUI

struct PinchMinimizeMonitor: NSViewRepresentable {
    let enabled: Bool
    let onProgress: (CGFloat) -> Void
    let onMinimize: () -> Void

    func makeNSView(context: Context) -> PinchView { PinchView() }

    func updateNSView(_ view: PinchView, context: Context) {
        view.configure(enabled: enabled, onProgress: onProgress, onMinimize: onMinimize)
    }

    final class PinchView: NSView {
        private static let triggerThreshold: CGFloat = -0.22
        private static let releaseThreshold: CGFloat = -0.16

        private var enabled = false
        private var onProgress: ((CGFloat) -> Void)?
        private var onMinimize: (() -> Void)?
        private var monitor: Any?
        private var cumulative: CGFloat = 0
        private var triggered = false
        private var trackingPinchIn = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(enabled: Bool, onProgress: @escaping (CGFloat) -> Void, onMinimize: @escaping () -> Void) {
            self.enabled = enabled
            self.onProgress = onProgress
            self.onMinimize = onMinimize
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
                return handle(event) ? nil : event
            }
        }

        private func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            resetGesture()
        }

        private func resetGesture() {
            let wasTracking = trackingPinchIn
            cumulative = 0
            triggered = false
            trackingPinchIn = false
            if wasTracking {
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
                resetGesture()
                return false
            }

            if triggered {
                if event.phase.contains(.ended) {
                    resetGesture()
                }
                return true
            }

            cumulative += event.magnification

            if cumulative < -0.02 {
                trackingPinchIn = true
                let progress = min(1, max(0, cumulative / Self.triggerThreshold))
                onProgress?(progress)

                if cumulative <= Self.triggerThreshold {
                    triggered = true
                    trackingPinchIn = false
                    onProgress?(0)
                    onMinimize?()
                    return true
                }
            } else if trackingPinchIn {
                onProgress?(0)
                trackingPinchIn = false
            }

            if event.phase.contains(.ended) {
                let shouldMinimize = trackingPinchIn && cumulative <= Self.releaseThreshold
                resetGesture()
                if shouldMinimize {
                    onMinimize?()
                    return true
                }
            }

            return trackingPinchIn
        }
    }
}
