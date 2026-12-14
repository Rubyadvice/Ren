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

    static var userScript: WKUserScript {
        WKUserScript(
            source: scriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        )
    }

    private static let scriptSource = #"""
    (() => {
      if (location.protocol !== 'http:' && location.protocol !== 'https:') return;
      const host = location.hostname.toLowerCase().replace(/^www\./, '');
      const heavyFeeds = [
        'x.com', 'twitter.com', 'instagram.com', 'facebook.com', 'm.facebook.com',
        'reddit.com', 'threads.net', 'threads.com', 'tiktok.com', 'bsky.app',
        'linkedin.com', 'youtube.com', 'm.youtube.com'
      ];
      const isFeedSite = heavyFeeds.some(h => host === h || host.endsWith('.' + h));
      if (!isFeedSite || window.__renTurboModeInstalled) return;
      window.__renTurboModeInstalled = true;

      // 1. Skip rendering off-screen feed cells, per site. X is left out on purpose: it
      //    virtualizes its own absolutely positioned cells, and placeholder heights make it jump.
      //    No page-wide "scrolling" class: toggling one restyles every element at scroll start/stop.
      const cellRules = [
        [['instagram.com'], 'article'],
        [['reddit.com'], 'shreddit-post, shreddit-comment'],
        [['youtube.com', 'm.youtube.com'], 'ytd-rich-item-renderer, ytd-comment-thread-renderer, ytd-video-renderer']
      ];
      const matches = hosts => hosts.some(h => host === h || host.endsWith('.' + h));
      const cellSelector = cellRules.filter(([hosts]) => matches(hosts)).map(([, sel]) => sel).join(', ');
      if (cellSelector) {
        const style = document.createElement('style');
        style.id = '__ren_turbo_mode';
        style.textContent = `${cellSelector} { content-visibility: auto; contain-intrinsic-size: auto 420px; }`;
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
