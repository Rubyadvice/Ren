import Foundation
import WebKit

/// Smart Adaptive Dark Mode that converts light/white webpages to a comfortable dark palette
/// when Dark Mode is active (manually or via system settings), using global semantic CSS
/// for crisp text/icon contrast plus dynamic light-surface darkening (zero `html` CSS filters).
@MainActor
enum AdaptiveDarkMode {
    static let world = WKContentWorld.world(name: "Ren AdaptiveDark")

    /// Evaluates the page's native background luminance and applies/removes semantic dark styling with zero reload.
    static let applyScript = """
        const styleId = '__ren_adaptive_dark';
        const cleanup = () => {
            const st = document.getElementById(styleId);
            if (st) st.remove();
            if (window.__renDarkObserver) {
                window.__renDarkObserver.disconnect();
                window.__renDarkObserver = null;
            }
            if (window.__renDarkScrollHandler) {
                window.removeEventListener('scroll', window.__renDarkScrollHandler, true);
                window.__renDarkScrollHandler = null;
            }
            if (window.__renDarkThemeObserver) {
                window.__renDarkThemeObserver.disconnect();
                window.__renDarkThemeObserver = null;
            }
            document.querySelectorAll('[data-ren-dark-bg]').forEach(el => el.removeAttribute('data-ren-dark-bg'));
            document.querySelectorAll('[data-ren-dark-border]').forEach(el => el.removeAttribute('data-ren-dark-border'));
            document.querySelectorAll('[data-ren-dark-muted]').forEach(el => el.removeAttribute('data-ren-dark-muted'));
        };

        if (!active || (location.protocol !== 'http:' && location.protocol !== 'https:')) {
            cleanup();
            return false;
        }

        const parseRGBA = str => {
            if (!str || str === 'transparent' || str === 'rgba(0, 0, 0, 0)') return null;
            const m = str.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)(?:,\\s*([\\d.]+))?\\)/);
            if (!m) return null;
            const a = m[4] !== undefined ? parseFloat(m[4]) : 1;
            if (a < 0.25) return null;
            return [Number(m[1]) / 255, Number(m[2]) / 255, Number(m[3]) / 255, a];
        };

        const luminance = rgb => 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2];
        const saturation = rgb => {
            const mx = Math.max(rgb[0], rgb[1], rgb[2]);
            const mn = Math.min(rgb[0], rgb[1], rgb[2]);
            return mx === 0 ? 0 : (mx - mn) / mx;
        };

        const isPageAlreadyDark = () => {
            const existing = document.getElementById(styleId);
            if (existing) existing.disabled = true;

            let darkDetected = false;
            const probes = [
                document.body,
                document.documentElement,
                document.querySelector('main, [role="main"], #react-root > div, #app > div')
            ].filter(Boolean);

            for (const el of probes) {
                const bg = parseRGBA(getComputedStyle(el).backgroundColor);
                if (bg && luminance(bg) < 0.42) {
                    darkDetected = true;
                    break;
                }
            }
            if (existing) existing.disabled = false;
            return darkDetected;
        };

        if (isPageAlreadyDark()) {
            cleanup();
            return false;
        }

        let style = document.getElementById(styleId);
        if (!style) {
            style = document.createElement('style');
            style.id = styleId;
            (document.head || document.documentElement).appendChild(style);
        }
        // Global CSS guarantees 100% crisp text & monochrome icons across arbitrarily large DOMs (X, Reddit, News).
        const darkCSS = `
            :root { color-scheme: dark !important; }
            html, body {
                background-color: #161618 !important;
                color: #ececf1 !important;
            }
            body, p, span, div, li, ul, ol, td, th, dt, dd, label, small, strong, em, b, i,
            h1, h2, h3, h4, h5, h6, article, section, main, aside, header, footer, nav,
            blockquote, pre, code, time, figcaption, summary {
                color: #ececf1 !important;
            }
            [data-ren-dark-muted="1"] {
                color: #9b9ba6 !important;
            }
            a, a span {
                color: #6bb5ff !important;
            }
            a:visited, a:visited span {
                color: #b794f4 !important;
            }
            nav a, nav a span, header a, header a span, [role="tab"], [role="tab"] span {
                color: #ececf1 !important;
            }
            svg {
                color: #ececf1 !important;
            }
            [data-ren-dark-bg="1"] {
                background-color: #18181b !important;
            }
            [data-ren-dark-bg="2"] {
                background-color: #232327 !important;
            }
            [data-ren-dark-border="1"] {
                border-color: rgba(255, 255, 255, 0.14) !important;
            }
            input, textarea, select {
                background-color: #232327 !important;
                color: #ececf1 !important;
                border-color: rgba(255, 255, 255, 0.18) !important;
            }
            ::placeholder {
                color: #8e8e98 !important;
            }
        `;
        // Runs at commit and again when loading finishes. Rewriting the same text restyles the page.
        if (style.textContent !== darkCSS) style.textContent = darkCSS;

        const skipTags = new Set(['IMG', 'VIDEO', 'PICTURE', 'CANVAS', 'SVG', 'PATH', 'IFRAME', 'SCRIPT', 'STYLE', 'LINK', 'META']);
        const surfaceSelector = 'div, section, article, main, aside, header, footer, nav, ul, li, table, tr, td, th, form, dialog, button, [role="dialog"], [role="menu"], [role="listbox"], [role="button"]';

        const processSurface = el => {
            if (!(el instanceof Element) || skipTags.has(el.tagName)) return;
            if (el.hasAttribute('data-ren-dark-bg')) return;
            const cs = getComputedStyle(el);
            if (cs.backgroundImage && cs.backgroundImage !== 'none' && cs.backgroundImage.includes('url(')) return;

            const bg = parseRGBA(cs.backgroundColor);
            if (bg && saturation(bg) < 0.22) {
                const lum = luminance(bg);
                if (lum > 0.86) {
                    el.setAttribute('data-ren-dark-bg', '1');
                } else if (lum > 0.65) {
                    el.setAttribute('data-ren-dark-bg', '2');
                }
            }

            const bc = parseRGBA(cs.borderTopColor);
            if (bc && saturation(bc) < 0.2 && luminance(bc) > 0.72) {
                el.setAttribute('data-ren-dark-border', '1');
            }
        };

        const sweep = root => {
            if (!root || !document.getElementById(styleId)) return;
            if (isPageAlreadyDark()) {
                cleanup();
                return;
            }
            if (root instanceof Element) processSurface(root);
            if (typeof root.querySelectorAll === 'function') {
                const nodes = root.querySelectorAll(surfaceSelector);
                for (let i = 0; i < nodes.length; i++) {
                    processSurface(nodes[i]);
                }
            }
        };

        const removeListeners = () => {
            if (window.__renDarkObserver) {
                window.__renDarkObserver.disconnect();
                window.__renDarkObserver = null;
            }
            if (window.__renDarkThemeObserver) {
                window.__renDarkThemeObserver.disconnect();
                window.__renDarkThemeObserver = null;
            }
            if (window.__renDarkScrollHandler) {
                window.removeEventListener('scroll', window.__renDarkScrollHandler, true);
                window.__renDarkScrollHandler = null;
            }
        };
        removeListeners();

        if (turbo) {
            // Turbo Mode: never restyle the whole document while the user scrolls.
            // Elements are read once (WeakSet), in idle slices, reads batched before writes,
            // and the "is the page already dark?" probe only runs on load and theme changes.
            const seen = new WeakSet();
            const queue = [];
            let scrolling = false;
            let scrollIdle = 0;
            let drainScheduled = false;
            const idle = window.requestIdleCallback
                ? cb => window.requestIdleCallback(cb, { timeout: 1000 })
                : cb => setTimeout(() => cb({ timeRemaining: () => 4, didTimeout: false }), 60);

            const enqueue = root => {
                if (!root) return;
                if (root instanceof Element && !seen.has(root)) queue.push(root);
                if (typeof root.querySelectorAll === 'function') {
                    const nodes = root.querySelectorAll(surfaceSelector);
                    for (let i = 0; i < nodes.length; i++) {
                        if (!seen.has(nodes[i])) queue.push(nodes[i]);
                    }
                }
                scheduleDrain();
            };

            const classify = el => {
                const cs = getComputedStyle(el);
                if (cs.backgroundImage && cs.backgroundImage !== 'none' && cs.backgroundImage.includes('url(')) return null;
                let bgMark = null, borderMark = false;
                const bg = parseRGBA(cs.backgroundColor);
                if (bg && saturation(bg) < 0.22) {
                    const lum = luminance(bg);
                    if (lum > 0.86) bgMark = '1';
                    else if (lum > 0.65) bgMark = '2';
                }
                const bc = parseRGBA(cs.borderTopColor);
                if (bc && saturation(bc) < 0.2 && luminance(bc) > 0.72) borderMark = true;
                return (bgMark || borderMark) ? [el, bgMark, borderMark] : null;
            };

            const drain = deadline => {
                drainScheduled = false;
                if (!document.getElementById(styleId)) { queue.length = 0; return; }
                if (scrolling) return; // resumed by the scroll-idle timer
                const writes = [];
                let budget = 400;
                while (queue.length && budget-- > 0 && deadline.timeRemaining() > 1) {
                    const el = queue.pop();
                    if (seen.has(el) || !el.isConnected || skipTags.has(el.tagName)) continue;
                    seen.add(el);
                    if (el.hasAttribute('data-ren-dark-bg')) continue;
                    const mark = classify(el);
                    if (mark) writes.push(mark);
                }
                for (const [el, bgMark, borderMark] of writes) {
                    if (bgMark) el.setAttribute('data-ren-dark-bg', bgMark);
                    if (borderMark) el.setAttribute('data-ren-dark-border', '1');
                }
                if (queue.length) scheduleDrain();
            };

            function scheduleDrain() {
                if (drainScheduled || scrolling || !queue.length) return;
                drainScheduled = true;
                idle(drain);
            }

            enqueue(document.body);

            if (document.body) {
                const obs = new MutationObserver(mutations => {
                    for (const m of mutations) {
                        for (const node of m.addedNodes) {
                            if (node.nodeType === 1) enqueue(node);
                        }
                    }
                });
                obs.observe(document.body, { childList: true, subtree: true });
                window.__renDarkObserver = obs;

                // Theme switches (site toggles its own dark mode) re-check native darkness once, when idle.
                let themeCheck = 0;
                const themeObs = new MutationObserver(() => {
                    clearTimeout(themeCheck);
                    themeCheck = setTimeout(() => {
                        if (!scrolling && isPageAlreadyDark()) cleanup();
                    }, 300);
                });
                themeObs.observe(document.documentElement, { attributes: true, attributeFilter: ['class', 'data-theme', 'data-color-mode', 'style'] });
                themeObs.observe(document.body, { attributes: true, attributeFilter: ['class', 'data-theme', 'data-color-mode'] });
                window.__renDarkThemeObserver = themeObs;

                const onScroll = () => {
                    scrolling = true;
                    clearTimeout(scrollIdle);
                    scrollIdle = setTimeout(() => {
                        scrolling = false;
                        // Pick up elements whose background changed without being re-inserted.
                        enqueue(document.body);
                    }, 180);
                };
                window.addEventListener('scroll', onScroll, { capture: true, passive: true });
                window.__renDarkScrollHandler = onScroll;

                setTimeout(() => {
                    if (!scrolling && isPageAlreadyDark()) cleanup();
                }, 700);
            }
            return true;
        }

        sweep(document.body);

        if (document.body) {
            const pending = new Set();
            let scheduled = false;
            const obs = new MutationObserver(mutations => {
                for (const m of mutations) {
                    for (const node of m.addedNodes) {
                        if (node.nodeType === 1) pending.add(node);
                    }
                }
                if (!scheduled && pending.size > 0) {
                    scheduled = true;
                    requestAnimationFrame(() => {
                        scheduled = false;
                        for (const node of pending) sweep(node);
                        pending.clear();
                    });
                }
            });
            obs.observe(document.body, { childList: true, subtree: true });
            window.__renDarkObserver = obs;

            let scrollTimer = 0;
            const onScroll = () => {
                clearTimeout(scrollTimer);
                scrollTimer = setTimeout(() => sweep(document.body), 220);
            };
            window.addEventListener('scroll', onScroll, { capture: true, passive: true });
            window.__renDarkScrollHandler = onScroll;

            setTimeout(() => {
                if (isPageAlreadyDark()) cleanup();
            }, 700);
        }
        return true;
        """
}
