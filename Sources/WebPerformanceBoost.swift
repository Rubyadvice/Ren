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

    static var bannerDismissScript: WKUserScript {
        WKUserScript(
            source: bannerDismissSource,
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
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*doubleclick\\\\.net[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*googlesyndication\\\\.com[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*googleadservices\\\\.com[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*adnxs\\\\.com[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*criteo\\\\.com[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*taboola\\\\.com[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*outbrain\\\\.com[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*hotjar\\\\.com[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*fullstory\\\\.com[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*clarity\\\\.ms[/:]",
              "resource-type": ["script", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*scorecardresearch\\\\.com[/:]",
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
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*quantcast\\\\.com[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*consensu\\\\.org[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*cookielaw\\\\.org[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*onetrust\\\\.com[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*cookiebot\\\\.com[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*privacy-mgmt\\\\.com[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*privacy-center\\\\.org[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*trustarc\\\\.com[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*usercentrics\\\\.eu[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*osano\\\\.com[/:]",
              "resource-type": ["script", "document", "raw"],
              "load-type": ["third-party"]
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([a-z0-9-]+\\\\.)*fundingchoicesmessages\\\\.google\\\\.com[/:]",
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
                if (el.id === 'react-root' || el.id === 'root' || el.id === 'app' || el.id === '__next') return false;
                if (el.querySelector('input[type="password"], main, article, nav, [role="main"]')) return false;
                const style = getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden') return false;
                const isOverlay = style.position === 'fixed' || style.position === 'sticky' ||
                    el.getAttribute('role') === 'dialog' || el.getAttribute('aria-modal') === 'true';
                if (!isOverlay) return false;
                const rect = el.getBoundingClientRect();
                if (rect.width < 180 || rect.height < 60) return false;
                if (rect.height > window.innerHeight * 0.85 && rect.width > window.innerWidth * 0.85 &&
                    el.getAttribute('role') !== 'dialog' && el.getAttribute('aria-modal') !== 'true') return false;
                const text = (el.innerText || '').slice(0, 1200);
                return cookieOrDonatePattern.test(text);
            };

            const hideElement = el => {
                // Hide with CSS instead of el.remove() so React/Next/Vue SPAs (e.g. X.com)
                // never crash during reconciliation with NotFoundError.
                if (el instanceof HTMLElement) {
                    el.style.setProperty('display', 'none', 'important');
                }
            };

            const sweep = () => {
                let removed = false;
                document.querySelectorAll(knownSelectors).forEach(el => {
                    if (el.querySelector && el.querySelector('input[type="password"], main, article, nav, [role="main"]')) return;
                    hideElement(el);
                    removed = true;
                });
                const candidates = document.querySelectorAll('[role="dialog"], [aria-modal="true"], aside, div, section');
                for (let i = 0; i < candidates.length && i < 250; i++) {
                    const el = candidates[i];
                    if (looksLikeNagModal(el)) {
                        hideElement(el);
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

    private static let bannerDismissSource = """
        if (location.protocol === 'http:' || location.protocol === 'https:') {
            const knownBannerSelectors = [
                '.js-notice', '.js-global-notice', '[data-target="global-notice"]',
                '[data-testid="announcement-banner"]', '[class*="AnnouncementBanner" i]',
                '[class*="announcement-bar" i]', '[class*="announcement-banner" i]',
                '[id*="announcement-banner" i]', '[id*="announcement-bar" i]',
                '[class*="promo-banner" i]', '[id*="promo-banner" i]',
                '[class*="marketing-banner" i]', '[class*="site-banner" i]',
                '[class*="top-banner" i]', '[id*="smartbanner" i]', '[class*="smartbanner" i]',
                '[class*="app-banner" i]', '#credential_picker_container',
                '[class*="newsletter-popup" i]', '[class*="newsletter-modal" i]'
            ].join(',');

            const promoModalPattern = /(join us live|register now|subscribe to our newsletter|sign up for our newsletter|get the app|open in (the )?app|limited[- ]time offer|don['’]t miss out|live event|webinar|continue with google|sign in with google)/i;

            const findDismissButton = root => {
                if (!(root instanceof Element)) return null;
                const explicit = root.querySelector(
                    'button[aria-label*="close" i], button[aria-label*="dismiss" i], button[title*="close" i], button[title*="dismiss" i], button.js-notice-dismiss, button[data-dismiss], button[data-action*="dismiss" i], button[data-testid*="close" i], button[data-testid*="dismiss" i], button[class*="close-btn" i], button[class*="close-button" i], button[class*="dismiss" i]'
                );
                if (explicit instanceof HTMLElement && !explicit.closest('a[href]')) return explicit;
                const buttons = root.querySelectorAll('button, [role="button"]');
                for (let i = 0; i < buttons.length; i++) {
                    const btn = buttons[i];
                    // Never click navigation links (e.g. Google's top-right account avatar <a role="button" href="...">).
                    if (btn.tagName === 'A' || btn.hasAttribute('href') || btn.closest('a[href]')) continue;
                    const txt = (btn.textContent || '').trim();
                    if (txt === '×' || txt === '✕' || txt === '✖') {
                        return btn;
                    }
                    const label = ((btn.getAttribute('aria-label') || '') + ' ' + (btn.getAttribute('title') || '')).toLowerCase();
                    if (/(close|dismiss)/.test(label) && btn.getBoundingClientRect().width <= 48) {
                        return btn;
                    }
                }
                return null;
            };

            const dismissElement = el => {
                if (!(el instanceof Element) || el.dataset.renBannerHandled === '1') return false;
                if (el.querySelector('input[type="password"]')) return false;
                el.dataset.renBannerHandled = '1';
                const closeBtn = findDismissButton(el);
                if (closeBtn && typeof closeBtn.click === 'function') {
                    try { closeBtn.click(); } catch (_) {}
                }
                setTimeout(() => {
                    if (el.isConnected) {
                        const style = getComputedStyle(el);
                        if (style.display !== 'none' && style.visibility !== 'hidden') {
                            el.style.setProperty('display', 'none', 'important');
                        }
                    }
                }, 80);
                return true;
            };

            const looksLikeTopDismissibleBanner = el => {
                if (!(el instanceof Element)) return false;
                const tag = el.tagName;
                if (tag === 'NAV' || tag === 'HEADER' || tag === 'MAIN' || tag === 'ARTICLE' || tag === 'FORM') return false;
                if (el.closest('header, nav, #gb') || el.id === 'gb' || el.getAttribute('role') === 'banner') return false;
                if (el.querySelector('input[type="password"], input[type="search"], textarea, [role="combobox"], nav, header')) return false;
                const style = getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden') return false;
                const rect = el.getBoundingClientRect();
                if (rect.top < -4 || rect.top > 48) return false;
                if (rect.height < 28 || rect.height > 135) return false;
                if (rect.width < innerWidth * 0.65) return false;
                // Avoid hiding real site headers that hold navigation menus.
                if (el.querySelectorAll('a').length > 3) return false;
                return findDismissButton(el) !== null;
            };

            const looksLikePromoPopup = el => {
                if (!(el instanceof Element)) return false;
                if (el.querySelector('input[type="password"]')) return false;
                const style = getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden') return false;
                const isFloating = style.position === 'fixed' || style.position === 'sticky' ||
                    el.getAttribute('role') === 'dialog' || el.getAttribute('aria-modal') === 'true';
                if (!isFloating) return false;
                const rect = el.getBoundingClientRect();
                if (rect.width < 180 || rect.height < 56 || rect.height > innerHeight * 0.85) return false;
                const text = (el.innerText || '').slice(0, 1000);
                return promoModalPattern.test(text);
            };

            const sweepBanners = () => {
                document.querySelectorAll(knownBannerSelectors).forEach(el => {
                    if (el.querySelector && el.querySelector('input[type="password"], nav')) return;
                    dismissElement(el);
                });
                const nodes = document.querySelectorAll('section, aside, div, [role="banner"], [role="dialog"], [role="region"]');
                for (let i = 0; i < nodes.length && i < 220; i++) {
                    const el = nodes[i];
                    if (el.dataset.renBannerHandled === '1') continue;
                    if (looksLikeTopDismissibleBanner(el) || looksLikePromoPopup(el)) {
                        dismissElement(el);
                    }
                }
            };

            sweepBanners();
            setTimeout(sweepBanners, 500);
            setTimeout(sweepBanners, 1500);

            if (document.body) {
                let pending = false;
                const observer = new MutationObserver(() => {
                    if (pending) return;
                    pending = true;
                    requestAnimationFrame(() => {
                        pending = false;
                        sweepBanners();
                    });
                });
                observer.observe(document.body, { childList: true, subtree: true });
                setTimeout(() => observer.disconnect(), 6000);
            }
        }
        """
}
