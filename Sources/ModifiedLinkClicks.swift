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
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.name, let payload = message.body as? [String: Any],
              let address = payload["address"] as? String, let url = BrowserLibrary.webURL(address),
              let activate = payload["activate"] as? Bool else { return }
        transition?.onOpenNewTab?(url, activate)
    }

    private static let source = """
        if (location.protocol === 'http:' || location.protocol === 'https:') {
            window.addEventListener('click', event => {
                if (!event.isTrusted || !event.metaKey || event.ctrlKey || event.altKey || event.button !== 0) return;
                const link = event.composedPath().find(node => node instanceof Element && node.matches('a[href], area[href]'));
                if (!link || link.hasAttribute('download')) return;
                let url;
                try { url = new URL(link.getAttribute('href'), link.baseURI); } catch { return; }
                if (!/^(http:|https:)$/.test(url.protocol) || url.username || url.password) return;
                const handler = window.webkit?.messageHandlers?.\(name);
                if (!handler) return;
                event.preventDefault();
                event.stopImmediatePropagation();
                handler.postMessage({ address: url.href, activate: event.shiftKey });
            }, { capture: true });
        }
        """
}
