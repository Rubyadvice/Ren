import Foundation
import WebKit

/// Smart Adaptive Dark Mode that converts light/white webpages to a comfortable dark palette
/// when Dark Mode is active (manually or via system settings), while leaving already-dark sites
/// and images/videos untouched.
@MainActor
enum AdaptiveDarkMode {
    static let world = WKContentWorld.world(name: "Ren AdaptiveDark")

    /// Evaluates the page's current background luminance and applies/removes dark styling with zero reload.
    static let applyScript = """
        const styleId = '__ren_adaptive_dark';
        const existing = document.getElementById(styleId);
        if (!active) {
            if (existing) existing.remove();
            return false;
        }
        if (location.protocol !== 'http:' && location.protocol !== 'https:') return false;

        const parseRGB = str => {
            if (!str || str === 'transparent' || str === 'rgba(0, 0, 0, 0)') return null;
            const m = str.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)(?:,\\s*([\\d.]+))?\\)/);
            if (!m) return null;
            const a = m[4] !== undefined ? parseFloat(m[4]) : 1;
            if (a < 0.2) return null;
            return [Number(m[1]) / 255, Number(m[2]) / 255, Number(m[3]) / 255];
        };

        const luminance = rgb => 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2];

        // Temporarily disable our own stylesheet to measure the page's true native background.
        if (existing) existing.disabled = true;
        const bodyRGB = document.body ? parseRGB(getComputedStyle(document.body).backgroundColor) : null;
        const htmlRGB = document.documentElement ? parseRGB(getComputedStyle(document.documentElement).backgroundColor) : null;
        const effectiveRGB = bodyRGB || htmlRGB;
        const lum = effectiveRGB ? luminance(effectiveRGB) : 1.0; // Default unstyled canvas is white.
        if (existing) existing.disabled = false;

        // Already dark site (e.g. X dark mode, GitHub dark mode, YouTube dark mode): leave untouched.
        if (lum < 0.42) {
            if (existing) existing.remove();
            return false;
        }

        let style = existing;
        if (!style) {
            style = document.createElement('style');
            style.id = styleId;
            (document.head || document.documentElement).appendChild(style);
        }
        style.textContent = `
            html {
                filter: invert(0.92) hue-rotate(180deg) !important;
                background-color: #161618 !important;
            }
            img, video, picture, canvas, iframe, embed, object,
            [style*="background-image"] {
                filter: invert(1) hue-rotate(180deg) !important;
            }
            img img, video img, picture img {
                filter: none !important;
            }
        `;
        return true;
        """
}
