import Foundation
import OSLog
import WebKit

/// Debug-only scroll measurement. Off unless enabled with:
///   defaults write <Ren bundle id> RenScrollProbe -bool YES
/// Each real scroll gesture (wheel, trackpad, keyboard or touch) is summarized from the page's own
/// requestAnimationFrame cadence plus Long Animation Frame entries, then logged to the unified log:
///   log stream --predicate 'subsystem == "Ren" AND category == "ScrollProbe"'
/// Signposts in the same subsystem line Ren's own scroll work up with Instruments' Animation Hitches.
@MainActor
enum ScrollProbe {
    static let world = WKContentWorld.world(name: "Ren Scroll Probe")
    static let messageName = "renScrollProbe"
    static let log = Logger(subsystem: "Ren", category: "ScrollProbe")
    static let signposter = OSSignposter(subsystem: "Ren", category: "ScrollProbe")

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "RenScrollProbe") }

    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
    }

    private static let source = #"""
    (() => {
      if (window.__renScrollProbe) return;
      window.__renScrollProbe = true;
      let active = false, idleTimer = 0, start = 0, last = 0, intervals = [], loafMs = 0, loafCount = 0;
      try {
        new PerformanceObserver(list => {
          if (!active) return;
          for (const e of list.getEntries()) { loafCount++; loafMs += e.duration; }
        }).observe({ type: 'long-animation-frame', buffered: false });
      } catch (_) {
        try {
          new PerformanceObserver(list => {
            if (!active) return;
            for (const e of list.getEntries()) { loafCount++; loafMs += e.duration; }
          }).observe({ type: 'longtask', buffered: false });
        } catch (_) {}
      }
      const tick = now => {
        if (!active) return;
        if (last) intervals.push(now - last);
        last = now;
        requestAnimationFrame(tick);
      };
      const finish = () => {
        active = false;
        if (intervals.length < 10) return;
        const sorted = intervals.slice().sort((a, b) => a - b);
        const median = sorted[Math.floor(sorted.length / 2)];
        const frame = median < 11 ? 1000 / 120 : 1000 / 60;
        const dropped = intervals.reduce((n, dt) => n + Math.max(0, Math.round(dt / frame) - 1), 0);
        const pick = q => sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))];
        try {
          window.webkit.messageHandlers.renScrollProbe.postMessage({
            host: location.hostname,
            durationMs: Math.round(last - start),
            frames: intervals.length,
            hz: Math.round(1000 / frame),
            dropped,
            over33: intervals.filter(dt => dt > 33.4).length,
            p95: Math.round(pick(0.95) * 10) / 10,
            worst: Math.round(sorted[sorted.length - 1] * 10) / 10,
            longFrames: loafCount,
            longFrameMs: Math.round(loafMs)
          });
        } catch (_) {}
      };
      addEventListener('scroll', () => {
        if (!active) {
          active = true; start = performance.now(); last = 0; intervals = []; loafMs = 0; loafCount = 0;
          requestAnimationFrame(tick);
        }
        clearTimeout(idleTimer);
        idleTimer = setTimeout(finish, 300);
      }, { capture: true, passive: true });
    })();
    """#
}

@MainActor
final class ScrollProbeHandler: NSObject, WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let host = body["host"] as? String ?? "?"
        let value = { (key: String) in (body[key] as? NSNumber)?.doubleValue ?? 0 }
        ScrollProbe.signposter.emitEvent("ScrollSummary", "\(host, privacy: .public)")
        ScrollProbe.log.notice("""
            \(host, privacy: .public) \(Int(value("durationMs")))ms \(Int(value("hz")))Hz \
            frames=\(Int(value("frames"))) dropped=\(Int(value("dropped"))) >33ms=\(Int(value("over33"))) \
            p95=\(value("p95"))ms worst=\(value("worst"))ms \
            longFrames=\(Int(value("longFrames"))) (\(Int(value("longFrameMs")))ms)
            """)
    }
}
