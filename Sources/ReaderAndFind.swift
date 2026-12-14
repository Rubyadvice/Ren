import Foundation
import WebKit

@MainActor
enum ReaderMode {
    static let world = WKContentWorld.world(name: "Ren Reader")

    static let toggleScript = """
        const existing = document.getElementById('ren-reader-root');
        const existingStyle = document.getElementById('ren-reader-style');
        if (existing) {
            existing.remove();
            if (existingStyle) existingStyle.remove();
            if (globalThis.renReaderPrevOverflow !== undefined) {
                document.documentElement.style.overflow = globalThis.renReaderPrevOverflow;
                delete globalThis.renReaderPrevOverflow;
            }
            return false;
        }
        if (location.protocol !== 'http:' && location.protocol !== 'https:') return false;

        const pickContentRoot = () => {
            const selectors = [
                'article',
                'main article',
                '[role="main"] article',
                'main',
                '[role="main"]',
                '.post-content',
                '.article-content',
                '.entry-content',
                '#content'
            ];
            let best = null;
            let bestScore = 0;
            for (const selector of selectors) {
                for (const el of document.querySelectorAll(selector)) {
                    const textLen = (el.innerText || '').trim().length;
                    const pCount = el.querySelectorAll('p').length;
                    const score = textLen + pCount * 120;
                    if (score > bestScore && textLen > 200) {
                        best = el;
                        bestScore = score;
                    }
                }
                if (bestScore > 1200) break;
            }
            if (best) return best;

            // Fallback: pick the block container with the most paragraph text.
            const candidates = document.querySelectorAll('div, section');
            for (let i = 0; i < candidates.length && i < 300; i++) {
                const el = candidates[i];
                const pText = Array.from(el.querySelectorAll(':scope > p'))
                    .reduce((sum, p) => sum + (p.innerText || '').trim().length, 0);
                if (pText > bestScore) {
                    bestScore = pText;
                    best = el;
                }
            }
            return best || document.body;
        };

        const sourceRoot = pickContentRoot();
        if (!sourceRoot) return false;

        const clone = sourceRoot.cloneNode(true);
        const stripSelectors = [
            'script', 'style', 'noscript', 'iframe', 'form', 'nav', 'aside', 'footer',
            'button', 'input', 'select', 'textarea', '[role="navigation"]', '[role="banner"]',
            '[role="complementary"]', '[aria-hidden="true"]', '.ad', '.ads', '.advertisement',
            '.social-share', '.share-buttons', '.related-posts', '.comments', '#comments'
        ].join(',');
        clone.querySelectorAll(stripSelectors).forEach(node => node.remove());

        // Remove inline styles/classes that fight clean typography while preserving links & media.
        clone.querySelectorAll('*').forEach(el => {
            el.removeAttribute('style');
            el.removeAttribute('class');
            el.removeAttribute('width');
            el.removeAttribute('height');
        });

        const headingEl = document.querySelector('article h1, main h1, h1');
        const titleText = (headingEl?.innerText || document.title || location.hostname).trim();
        const author = document.querySelector('meta[name="author"]')?.content?.trim() || '';
        const timeEl = document.querySelector('article time, time[datetime]');
        const dateText = (timeEl?.innerText || '').trim();
        const bylineParts = [location.hostname, author, dateText].filter(Boolean);

        // Avoid duplicating the main h1 if it already appears at the top of the cloned content.
        const firstCloneH1 = clone.querySelector('h1');
        if (firstCloneH1 && firstCloneH1.innerText.trim() === titleText) {
            firstCloneH1.remove();
        }

        const style = document.createElement('style');
        style.id = 'ren-reader-style';
        style.textContent = `
            #ren-reader-root {
                position: fixed !important;
                inset: 0 !important;
                z-index: 2147483647 !important;
                overflow-y: auto !important;
                background: #ffffff !important;
                color: #1d1d1f !important;
                font-family: "New York", "Iowan Old Style", Georgia, serif !important;
                -webkit-font-smoothing: antialiased !important;
                text-rendering: optimizeLegibility !important;
            }
            @media (prefers-color-scheme: dark) {
                #ren-reader-root {
                    background: #1e1e1e !important;
                    color: #f5f5f7 !important;
                }
                #ren-reader-root .ren-reader-meta { color: #98989d !important; }
                #ren-reader-root a { color: #64a8ff !important; }
                #ren-reader-root blockquote { border-left-color: #48484a !important; color: #c7c7cc !important; }
                #ren-reader-root pre, #ren-reader-root code { background: #2c2c2e !important; }
                #ren-reader-root hr { border-color: #38383a !important; }
            }
            #ren-reader-article {
                max-width: 680px !important;
                margin: 0 auto !important;
                padding: 72px 28px 120px !important;
                font-size: 19px !important;
                line-height: 1.72 !important;
            }
            #ren-reader-article .ren-reader-title {
                font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif !important;
                font-size: 34px !important;
                font-weight: 700 !important;
                line-height: 1.2 !important;
                letter-spacing: -0.02em !important;
                margin: 0 0 12px 0 !important;
            }
            #ren-reader-article .ren-reader-meta {
                font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif !important;
                font-size: 13px !important;
                color: #6e6e73 !important;
                margin: 0 0 28px 0 !important;
            }
            #ren-reader-article h1, #ren-reader-article h2, #ren-reader-article h3 {
                font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif !important;
                line-height: 1.3 !important;
                margin: 1.6em 0 0.6em !important;
            }
            #ren-reader-article p { margin: 0 0 1.15em 0 !important; }
            #ren-reader-article img, #ren-reader-article picture, #ren-reader-article figure {
                max-width: 100% !important;
                height: auto !important;
                border-radius: 10px !important;
                margin: 20px 0 !important;
            }
            #ren-reader-article a { color: #0066cc !important; text-decoration: underline !important; }
            #ren-reader-article blockquote {
                margin: 20px 0 !important;
                padding-left: 18px !important;
                border-left: 3px solid #d2d2d7 !important;
                color: #515154 !important;
            }
            #ren-reader-article pre {
                overflow-x: auto !important;
                padding: 14px 16px !important;
                border-radius: 10px !important;
                background: #f5f5f7 !important;
                font-family: ui-monospace, "SF Mono", Menlo, monospace !important;
                font-size: 14px !important;
                line-height: 1.5 !important;
            }
            #ren-reader-article code {
                font-family: ui-monospace, "SF Mono", Menlo, monospace !important;
                font-size: 0.88em !important;
                padding: 2px 5px !important;
                border-radius: 5px !important;
                background: #f5f5f7 !important;
            }
            #ren-reader-article pre code { background: transparent !important; padding: 0 !important; }
            #ren-reader-article ul, #ren-reader-article ol { padding-left: 24px !important; margin: 0 0 1.2em !important; }
            #ren-reader-article li { margin-bottom: 0.45em !important; }
        `;

        const root = document.createElement('div');
        root.id = 'ren-reader-root';
        const article = document.createElement('article');
        article.id = 'ren-reader-article';

        const h1 = document.createElement('h1');
        h1.className = 'ren-reader-title';
        h1.textContent = titleText;
        article.appendChild(h1);

        if (bylineParts.length) {
            const meta = document.createElement('div');
            meta.className = 'ren-reader-meta';
            meta.textContent = bylineParts.join('  •  ');
            article.appendChild(meta);
        }

        const body = document.createElement('div');
        body.appendChild(clone);
        article.appendChild(body);
        root.appendChild(article);

        globalThis.renReaderPrevOverflow = document.documentElement.style.overflow;
        document.documentElement.style.overflow = 'hidden';
        (document.head || document.documentElement).appendChild(style);
        document.documentElement.appendChild(root);
        root.scrollTop = 0;
        return true;
        """
}

@MainActor
enum PageFind {
    static let world = WKContentWorld.world(name: "Ren Find")

    static let searchScript = """
        const clearHighlights = () => {
            if (typeof CSS !== 'undefined' && CSS.highlights) {
                CSS.highlights.delete('ren-find');
                CSS.highlights.delete('ren-find-active');
            }
            globalThis.renFindRanges = [];
            globalThis.renFindIndex = -1;
        };

        const ensureStyle = () => {
            if (document.getElementById('ren-find-style')) return;
            const style = document.createElement('style');
            style.id = 'ren-find-style';
            style.textContent = `
                ::highlight(ren-find) { background-color: rgba(255, 224, 71, 0.72); color: #000; }
                ::highlight(ren-find-active) { background-color: rgba(255, 149, 0, 0.92); color: #000; }
            `;
            (document.head || document.documentElement).appendChild(style);
        };

        clearHighlights();
        const needle = (query || '').trim().toLowerCase();
        if (!needle) return [0, 0];

        ensureStyle();
        const root = document.getElementById('ren-reader-root') || document.body;
        if (!root) return [0, 0];

        const ranges = [];
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
            acceptNode(node) {
                const parent = node.parentElement;
                if (!parent) return NodeFilter.FILTER_REJECT;
                const tag = parent.tagName;
                if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT') return NodeFilter.FILTER_REJECT;
                if (parent.offsetParent === null && getComputedStyle(parent).position !== 'fixed') return NodeFilter.FILTER_REJECT;
                return node.nodeValue && node.nodeValue.trim().length > 0 ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
            }
        });

        let node;
        while ((node = walker.nextNode()) && ranges.length < 1000) {
            const haystack = node.nodeValue.toLowerCase();
            let pos = 0;
            while ((pos = haystack.indexOf(needle, pos)) !== -1 && ranges.length < 1000) {
                const range = document.createRange();
                range.setStart(node, pos);
                range.setEnd(node, pos + needle.length);
                ranges.push(range);
                pos += needle.length;
            }
        }

        globalThis.renFindRanges = ranges;
        if (!ranges.length) return [0, 0];

        globalThis.renFindIndex = 0;
        if (typeof CSS !== 'undefined' && CSS.highlights && typeof Highlight !== 'undefined') {
            CSS.highlights.set('ren-find', new Highlight(...ranges));
            CSS.highlights.set('ren-find-active', new Highlight(ranges[0]));
        }
        const el = ranges[0].startContainer.parentElement;
        if (el) el.scrollIntoView({ block: 'center', behavior: 'smooth' });
        return [1, ranges.length];
        """

    static let stepScript = """
        const ranges = globalThis.renFindRanges || [];
        if (!ranges.length) return [0, 0];
        const prev = typeof globalThis.renFindIndex === 'number' ? globalThis.renFindIndex : 0;
        const next = (prev + (forward ? 1 : -1) + ranges.length) % ranges.length;
        globalThis.renFindIndex = next;
        if (typeof CSS !== 'undefined' && CSS.highlights && typeof Highlight !== 'undefined') {
            CSS.highlights.set('ren-find-active', new Highlight(ranges[next]));
        }
        const el = ranges[next].startContainer.parentElement;
        if (el) el.scrollIntoView({ block: 'center', behavior: 'smooth' });
        return [next + 1, ranges.length];
        """

    static let clearScript = """
        if (typeof CSS !== 'undefined' && CSS.highlights) {
            CSS.highlights.delete('ren-find');
            CSS.highlights.delete('ren-find-active');
        }
        globalThis.renFindRanges = [];
        globalThis.renFindIndex = -1;
        """
}
