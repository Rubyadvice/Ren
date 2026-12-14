import Foundation
import WebKit

@MainActor
enum WebPerformanceBoost {
    static let world = WKContentWorld.world(name: "Ren Scroll Boost")
    private static let ruleListIdentifier = "RenHeavyTrackerBlocker-v1"
    private static let popupRuleListIdentifier = "RenPopupBlocker-v1"
    private static var cachedRuleList: WKContentRuleList?
    private static var compileTask: Task<WKContentRuleList?, Never>?
    private static var cachedPopupRuleList: WKContentRuleList?
    private static var popupCompileTask: Task<WKContentRuleList?, Never>?

    /// Synchronously returns the compiled tracker rule list if already prepared in memory.
    static var preparedTrackerRuleList: WKContentRuleList? { cachedRuleList }
    /// Synchronously returns the compiled popup blocker rule list if already prepared in memory.
    static var preparedPopupRuleList: WKContentRuleList? { cachedPopupRuleList }

    static var asyncImageDecodeScript: WKUserScript {
        WKUserScript(
            source: asyncImageDecodeSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: world
        )
    }

    static var popupDismissScript: WKUserScript {
        WKUserScript(
            source: popupDismissSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        )
    }

    static func prewarmTrackerRuleList() {
        guard cachedRuleList == nil, compileTask == nil else { return }
        _ = Task { _ = await trackerRuleList() }
    }

    static func prewarmPopupRuleList() {
        guard cachedPopupRuleList == nil, popupCompileTask == nil else { return }
        _ = Task { _ = await popupRuleList() }
    }

    static func popupRuleList() async -> WKContentRuleList? {
        if let cachedPopupRuleList { return cachedPopupRuleList }
        if let popupCompileTask { return await popupCompileTask.value }
        let task = Task<WKContentRuleList?, Never> { @MainActor in
            guard let store = WKContentRuleListStore.default() else { return nil }
            if let existing = try? await store.contentRuleList(forIdentifier: popupRuleListIdentifier) {
                cachedPopupRuleList = existing
                return existing
            }
            if let compiled = try? await store.compileContentRuleList(
                forIdentifier: popupRuleListIdentifier,
                encodedContentRuleList: popupRulesJSON
            ) {
                cachedPopupRuleList = compiled
                return compiled
            }
            return nil
        }
        popupCompileTask = task
        let result = await task.value
        popupCompileTask = nil
        return result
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

    private static let popupRulesJSON = """
        [
          {
            "trigger": {
              "url-filter": "^https?://([^/]+\\\\.)?(quantcast\\\\.com|consensu\\\\.org|cookielaw\\\\.org|onetrust\\\\.com|cookiebot\\\\.com|privacy-mgmt\\\\.com|privacy-center\\\\.org|trustarc\\\\.com|usercentrics\\\\.eu|osano\\\\.com|fundingchoicesmessages\\\\.google\\\\.com)/",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          }
        ]
        """

    private static let popupDismissSource = """
        if (location.protocol === 'http:' || location.protocol === 'https:') {
            const knownSelectors = [
                '.qc-cmp2-container', '#qc-cmp2-container',
                '#onetrust-consent-sdk', '#onetrust-banner-sdk',
                '#CybotCookiebotDialog', '#CybotCookiebotDialogBodyUnderlay',
                '.fc-consent-root', '.sp_message_container',
                '#didomi-host', '.didomi-popup-container',
                '#truste-consent-track', '.osano-cm-window',
                '#usercentrics-root', '.cc-window', '.cookie-banner',
                '[id*="cookie-banner" i]', '[id*="cookie-consent" i]',
                '[class*="cookie-banner" i]', '[class*="cookie-consent" i]',
                '[class*="donation-modal" i]', '[id*="donation-modal" i]',
                '.frb-nag', '#centralNotice .cnotice'
            ].join(',');

            const cookieOrDonatePattern = /(we value your privacy|accept( all)? cookies|manage cookies|cookie (preferences|settings|consent)|uses? cookies|please donate|support (our|independent) journalism|consider donating|make a donation|contribute today)/i;

            const unlockScroll = () => {
                for (const el of [document.documentElement, document.body]) {
                    if (!el) continue;
                    const style = getComputedStyle(el);
                    if (style.overflow === 'hidden' || style.overflowY === 'hidden') {
                        el.style.setProperty('overflow', 'auto', 'important');
                        el.style.setProperty('overflow-y', 'auto', 'important');
                    }
                    if (style.position === 'fixed') {
                        el.style.setProperty('position', 'static', 'important');
                    }
                }
            };

            const looksLikeNagModal = el => {
                if (!(el instanceof Element)) return false;
                if (el.querySelector('input[type="password"]')) return false;
                const style = getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden') return false;
                const isOverlay = style.position === 'fixed' || style.position === 'sticky' ||
                    el.getAttribute('role') === 'dialog' || el.getAttribute('aria-modal') === 'true';
                if (!isOverlay) return false;
                const rect = el.getBoundingClientRect();
                if (rect.width < 180 || rect.height < 60) return false;
                const text = (el.innerText || '').slice(0, 1200);
                return cookieOrDonatePattern.test(text);
            };

            const sweep = () => {
                let removed = false;
                document.querySelectorAll(knownSelectors).forEach(el => {
                    if (el.querySelector && el.querySelector('input[type="password"]')) return;
                    el.remove();
                    removed = true;
                });
                const candidates = document.querySelectorAll('[role="dialog"], [aria-modal="true"], aside, div, section');
                for (let i = 0; i < candidates.length && i < 250; i++) {
                    const el = candidates[i];
                    if (looksLikeNagModal(el)) {
                        el.remove();
                        removed = true;
                    }
                }
                if (removed) unlockScroll();
            };

            sweep();
            setTimeout(sweep, 600);
            setTimeout(sweep, 1800);

            if (document.body) {
                let pending = false;
                const observer = new MutationObserver(() => {
                    if (pending) return;
                    pending = true;
                    requestAnimationFrame(() => {
                        pending = false;
                        sweep();
                    });
                });
                observer.observe(document.body, { childList: true, subtree: true });
                // Disconnect after initial load window so scrolling has zero observer overhead.
                setTimeout(() => observer.disconnect(), 6000);
            }
        }
        """
}
