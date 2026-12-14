import SwiftUI
import WebKit

#if canImport(AppKit)
import AppKit

struct WebViewTuning: NSViewRepresentable {
    let zoomPercent: Int
    let isStartPage: Bool

    func makeNSView(context: Context) -> BridgeView { BridgeView() }

    func updateNSView(_ view: BridgeView, context: Context) {
        view.targetZoom = isStartPage ? 1.0 : CGFloat(zoomPercent) / 100.0
        view.applyIfReady()
    }

    final class BridgeView: NSView {
        var targetZoom: CGFloat = 1.0
        private weak var webView: WKWebView?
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
    var bottomObscuredInset: CGFloat = 0

    func makeUIView(context: Context) -> BridgeView { BridgeView() }

    func updateUIView(_ view: BridgeView, context: Context) {
        view.targetZoom = isStartPage ? 1.0 : CGFloat(zoomPercent) / 100.0
        view.bottomObscuredInset = isStartPage ? 0 : bottomObscuredInset
        view.applyIfReady()
    }

    final class BridgeView: UIView {
        var targetZoom: CGFloat = 1.0
        var bottomObscuredInset: CGFloat = 0
        private weak var webView: WKWebView?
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
