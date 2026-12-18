import SwiftUI
import WebKit

#if canImport(AppKit)
import AppKit

struct WebViewTuning: NSViewRepresentable {
    let zoomPercent: Int
    let isStartPage: Bool
    var highRefreshRate: Bool = false

    func makeNSView(context: Context) -> BridgeView { BridgeView() }

    func updateNSView(_ view: BridgeView, context: Context) {
        view.targetZoom = isStartPage ? 1.0 : CGFloat(zoomPercent) / 100.0
        view.highRefreshRate = highRefreshRate
        view.applyIfReady()
    }

    final class BridgeView: NSView {
        var targetZoom: CGFloat = 1.0
        var highRefreshRate = false
        private var appliedHighRefreshRate: Bool?
        private weak var webView: WKWebView? {
            didSet { if webView !== oldValue { appliedHighRefreshRate = nil } }
        }
        private var scheduledRetry = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            webView = nil
            applyIfReady()
        }

        func applyIfReady() {
            if let wk = webView ?? locateWebView() {
                webView = wk
                configure(wk)
                return
            }
            guard window != nil, !scheduledRetry else { return }
            scheduledRetry = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduledRetry = false
                if let wk = webView ?? locateWebView() {
                    webView = wk
                    configure(wk)
                }
            }
        }

        private func configure(_ wk: WKWebView) {
            if !wk.allowsBackForwardNavigationGestures {
                wk.allowsBackForwardNavigationGestures = true
            }
            if abs(wk.pageZoom - targetZoom) > 0.001 {
                wk.pageZoom = targetZoom
            }
            if appliedHighRefreshRate != highRefreshRate {
                appliedHighRefreshRate = highRefreshRate
                HighRefreshRate.apply(highRefreshRate, to: wk.configuration.preferences)
            }
        }

        private func locateWebView() -> WKWebView? {
            var ancestor: NSView? = superview
            for _ in 0..<6 {
                guard let current = ancestor else { break }
                if let found = findDescendantWebView(in: current) {
                    return found
                }
                ancestor = current.superview
            }
            return nil
        }

        private func findDescendantWebView(in view: NSView) -> WKWebView? {
            if let wk = view as? WKWebView { return wk }
            for sub in view.subviews {
                if let found = findDescendantWebView(in: sub) { return found }
            }
            return nil
        }
    }
}

#elseif canImport(UIKit)
import UIKit

struct WebViewTuning: UIViewRepresentable {
    let zoomPercent: Int
    let isStartPage: Bool
    var highRefreshRate: Bool = false
    var includeTopSafeArea: Bool = true
    var extraTopObscuredInset: CGFloat = 0
    var includeBottomSafeArea: Bool = true
    var bottomObscuredInset: CGFloat = 0
    var resetZoomTrigger: Int = 0
    var onZoomScaleChanged: ((CGFloat) -> Void)? = nil

    func makeUIView(context: Context) -> BridgeView { BridgeView() }

    func updateUIView(_ view: BridgeView, context: Context) {
        view.targetZoom = isStartPage ? 1.0 : CGFloat(zoomPercent) / 100.0
        view.highRefreshRate = highRefreshRate
        view.includeTopSafeArea = !isStartPage && includeTopSafeArea
        view.extraTopObscuredInset = isStartPage ? 0 : extraTopObscuredInset
        view.includeBottomSafeArea = !isStartPage && includeBottomSafeArea
        view.bottomObscuredInset = isStartPage ? 0 : bottomObscuredInset
        view.onZoomScaleChanged = onZoomScaleChanged
        if view.lastResetZoomTrigger != resetZoomTrigger {
            view.lastResetZoomTrigger = resetZoomTrigger
            view.pendingZoomReset = true
        }
        view.applyIfReady()
    }

    final class BridgeView: UIView {
        var targetZoom: CGFloat = 1.0
        var includeTopSafeArea = true
        var extraTopObscuredInset: CGFloat = 0
        var includeBottomSafeArea = true
        var bottomObscuredInset: CGFloat = 0
        var highRefreshRate = false
        var lastResetZoomTrigger: Int = 0
        var pendingZoomReset = false
        var onZoomScaleChanged: ((CGFloat) -> Void)?
        private var appliedHighRefreshRate: Bool?
        private var zoomObservation: NSKeyValueObservation?
        private weak var webView: WKWebView? {
            didSet {
                if webView !== oldValue {
                    appliedHighRefreshRate = nil
                    zoomObservation?.invalidate()
                    zoomObservation = nil
                }
            }
        }
        private var scheduledRetry = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isHidden = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        deinit {
            zoomObservation?.invalidate()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            webView = nil
            applyIfReady()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            applyIfReady()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyIfReady()
        }

        func applyIfReady() {
            if let wk = webView ?? locateWebView() {
                webView = wk
                configure(wk)
                return
            }
            guard window != nil, !scheduledRetry else { return }
            scheduledRetry = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduledRetry = false
                if let wk = webView ?? locateWebView() {
                    webView = wk
                    configure(wk)
                }
            }
        }

        private func configure(_ wk: WKWebView) {
            if !wk.allowsBackForwardNavigationGestures {
                wk.allowsBackForwardNavigationGestures = true
            }
            if wk.scrollView.contentInsetAdjustmentBehavior != .automatic {
                wk.scrollView.contentInsetAdjustmentBehavior = .automatic
            }
            let windowSafe = window?.safeAreaInsets ?? wk.safeAreaInsets
            let topInset = (includeTopSafeArea ? windowSafe.top : 0) + extraTopObscuredInset
            let bottomInset = (includeBottomSafeArea ? windowSafe.bottom : 0) + bottomObscuredInset
            let targetInsets = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
            if wk.obscuredContentInsets != targetInsets {
                wk.obscuredContentInsets = targetInsets
            }
            if abs(wk.pageZoom - targetZoom) > 0.001 {
                wk.pageZoom = targetZoom
            }
            if appliedHighRefreshRate != highRefreshRate {
                appliedHighRefreshRate = highRefreshRate
                HighRefreshRate.apply(highRefreshRate, to: wk.configuration.preferences)
            }
            if zoomObservation == nil {
                zoomObservation = wk.scrollView.observe(\.zoomScale, options: [.initial, .new]) { [weak self] _, change in
                    guard let scale = change.newValue else { return }
                    Task { @MainActor [weak self] in
                        self?.onZoomScaleChanged?(scale)
                    }
                }
            }
            if pendingZoomReset {
                pendingZoomReset = false
                let targetScale = max(1.0, wk.scrollView.minimumZoomScale)
                wk.scrollView.setZoomScale(targetScale, animated: true)
            }
        }

        private func locateWebView() -> WKWebView? {
            var ancestor: UIView? = superview
            for _ in 0..<6 {
                guard let current = ancestor else { break }
                if let found = findDescendantWebView(in: current) {
                    return found
                }
                ancestor = current.superview
            }
            return nil
        }

        private func findDescendantWebView(in view: UIView) -> WKWebView? {
            if let wk = view as? WKWebView { return wk }
            for sub in view.subviews {
                if let found = findDescendantWebView(in: sub) { return found }
            }
            return nil
        }
    }
}
#endif

/// Experimental 120 Hz page rendering. WebKit caps page rendering updates (requestAnimationFrame,
/// JS-driven animation) near 60 fps even on ProMotion displays through its
/// "PreferPageRenderingUpdatesNear60FPSEnabled" feature flag. Native scrolling is not capped.
/// The flag has no public API, so this reaches WebKit's feature-flag SPI through the Objective-C
/// runtime and checks every selector first. If WebKit drops the flag, the toggle is disabled and
/// nothing is called. Off by default.
@MainActor
enum HighRefreshRate {
    static let featureKey = "PreferPageRenderingUpdatesNear60FPSEnabled"

    static let footnote = "120 Hz page rendering lets pages animate at the display's full refresh rate on ProMotion screens. Scrolling always runs at the full rate. While Turbo Mode is on, feed sites such as YouTube, X and Reddit keep page rendering near 60 fps so scrolling stays evenly paced. It uses a private WebKit setting and may use more battery."

    /// Whether a page gets 120 Hz rendering updates. Heavy feed pages can't finish a rendering
    /// update every 8.3 ms. On macOS the scrolling thread waits briefly for a pending update, so
    /// missed deadlines make scroll steps uneven and moving edges strobe. With Turbo Mode on,
    /// feed sites therefore keep WebKit's near-60-fps page rendering; scrolling itself still runs
    /// at the display's refresh rate.
    static func pageRenderingUnlocked(setting: Bool, turboMode: Bool, url: URL?) -> Bool {
        setting && !(turboMode && TurboMode.isFeedHost(url?.host()))
    }

    private static let feature: NSObject? = {
        let listSelector = NSSelectorFromString("_features")
        guard WKPreferences.responds(to: listSelector),
              let list = WKPreferences.perform(listSelector)?.takeUnretainedValue() as? [NSObject] else { return nil }
        let keySelector = NSSelectorFromString("key")
        return list.first { item in
            item.responds(to: keySelector)
                && (item.perform(keySelector)?.takeUnretainedValue() as? String) == featureKey
        }
    }()

    static var isAvailable: Bool { feature != nil }

    /// `unlocked == true` turns WebKit's near-60-fps preference off for these preferences.
    static func apply(_ unlocked: Bool, to preferences: WKPreferences) {
        guard let feature else { return }
        let isEnabledSelector = NSSelectorFromString("_isEnabledForFeature:")
        let setEnabledSelector = NSSelectorFromString("_setEnabled:forFeature:")
        guard preferences.responds(to: isEnabledSelector),
              preferences.responds(to: setEnabledSelector) else { return }
        typealias IsEnabled = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        typealias SetEnabled = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let isEnabled = unsafeBitCast(preferences.method(for: isEnabledSelector), to: IsEnabled.self)
        let prefer60 = !unlocked
        guard isEnabled(preferences, isEnabledSelector, feature) != prefer60 else { return }
        let setEnabled = unsafeBitCast(preferences.method(for: setEnabledSelector), to: SetEnabled.self)
        setEnabled(preferences, setEnabledSelector, prefer60, feature)
    }
}
