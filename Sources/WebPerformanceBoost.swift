import Foundation
import WebKit

@MainActor
enum WebPerformanceBoost {
    static let world = WKContentWorld.world(name: "Ren Scroll Boost")
    private static let ruleListIdentifier = "RenHeavyTrackerBlocker-v1"
    private static var cachedRuleList: WKContentRuleList?
    private static var compileTask: Task<WKContentRuleList?, Never>?

    /// Synchronously returns the compiled tracker rule list if already prepared in memory.
    static var preparedTrackerRuleList: WKContentRuleList? { cachedRuleList }

    static var asyncImageDecodeScript: WKUserScript {
        WKUserScript(
            source: asyncImageDecodeSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: world
        )
    }

    static func prewarmTrackerRuleList() {
        guard cachedRuleList == nil, compileTask == nil else { return }
        _ = Task { _ = await trackerRuleList() }
    }

    static func trackerRuleList() async -> WKContentRuleList? {
        if let cachedRuleList { return cachedRuleList }
        if let compileTask { return await compileTask.value }
        let task = Task<WKContentRuleList?, Never> { @MainActor in
            guard let store = WKContentRuleListStore.default() else { return nil }
            if let existing = try? await store.contentRuleList(forIdentifier: ruleListIdentifier) {
                cachedRuleList = existing
                return existing
            }
            if let compiled = try? await store.compileContentRuleList(
                forIdentifier: ruleListIdentifier,
                encodedContentRuleList: trackerRulesJSON
            ) {
                cachedRuleList = compiled
                return compiled
            }
            return nil
        }
        compileTask = task
        let result = await task.value
        compileTask = nil
        return result
    }

    private static let asyncImageDecodeSource = """
        if (location.protocol === 'http:' || location.protocol === 'https:') {
            const upgrade = root => {
                if (!root) return;
                if (root.tagName === 'IMG' && !root.hasAttribute('decoding')) {
                    root.decoding = 'async';
                    return;
                }
                if (typeof root.querySelectorAll !== 'function') return;
                const images = root.querySelectorAll('img:not([decoding])');
                for (let i = 0; i < images.length; i++) {
                    images[i].decoding = 'async';
                }
            };
            upgrade(document);
            const pending = new Set();
            let scheduled = false;
            const schedule = window.requestIdleCallback || (cb => requestAnimationFrame(cb));
            const flush = () => {
                scheduled = false;
                for (const node of pending) upgrade(node);
                pending.clear();
            };
            if (document.documentElement) {
                const observer = new MutationObserver(mutations => {
                    for (const mutation of mutations) {
                        for (const node of mutation.addedNodes) {
                            if (node.nodeType === 1) pending.add(node);
                        }
                    }
                    if (!scheduled && pending.size > 0) {
                        scheduled = true;
                        schedule(flush);
                    }
                });
                observer.observe(document.documentElement, { childList: true, subtree: true });
            }
        }
        """

    private static let trackerRulesJSON = """
        [
          {
            "trigger": {
              "url-filter": "^https?://([^/]+\\\\.)?(doubleclick\\\\.net|googlesyndication\\\\.com|googleadservices\\\\.com|adnxs\\\\.com|criteo\\\\.com|taboola\\\\.com|outbrain\\\\.com|hotjar\\\\.com|fullstory\\\\.com|clarity\\\\.ms|scorecardresearch\\\\.com)/",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          }
        ]
        """
}
