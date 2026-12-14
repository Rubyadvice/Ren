import CryptoKit
import Foundation
import WebKit

struct SponsorBlockSegment: Codable, Sendable {
    let start: Double
    let end: Double
    let category: String
}

/// Privacy-preserving YouTube SponsorBlock client using 4-character SHA-256 video ID hash prefixes
/// so full video IDs are never sent over the network.
actor SponsorBlockClient {
    static let shared = SponsorBlockClient()
    private var cache: [String: [SponsorBlockSegment]] = [:]

    func segments(for videoID: String) async -> [SponsorBlockSegment] {
        guard videoID.count >= 8, videoID.count <= 16 else { return [] }
        if let cached = cache[videoID] { return cached }

        let hashHex = SHA256.hash(data: Data(videoID.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let prefix = String(hashHex.prefix(4))
        guard let url = URL(string: "https://sponsor.ajay.app/api/skipSegments/\(prefix)?categories=%5B%22sponsor%22,%22selfpromo%22,%22interaction%22%5D") else {
            return []
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                cache[videoID] = []
                return []
            }
            struct PrefixEntry: Decodable {
                struct RawSegment: Decodable {
                    let segment: [Double]
                    let category: String
                }
                let videoID: String
                let segments: [RawSegment]
            }
            let decoded = try JSONDecoder().decode([PrefixEntry].self, from: data)
            let matched = decoded.first { $0.videoID == videoID }?.segments.compactMap { raw -> SponsorBlockSegment? in
                guard raw.segment.count == 2, raw.segment[1] > raw.segment[0] else { return nil }
                return SponsorBlockSegment(start: raw.segment[0], end: raw.segment[1], category: raw.category)
            } ?? []
            cache[videoID] = matched
            return matched
        } catch {
            return []
        }
    }
}

@MainActor
enum SponsorBlock {
    static let world = WKContentWorld.world(name: "Ren SponsorBlock")
    static let messageName = "renSponsorBlock"

    static var userScript: WKUserScript {
        WKUserScript(
            source: scriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        )
    }

    private static let scriptSource = """
        (() => {
            const host = location.hostname.toLowerCase();
            if (!(host === 'youtube.com' || host.endsWith('.youtube.com'))) return;
            if (window.__renSponsorBlockInstalled) return;
            window.__renSponsorBlockInstalled = true;

            let activeVideoId = null;
            let segments = [];
            let lastSkippedKey = '';

            window.__renApplySponsorSegments = (videoId, list) => {
                if (videoId !== activeVideoId) return;
                segments = Array.isArray(list) ? list : [];
            };

            const showToast = label => {
                let toast = document.getElementById('__ren_sb_toast');
                if (!toast) {
                    toast = document.createElement('div');
                    toast.id = '__ren_sb_toast';
                    Object.assign(toast.style, {
                        position: 'fixed', bottom: '84px', right: '20px', zIndex: '2147483646',
                        padding: '8px 14px', borderRadius: '999px',
                        background: 'rgba(18, 22, 32, 0.86)', color: '#fff',
                        border: '1px solid rgba(255,255,255,0.18)',
                        fontFamily: '-apple-system, BlinkMacSystemFont, sans-serif',
                        fontSize: '12px', fontWeight: '600',
                        backdropFilter: 'blur(12px)', WebkitBackdropFilter: 'blur(12px)',
                        transition: 'opacity 0.25s ease', pointerEvents: 'none'
                    });
                    document.documentElement.appendChild(toast);
                }
                toast.textContent = label;
                toast.style.opacity = '1';
                clearTimeout(toast.__timer);
                toast.__timer = setTimeout(() => { toast.style.opacity = '0'; }, 2400);
            };

            const checkVideoId = () => {
                const params = new URLSearchParams(location.search);
                const vid = params.get('v');
                if (vid && vid !== activeVideoId) {
                    activeVideoId = vid;
                    segments = [];
                    lastSkippedKey = '';
                    try {
                        window.webkit?.messageHandlers?.renSponsorBlock?.postMessage({ videoID: vid });
                    } catch (_) {}
                }
            };

            const attachVideoMonitor = () => {
                const video = document.querySelector('video');
                if (!video || video.__renSBHooked) return;
                video.__renSBHooked = true;
                video.addEventListener('timeupdate', () => {
                    if (!segments.length || video.paused) return;
                    const t = video.currentTime;
                    for (const seg of segments) {
                        const key = `${activeVideoId}:${seg.start}`;
                        if (t >= seg.start && t < seg.end - 0.5 && lastSkippedKey !== key) {
                            lastSkippedKey = key;
                            video.currentTime = seg.end;
                            const label = seg.category === 'selfpromo' ? 'Skipped self-promo' :
                                          seg.category === 'interaction' ? 'Skipped reminder' : 'Skipped sponsor';
                            showToast(label);
                            break;
                        }
                    }
                });
            };

            checkVideoId();
            attachVideoMonitor();
            setInterval(() => {
                checkVideoId();
                attachVideoMonitor();
            }, 1200);
        })();
        """
}

final class SponsorBlockMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var page: WebPage?

    init(page: WebPage) {
        self.page = page
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let videoID = body["videoID"] as? String else { return }
        Task { @MainActor [weak self] in
            guard let self, let page, ShieldEngine.shared.sponsorBlockEnabled else { return }
            let segments = await SponsorBlockClient.shared.segments(for: videoID)
            guard !segments.isEmpty,
                  let data = try? JSONEncoder().encode(segments),
                  let json = String(data: data, encoding: .utf8) else { return }
            _ = try? await page.callJavaScript(
                "window.__renApplySponsorSegments?.(videoID, JSON.parse(segmentsJSON));",
                arguments: ["videoID": videoID, "segmentsJSON": json],
                contentWorld: SponsorBlock.world
            )
        }
    }
}
