import WebKit

@MainActor
final class ModifiedLinkClicks: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "Ren Link Clicks")
    static let name = "openLinkInNewTab"
    private weak var transition: PageTransition?

    init(transition: PageTransition) {
        self.transition = transition
    }

    static var script: WKUserScript {
        #if os(macOS)
        WKUserScript(source: macOSSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
        #else
        WKUserScript(source: iOSSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
        #endif
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.name, let payload = message.body as? [String: Any],
              let address = payload["address"] as? String, let url = BrowserLibrary.webURL(address) else { return }
        if payload["split"] as? Bool == true {
            transition?.onOpenSplitTab?(url)
            return
        }
        guard let activate = payload["activate"] as? Bool else { return }
        transition?.onOpenNewTab?(url, activate)
    }

    #if os(macOS)
    private static let macOSSource = """
        if (location.protocol === 'http:' || location.protocol === 'https:') {
            window.addEventListener('click', event => {
                if (!event.isTrusted || event.ctrlKey || event.button !== 0) return;
                const isCommandClick = event.metaKey && !event.altKey;
                const isOptionClick = event.altKey && !event.metaKey;
                if (!isCommandClick && !isOptionClick) return;
                const link = event.composedPath().find(node => node instanceof Element && node.matches('a[href], area[href]'));
                if (!link || link.hasAttribute('download')) return;
                let url;
                try { url = new URL(link.getAttribute('href'), link.baseURI); } catch { return; }
                if (!/^(http:|https:)$/.test(url.protocol) || url.username || url.password) return;
                const handler = window.webkit?.messageHandlers?.\(name);
                if (!handler) return;
                event.preventDefault();
                event.stopImmediatePropagation();
                if (isOptionClick) {
                    handler.postMessage({ address: url.href, split: true });
                } else {
                    handler.postMessage({ address: url.href, activate: event.shiftKey });
                }
            }, { capture: true });
        }
        """
    #else
    private static let iOSSource = """
        if (location.protocol === 'http:' || location.protocol === 'https:') {
            let pendingTimer = null;
            let pendingLink = null;
            let pendingHref = null;
            let bypassing = false;

            const clearPending = () => {
                if (pendingTimer !== null) {
                    clearTimeout(pendingTimer);
                    pendingTimer = null;
                }
                pendingLink = null;
                pendingHref = null;
            };

            window.addEventListener('click', event => {
                if (bypassing || !event.isTrusted || event.button !== 0) return;
                const link = event.composedPath().find(node => node instanceof Element && node.matches('a[href], area[href]'));
                if (!link || link.hasAttribute('download')) {
                    clearPending();
                    return;
                }
                const rawHref = link.getAttribute('href');
                if (!rawHref || rawHref.startsWith('#')) return;
                let url;
                try { url = new URL(rawHref, link.baseURI); } catch { return; }
                if (!/^(http:|https:)$/.test(url.protocol) || url.username || url.password) return;
                const handler = window.webkit?.messageHandlers?.\(name);
                if (!handler) return;

                if (pendingTimer !== null && (pendingLink === link || pendingHref === url.href)) {
                    clearPending();
                    event.preventDefault();
                    event.stopImmediatePropagation();
                    handler.postMessage({ address: url.href, activate: false });
                    return;
                }

                clearPending();
                event.preventDefault();
                event.stopImmediatePropagation();
                pendingLink = link;
                pendingHref = url.href;
                pendingTimer = setTimeout(() => {
                    const targetLink = pendingLink;
                    clearPending();
                    if (!targetLink) return;
                    bypassing = true;
                    try {
                        targetLink.click();
                    } finally {
                        bypassing = false;
                    }
                }, 230);
            }, { capture: true });
        }
        """
    #endif
}
