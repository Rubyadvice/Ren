import AppKit
import SwiftUI

struct TabSwipeSettings: Codable, Equatable {
    static let sensitivityRange = 0.25...2.0
    var enabled = false
    var sensitivity = 0.5
    var reversed = false

    var effectiveSensitivity: Double {
        guard sensitivity.isFinite else { return 0.5 }
        return min(max(sensitivity, Self.sensitivityRange.lowerBound), Self.sensitivityRange.upperBound)
    }
}

enum TabSwipeEvent: Equatable {
    case changed(offset: Int)
    case committed(offset: Int)
    case cancelled
}

struct TrackpadTabSwipe {
    private var starts: [AnyHashable: CGPoint] = [:]
    private var rejected = false
    private var horizontal = false
    private var distance: CGFloat = 0
    private var lastReportedOffset: Int?

    var ownsScroll: Bool { isActive }
    var hasCandidate: Bool { !starts.isEmpty || rejected }
    var isActive: Bool { horizontal && !rejected }

    mutating func update(_ points: [AnyHashable: CGPoint], ended: Bool, settings: TabSwipeSettings) -> TabSwipeEvent? {
        if points.count < 3 {
            let wasActive = horizontal && !rejected
            let offset = wasActive && ended ? stepOffset(for: distance, settings: settings) : 0
            if points.isEmpty {
                reset()
            } else if !starts.isEmpty {
                reset()
                rejected = true
            }
            guard wasActive else { return nil }
            return ended ? .committed(offset: offset) : .cancelled
        }
        guard !rejected else { return nil }
        guard points.count == 3 else {
            return reject()
        }
        if starts.isEmpty {
            starts = points
            return nil
        }

        let movements = points.compactMap { id, point in
            starts[id].map { CGPoint(x: point.x - $0.x, y: point.y - $0.y) }
        }
        guard movements.count == 3 else {
            return reject()
        }
        let x = movements.map(\.x).reduce(0, +) / 3
        let y = movements.map(\.y).reduce(0, +) / 3
        let spread = movements.map { hypot($0.x - x, $0.y - y) }.max() ?? 0
        let maxSpread: CGFloat = horizontal ? 28 : 10
        guard spread <= maxSpread else {
            return reject()
        }
        if !horizontal {
            horizontal = abs(x) >= 12 && abs(x) > 1.6 * abs(y)
            if !horizontal, abs(y) >= 12 && abs(y) > 1.6 * abs(x) || max(abs(x), abs(y)) >= 24 {
                rejected = true
                return nil
            }
        }
        guard horizontal else { return nil }
        distance = x
        let offset = stepOffset(for: distance, settings: settings)
        if offset != lastReportedOffset {
            lastReportedOffset = offset
            return .changed(offset: offset)
        }
        return nil
    }

    mutating func cancelIfActive() -> TabSwipeEvent? {
        let wasActive = isActive
        reset()
        return wasActive ? .cancelled : nil
    }

    mutating func reset() { self = Self() }

    private mutating func reject() -> TabSwipeEvent? {
        let wasActive = isActive
        rejected = true
        horizontal = false
        lastReportedOffset = nil
        return wasActive ? .cancelled : nil
    }

    private func stepOffset(for distance: CGFloat, settings: TabSwipeSettings) -> Int {
        let steps = Int((distance * settings.effectiveSensitivity / 36).rounded())
        return settings.reversed ? -steps : steps
    }
}

struct TabSwipeMonitor: NSViewRepresentable {
    let settings: TabSwipeSettings
    let available: Bool
    let onScrolling: (Bool) -> Void
    let onEvent: (TabSwipeEvent) -> Void

    func makeNSView(context: Context) -> TouchView { TouchView() }

    func updateNSView(_ view: TouchView, context: Context) {
        view.onScrolling = onScrolling
        view.configure(settings: settings, available: available, onEvent: onEvent)
    }

    final class TouchView: NSView {
        private var settings = TabSwipeSettings()
        private var available = false
        private var onEvent: ((TabSwipeEvent) -> Void)?
        private var monitor: Any?
        private weak var touchHost: NSView?
        private var addedIndirectTouches = false
        private var threeFingerTouchActive = false
        private var suppressUntilAllLifted = false
        private var suppressMomentumScroll = false
        var onScrolling: ((Bool) -> Void)?
        private var idleTimer: Timer?
        private var swipe = TrackpadTabSwipe()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(settings: TabSwipeSettings, available: Bool, onEvent: @escaping (TabSwipeEvent) -> Void) {
            if self.settings.enabled != settings.enabled { stopMonitoring() }
            if self.settings != settings || self.available != available {
                cancelActiveSwipe()
            }
            self.settings = settings
            self.available = available
            self.onEvent = onEvent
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
            guard available, let window, let contentView = window.contentView else {
                stopMonitoring()
                return
            }
            guard monitor == nil || touchHost !== contentView else { return }
            stopMonitoring()
            touchHost = contentView
            addedIndirectTouches = settings.enabled && !contentView.allowedTouchTypes.contains(.indirect)
            if addedIndirectTouches { contentView.allowedTouchTypes.insert(.indirect) }
            NotificationCenter.default.addObserver(self, selector: #selector(resetSwipe(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            let mask: NSEvent.EventTypeMask = settings.enabled ? [.gesture, .scrollWheel, .leftMouseDown] : .scrollWheel
            monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow,
                      event.window == nil || event.window === window else { return event }
                return handle(event) ? nil : event
            }
        }

        // One timer per burst, including momentum. Only the edges reach SwiftUI.
        private func wheelMoved() {
            if let idleTimer {
                idleTimer.fireDate = Date(timeIntervalSinceNow: 0.15)
                return
            }
            let timer = Timer(timeInterval: 0.15, target: self, selector: #selector(settled),
                              userInfo: nil, repeats: false)
            idleTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            onScrolling?(true)
        }

        @objc private func settled() {
            guard let timer = idleTimer else { return }
            timer.invalidate()
            idleTimer = nil
            onScrolling?(false)
        }

        private func stopMonitoring() {
            if idleTimer != nil {
                Task { @MainActor [weak self] in self?.settled() }
            }
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let window {
                NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            }
            if addedIndirectTouches { touchHost?.allowedTouchTypes.remove(.indirect) }
            addedIndirectTouches = false
            threeFingerTouchActive = false
            suppressUntilAllLifted = false
            suppressMomentumScroll = false
            touchHost = nil
            cancelActiveSwipe()
        }

        private func cancelActiveSwipe() {
            threeFingerTouchActive = false
            suppressUntilAllLifted = false
            suppressMomentumScroll = false
            if let event = swipe.cancelIfActive() {
                onEvent?(event)
            }
        }

        @objc private func resetSwipe(_ notification: Notification) { cancelActiveSwipe() }

        private func handle(_ event: NSEvent) -> Bool {
            switch event.type {
            case .gesture:
                let touches = event.allTouches().filter { $0.type == .indirect && !$0.isResting }
                if touches.contains(where: { $0.phase.contains(.cancelled) }) {
                    cancelActiveSwipe()
                    return false
                }
                let active = touches.filter { !$0.phase.intersection(.touching).isEmpty }
                if active.count >= 3 {
                    threeFingerTouchActive = true
                    suppressUntilAllLifted = true
                    suppressMomentumScroll = true
                } else {
                    threeFingerTouchActive = false
                    if active.isEmpty {
                        suppressUntilAllLifted = false
                    }
                }
                if active.count < 3 && !swipe.hasCandidate { return false }
                let points = active.reduce(into: [AnyHashable: CGPoint]()) { points, touch in
                    guard let identity = touch.identity as? AnyHashable else { return }
                    points[identity] = CGPoint(x: touch.normalizedPosition.x * touch.deviceSize.width,
                                               y: touch.normalizedPosition.y * touch.deviceSize.height)
                }
                let ended = touches.contains { $0.phase.contains(.ended) }
                if let swipeEvent = swipe.update(points, ended: ended, settings: settings) {
                    suppressMomentumScroll = true
                    onEvent?(swipeEvent)
                }
                return false
            case .scrollWheel:
                if event.hasPreciseScrollingDeltas && (threeFingerTouchActive || suppressUntilAllLifted || swipe.ownsScroll) {
                    return true
                }
                if !event.hasPreciseScrollingDeltas || event.phase.contains(.began) {
                    suppressMomentumScroll = false
                }
                if suppressMomentumScroll {
                    if !event.momentumPhase.isEmpty {
                        if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                            suppressMomentumScroll = false
                        }
                        return true
                    }
                    if !event.phase.contains(.ended) { suppressMomentumScroll = false }
                }
                if event.scrollingDeltaY != 0 || event.scrollingDeltaX != 0 { wheelMoved() }
                return false
            default:
                cancelActiveSwipe()
                return false
            }
        }
    }
}
