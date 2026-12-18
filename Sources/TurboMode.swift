import Foundation
import Observation
import WebKit

/// Turbo Mode: public-WebKit scroll-smoothness engine for heavy dynamic social media feeds
/// (X, Instagram, Facebook, Reddit, Threads, TikTok, Bluesky, LinkedIn, YouTube).
/// Combines per-site `content-visibility: auto` for feed cells and off-screen video pausing that frees
/// the hardware video decoders. Turning Turbo Mode off also restores the classic Adaptive Dark Mode
/// path and Ren's full-rate scroll-time effects.
@MainActor
enum TurboMode {
    static let world = WKContentWorld.world(name: "Ren Turbo Mode")

    /// Heavy feed sites. Turbo Mode's page script runs only on these, and while Turbo Mode is on
    /// they keep WebKit's page rendering near 60 fps even with the 120 Hz toggle on (see
    /// `HighRefreshRate.pageRenderingUnlocked`).
    static let feedHosts = [
        "x.com", "twitter.com", "instagram.com", "facebook.com", "m.facebook.com",
        "reddit.com", "threads.net", "threads.com", "tiktok.com", "bsky.app",
        "linkedin.com", "youtube.com", "m.youtube.com"
    ]

    static func isFeedHost(_ rawHost: String?) -> Bool {
        guard var host = rawHost?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return feedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static let feedHostsJSON: String = {
        let data = (try? JSONSerialization.data(withJSONObject: feedHosts)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }()

    static var userScript: WKUserScript {
        WKUserScript(
            source: scriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        )
    }

    /// YouTube thumbnail preloader, in the page's own world because the card data lives on
    /// YouTube's Polymer elements. YouTube sets a thumbnail's `src` only ~25–70 px before the card
    /// scrolls in, so fast scrolls showed a band of empty slots at the leading edge. This fetches and
    /// decodes the exact source YouTube will pick about two screens ahead in both directions; when
    /// YouTube sets `src`, WebKit's memory cache serves it already decoded. If YouTube changes its
    /// data shape, no sources are found and nothing happens.
    static var youTubePreloadScript: WKUserScript {
        WKUserScript(
            source: youTubePreloadSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .page
        )
    }

    private static let youTubePreloadSource = #"""
    (() => {
      if (location.protocol !== 'https:') return;
      const host = location.hostname.toLowerCase();
      if (!(host === 'youtube.com' || host.endsWith('.youtube.com'))) return;
      if (window.__renThumbPreload || typeof IntersectionObserver === 'undefined') return;
      const state = window.__renThumbPreload = { started: 0, cardsSeen: 0 };

      const CARD = 'ytd-rich-item-renderer, ytd-video-renderer, yt-lockup-view-model';
      const MAX_IN_FLIGHT = 6;
      const KEEP = 80;
      const done = new WeakSet();
      const kept = [];
      const queued = new Map();
      let inFlight = 0;

      // Finds YouTube's thumbnail sources ([{url, width}], i.ytimg.com) in a card's data.
      const findSources = data => {
        const stack = [[data, 0]];
        let visited = 0;
        while (stack.length && visited < 400) {
          const [node, depth] = stack.pop();
          visited++;
          if (!node || typeof node !== 'object' || depth > 12) continue;
          if (Array.isArray(node)) {
            const first = node[0];
            if (first && typeof first.url === 'string' && first.url.indexOf('i.ytimg.com/vi') !== -1 &&
                typeof first.width === 'number') return node;
            for (let i = 0; i < node.length && i < 40; i++) stack.push([node[i], depth + 1]);
          } else {
            for (const key in node) {
              if (key === 'accessibility' || key === 'commandMetadata' || key === 'loggingDirectives') continue;
              stack.push([node[key], depth + 1]);
            }
          }
        }
        return null;
      };

      // YouTube's rule: the smallest source at least as wide as the card in device pixels, else the largest.
      const pickSource = (sources, cssWidth) => {
        const need = cssWidth * (window.devicePixelRatio || 1);
        const sorted = sources.filter(s => s && s.url && s.width).sort((a, b) => a.width - b.width);
        return (sorted.find(s => s.width >= need) || sorted[sorted.length - 1] || {}).url || null;
      };

      const cardData = card => {
        const owner = card.closest('ytd-rich-item-renderer, ytd-video-renderer') || card;
        return owner.data || (owner.__data && owner.__data.data) || card.data || null;
      };

      const pump = () => {
        while (inFlight < MAX_IN_FLIGHT && queued.size) {
          let best = null, bestDistance = Infinity;
          for (const [url, distance] of queued) {
            if (distance < bestDistance) { best = url; bestDistance = distance; }
          }
          queued.delete(best);
          inFlight++;
          state.started++;
          const im = new Image();
          try { im.fetchPriority = 'low'; } catch (_) {}
          im.src = best;
          const settle = () => { inFlight--; pump(); };
          (im.decode ? im.decode() : Promise.resolve()).then(settle, settle);
          kept.push(im);
          if (kept.length > KEEP) kept.shift();
        }
      };

      const io = new IntersectionObserver(entries => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue;
          const card = entry.target;
          io.unobserve(card);
          if (done.has(card)) continue;
          done.add(card);
          const img = card.querySelector('img.ytCoreImageHost, ytd-thumbnail img');
          if (!img || img.getAttribute('src')) continue;
          const data = cardData(card);
          const sources = data && findSources(data);
          if (!sources) continue;
          const url = pickSource(sources, entry.boundingClientRect.width);
          if (!url) continue;
          const rootTop = entry.rootBounds ? entry.rootBounds.top : 0;
          const rootBottom = entry.rootBounds ? entry.rootBounds.bottom : innerHeight;
          const r = entry.boundingClientRect;
          const distance = r.bottom < rootTop ? rootTop - r.bottom : Math.max(0, r.top - rootBottom);
          if (!queued.has(url)) queued.set(url, distance);
        }
        pump();
      }, { rootMargin: '200% 0px' });

      const watch = root => {
        if (!root || root.nodeType !== 1) return;
        if (root.matches(CARD)) { state.cardsSeen++; io.observe(root); }
        const cards = root.querySelectorAll(CARD);
        for (let i = 0; i < cards.length; i++) { state.cardsSeen++; io.observe(cards[i]); }
      };
      watch(document.documentElement);

      const pending = new Set();
      let scheduled = false;
      const schedule = window.requestIdleCallback ? cb => requestIdleCallback(cb, { timeout: 200 }) : cb => setTimeout(cb, 50);
      new MutationObserver(mutations => {
        for (const m of mutations) for (const node of m.addedNodes) if (node.nodeType === 1) pending.add(node);
        if (!scheduled && pending.size) {
          scheduled = true;
          schedule(() => {
            scheduled = false;
            for (const node of pending) watch(node);
            pending.clear();
          });
        }
      }).observe(document.documentElement, { childList: true, subtree: true });
    })();
    """#

    private static let scriptSource = #"""
    (() => {
      if (location.protocol !== 'http:' && location.protocol !== 'https:') return;
      const host = location.hostname.toLowerCase().replace(/^www\./, '');
      const heavyFeeds = \#(feedHostsJSON);
      const isFeedSite = heavyFeeds.some(h => host === h || host.endsWith('.' + h));
      if (!isFeedSite || window.__renTurboModeInstalled) return;
      window.__renTurboModeInstalled = true;

      // 1. Skip rendering off-screen feed cells, per site. X is left out on purpose: it
      //    virtualizes its own absolutely positioned cells, and placeholder heights make it jump.
      //    No page-wide "scrolling" class: toggling one restyles every element at scroll start/stop.
      //    YouTube's video grid is left out too: each row entering the viewport rendered in one
      //    burst, which made scroll steps uneven and thumbnail edges strobe at 120 Hz.
      const cellRules = [
        [['instagram.com'], 'article'],
        [['reddit.com'], 'shreddit-post, shreddit-comment'],
        [['youtube.com', 'm.youtube.com'], 'ytd-comment-thread-renderer']
      ];
      const matches = hosts => hosts.some(h => host === h || host.endsWith('.' + h));
      const cellSelector = cellRules.filter(([hosts]) => matches(hosts)).map(([, sel]) => sel).join(', ');
      let css = cellSelector ? `${cellSelector} { content-visibility: auto; contain-intrinsic-size: auto 420px; }` : '';
      // YouTube: a thumbnail slot is transparent until its image arrives, so a slot still loading
      // showed the white page. A medium frosted-glass tile sits behind the opaque thumbnail instead.
      // The 12 px corners come from YouTube's own radius and overflow on yt-thumbnail-view-model.
      if (matches(['youtube.com', 'm.youtube.com'])) {
        css += `
          yt-thumbnail-view-model, ytd-thumbnail #thumbnail {
            background: linear-gradient(180deg, rgba(255,255,255,.18), rgba(255,255,255,0) 45%), rgb(126 131 140 / .82);
            box-shadow: inset 0 0 0 1px rgba(255,255,255,.28);
          }
          html[dark] yt-thumbnail-view-model, html[dark] ytd-thumbnail #thumbnail {
            background: linear-gradient(180deg, rgba(255,255,255,.08), rgba(255,255,255,0) 45%), rgb(255 255 255 / .16);
            box-shadow: inset 0 0 0 1px rgba(255,255,255,.12);
          }`;
      }
      if (css) {
        const style = document.createElement('style');
        style.id = '__ren_turbo_mode';
        style.textContent = css;
        (document.head || document.documentElement).appendChild(style);
      }

      // 2. Off-screen video pausing (muted autoplay resumes on return) so hardware decoders stay free during scroll
      if (typeof IntersectionObserver !== 'undefined') {
        const observedVideos = new WeakSet();
        const videoIO = new IntersectionObserver(entries => {
          for (const entry of entries) {
            const video = entry.target;
            if (!(video instanceof HTMLVideoElement)) continue;
            if (!entry.isIntersecting && !video.paused) {
              // Remember muted autoplay so it can resume; never resume sound on its own.
              if (video.muted) video.__renTurboPaused = true;
              try { video.pause(); } catch (_) {}
            } else if (entry.isIntersecting && video.__renTurboPaused) {
              video.__renTurboPaused = false;
              if (video.paused && video.muted) {
                try { const p = video.play(); if (p && p.catch) p.catch(() => {}); } catch (_) {}
              }
            }
          }
        }, { rootMargin: '120px 0px', threshold: 0 });

        const registerVideos = root => {
          if (!root) return;
          if (root instanceof HTMLVideoElement) {
            if (!observedVideos.has(root)) {
              observedVideos.add(root);
              if (root.paused && (!root.preload || root.preload === 'auto')) root.preload = 'metadata';
              videoIO.observe(root);
            }
            return;
          }
          if (typeof root.querySelectorAll === 'function') {
            const videos = root.querySelectorAll('video');
            for (let i = 0; i < videos.length; i++) {
              registerVideos(videos[i]);
            }
          }
        };

        registerVideos(document);

        if (document.body) {
          const pending = new Set();
          let scheduled = false;
          const schedule = window.requestIdleCallback || (cb => requestAnimationFrame(cb));
          const mo = new MutationObserver(mutations => {
            for (const m of mutations) {
              for (const node of m.addedNodes) {
                if (node.nodeType === 1) pending.add(node);
              }
            }
            if (!scheduled && pending.size > 0) {
              scheduled = true;
              schedule(() => {
                scheduled = false;
                for (const node of pending) registerVideos(node);
                pending.clear();
              });
            }
          });
          mo.observe(document.body, { childList: true, subtree: true });
        }
      }
    })();
    """#
}

/// Turbo Mode's power awareness. When the Mac or iPhone is running hot (`.serious` or worse) or in
/// Low Power Mode, Ren's own decorative animations step down so the GPU and CPU budget goes to
/// page compositing instead of being throttled mid-feed.
@MainActor
@Observable
final class TurboPower {
    static let shared = TurboPower()

    var turboEnabled = true
    private(set) var constrained = false
    /// True when Turbo Mode is on and the device is hot or in Low Power Mode.
    var reduceEffects: Bool { turboEnabled && constrained }

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        refresh()
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            ProcessInfo.thermalStateDidChangeNotification,
            .NSProcessInfoPowerStateDidChange
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { TurboPower.shared.refresh() }
            })
        }
    }

    private func refresh() {
        let info = ProcessInfo.processInfo
        let hot = info.thermalState == .serious || info.thermalState == .critical
        let value = hot || info.isLowPowerModeEnabled
        if value != constrained { constrained = value }
    }
}
