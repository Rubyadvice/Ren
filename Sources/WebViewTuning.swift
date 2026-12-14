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
    var bottomObscuredInset: CGFloat = 0

    func makeUIView(context: Context) -> BridgeView { BridgeView() }

    func updateUIView(_ view: BridgeView, context: Context) {
        view.targetZoom = isStartPage ? 1.0 : CGFloat(zoomPercent) / 100.0
        view.highRefreshRate = highRefreshRate
        view.bottomObscuredInset = isStartPage ? 0 : bottomObscuredInset
        view.applyIfReady()
    }

    final class BridgeView: UIView {
        var targetZoom: CGFloat = 1.0
        var bottomObscuredInset: CGFloat = 0
        var highRefreshRate = false
        private var appliedHighRefreshRate: Bool?
        private weak var webView: WKWebView? {
            didSet { if webView !== oldValue { appliedHighRefreshRate = nil } }
        }
        private var scheduledRetry = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isHidden = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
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
            if wk.scrollView.contentInsetAdjustmentBehavior != .automatic {
                wk.scrollView.contentInsetAdjustmentBehavior = .automatic
            }
            let targetInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottomObscuredInset, right: 0)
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

    static let footnote = "120 Hz page rendering lets pages animate at the display's full refresh rate on ProMotion screens. It uses a private WebKit setting and may use more battery."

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
