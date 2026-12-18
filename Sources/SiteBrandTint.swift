import CoreGraphics
import Foundation
import ImageIO
import Observation
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Website Brand Tint & Liquid Glass Highlight

/// Resolves a subtle, recognizable brand tint color for any website URL:
/// 1. Instant curated brand palette for popular websites (e.g. Kick -> green, YouTube -> red, Twitch -> purple).
/// 2. Live `WebPage.themeColor` when chromatic (not pure black, white, or gray).
/// 3. Asynchronously extracted dominant chromatic color from the website's favicon (cached in memory).
/// 4. Graceful fallback to `BookmarkCategory.classify(url:).pastelTint`.
@MainActor
@Observable
final class SiteBrandTintStore {
    static let shared = SiteBrandTintStore()

    private(set) var extractedColors: [String: RGBColor] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var failedHosts: Set<String> = []

    struct RGBColor: Equatable, Sendable {
        let r: Double
        let g: Double
        let b: Double

        var color: Color {
            Color(red: r, green: g, blue: b)
        }
    }

    private init() {}

    /// Returns a subtle, readable brand color for the given website URL, or `nil` for non-web / start page URLs.
    func tintColor(for url: URL?, pageThemeColor: Color? = nil) -> Color? {
        guard let url, url.scheme != "about", let rawHost = url.host()?.lowercased(), !rawHost.isEmpty else {
            return nil
        }

        if let curated = Self.curatedColor(forHost: rawHost) {
            return curated.color
        }

        if let pageThemeColor, let normalized = Self.normalizedChromaticColor(from: pageThemeColor) {
            return normalized.color
        }

        if let cached = extractedColors[rawHost] {
            return cached.color
        }

        if !inFlight.contains(rawHost), !failedHosts.contains(rawHost) {
            inFlight.insert(rawHost)
            Task { [weak self] in
                await self?.extractFaviconColor(forHost: rawHost, originalURL: url)
            }
        }

        let category = BookmarkCategory.classify(url: url)
        return category == .general ? nil : category.pastelTint
    }

    // MARK: - Curated Brand Colors

    private static let twoPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.au", "net.au", "org.au",
        "co.jp", "ne.jp", "or.jp",
        "com.br", "co.nz", "co.in", "com.mx", "co.za", "co.kr",
    ]

    /// Hand-tuned brand colors calibrated to read cleanly as gentle Liquid Glass tints in both light and dark modes.
    private static let curatedBrands: [String: RGBColor] = [
        // Streaming, Video & Audio
        "kick": RGBColor(r: 0.22, g: 0.92, b: 0.28),          // Kick bright green
        "youtube": RGBColor(r: 1.00, g: 0.18, b: 0.24),       // YouTube red
        "youtu": RGBColor(r: 1.00, g: 0.18, b: 0.24),
        "twitch": RGBColor(r: 0.58, g: 0.32, b: 1.00),        // Twitch purple
        "twitchtv": RGBColor(r: 0.58, g: 0.32, b: 1.00),
        "rumble": RGBColor(r: 0.52, g: 0.80, b: 0.26),        // Rumble lime green
        "spotify": RGBColor(r: 0.12, g: 0.78, b: 0.36),       // Spotify green
        "netflix": RGBColor(r: 0.92, g: 0.12, b: 0.16),       // Netflix red
        "hulu": RGBColor(r: 0.12, g: 0.90, b: 0.52),          // Hulu mint green
        "disneyplus": RGBColor(r: 0.16, g: 0.46, b: 0.96),    // Disney sapphire
        "max": RGBColor(r: 0.26, g: 0.40, b: 1.00),           // Max cobalt
        "hbomax": RGBColor(r: 0.46, g: 0.26, b: 0.98),
        "primevideo": RGBColor(r: 0.10, g: 0.66, b: 0.96),    // Prime cyan-blue
        "peacocktv": RGBColor(r: 0.16, g: 0.74, b: 0.88),
        "paramountplus": RGBColor(r: 0.10, g: 0.44, b: 0.96),
        "crunchyroll": RGBColor(r: 0.96, g: 0.48, b: 0.14),   // Crunchyroll orange
        "soundcloud": RGBColor(r: 1.00, g: 0.38, b: 0.10),    // SoundCloud orange
        "vimeo": RGBColor(r: 0.12, g: 0.72, b: 0.92),         // Vimeo cyan
        "odysee": RGBColor(r: 0.92, g: 0.20, b: 0.42),
        "pandora": RGBColor(r: 0.18, g: 0.46, b: 0.96),
        "bandcamp": RGBColor(r: 0.16, g: 0.66, b: 0.76),
        "plex": RGBColor(r: 0.92, g: 0.66, b: 0.14),
        "imdb": RGBColor(r: 0.96, g: 0.78, b: 0.14),          // IMDb gold
        "letterboxd": RGBColor(r: 0.12, g: 0.86, b: 0.36),
        "rottentomatoes": RGBColor(r: 0.96, g: 0.24, b: 0.18),

        // Social & Messaging
        "discord": RGBColor(r: 0.36, g: 0.42, b: 0.96),       // Discord blurple
        "reddit": RGBColor(r: 1.00, g: 0.32, b: 0.12),        // Reddit orange-red
        "instagram": RGBColor(r: 0.92, g: 0.24, b: 0.54),     // Instagram rose-magenta
        "facebook": RGBColor(r: 0.14, g: 0.48, b: 0.96),      // Facebook blue
        "tiktok": RGBColor(r: 1.00, g: 0.22, b: 0.40),        // TikTok rose
        "whatsapp": RGBColor(r: 0.16, g: 0.82, b: 0.42),      // WhatsApp green
        "telegram": RGBColor(r: 0.18, g: 0.66, b: 0.92),      // Telegram sky
        "signal": RGBColor(r: 0.24, g: 0.48, b: 0.96),
        "linkedin": RGBColor(r: 0.10, g: 0.48, b: 0.84),      // LinkedIn blue
        "pinterest": RGBColor(r: 0.90, g: 0.14, b: 0.22),     // Pinterest red
        "snapchat": RGBColor(r: 0.96, g: 0.82, b: 0.16),      // Snapchat gold
        "bsky": RGBColor(r: 0.12, g: 0.56, b: 1.00),          // Bluesky azure
        "bluesky": RGBColor(r: 0.12, g: 0.56, b: 1.00),
        "mastodon": RGBColor(r: 0.42, g: 0.38, b: 0.98),
        "messenger": RGBColor(r: 0.16, g: 0.52, b: 1.00),
        "x": RGBColor(r: 0.52, g: 0.62, b: 0.76),             // Cool ice-slate
        "twitter": RGBColor(r: 0.18, g: 0.64, b: 0.96),

        // AI, Tech & Developer
        "chatgpt": RGBColor(r: 0.10, g: 0.72, b: 0.54),       // OpenAI emerald
        "openai": RGBColor(r: 0.10, g: 0.72, b: 0.54),
        "claude": RGBColor(r: 0.88, g: 0.48, b: 0.34),        // Claude terracotta
        "anthropic": RGBColor(r: 0.88, g: 0.48, b: 0.34),
        "gemini": RGBColor(r: 0.44, g: 0.50, b: 1.00),        // Gemini periwinkle
        "perplexity": RGBColor(r: 0.16, g: 0.72, b: 0.72),    // Perplexity teal
        "deepseek": RGBColor(r: 0.32, g: 0.48, b: 0.98),
        "mistral": RGBColor(r: 1.00, g: 0.46, b: 0.16),
        "huggingface": RGBColor(r: 1.00, g: 0.76, b: 0.16),
        "github": RGBColor(r: 0.54, g: 0.46, b: 0.96),        // GitHub violet-indigo
        "gitlab": RGBColor(r: 0.98, g: 0.44, b: 0.18),        // GitLab orange
        "bitbucket": RGBColor(r: 0.12, g: 0.46, b: 0.94),
        "stackoverflow": RGBColor(r: 0.96, g: 0.52, b: 0.16), // Stack Overflow orange
        "cloudflare": RGBColor(r: 0.96, g: 0.52, b: 0.14),    // Cloudflare orange
        "supabase": RGBColor(r: 0.24, g: 0.82, b: 0.56),      // Supabase green
        "netlify": RGBColor(r: 0.14, g: 0.78, b: 0.74),       // Netlify teal
        "swift": RGBColor(r: 0.96, g: 0.36, b: 0.22),
        "aws": RGBColor(r: 1.00, g: 0.60, b: 0.10),
        "digitalocean": RGBColor(r: 0.08, g: 0.50, b: 1.00),
        "npm": RGBColor(r: 0.84, g: 0.22, b: 0.22),
        "npmjs": RGBColor(r: 0.84, g: 0.22, b: 0.22),
        "replit": RGBColor(r: 0.96, g: 0.42, b: 0.14),
        "producthunt": RGBColor(r: 0.86, g: 0.34, b: 0.20),

        // Productivity & Search
        "google": RGBColor(r: 0.26, g: 0.54, b: 0.96),        // Google blue
        "gmail": RGBColor(r: 0.94, g: 0.28, b: 0.24),         // Gmail red
        "apple": RGBColor(r: 0.38, g: 0.74, b: 0.98),         // Apple sky-silver
        "icloud": RGBColor(r: 0.24, g: 0.64, b: 0.98),
        "microsoft": RGBColor(r: 0.10, g: 0.52, b: 0.88),     // Microsoft blue
        "outlook": RGBColor(r: 0.10, g: 0.52, b: 0.92),
        "office": RGBColor(r: 0.92, g: 0.30, b: 0.16),
        "bing": RGBColor(r: 0.10, g: 0.66, b: 0.74),
        "duckduckgo": RGBColor(r: 0.88, g: 0.36, b: 0.22),    // DuckDuckGo orange
        "yahoo": RGBColor(r: 0.48, g: 0.20, b: 0.92),         // Yahoo purple
        "slack": RGBColor(r: 0.88, g: 0.22, b: 0.46),         // Slack magenta
        "figma": RGBColor(r: 0.64, g: 0.36, b: 1.00),         // Figma violet
        "linear": RGBColor(r: 0.38, g: 0.44, b: 0.88),        // Linear indigo
        "canva": RGBColor(r: 0.08, g: 0.78, b: 0.82),         // Canva teal
        "dropbox": RGBColor(r: 0.08, g: 0.44, b: 1.00),       // Dropbox blue
        "trello": RGBColor(r: 0.08, g: 0.50, b: 0.82),
        "asana": RGBColor(r: 0.96, g: 0.38, b: 0.44),
        "jira": RGBColor(r: 0.14, g: 0.48, b: 0.98),
        "atlassian": RGBColor(r: 0.14, g: 0.48, b: 0.98),
        "zoom": RGBColor(r: 0.20, g: 0.56, b: 1.00),          // Zoom blue
        "proton": RGBColor(r: 0.46, g: 0.34, b: 1.00),        // Proton purple
        "evernote": RGBColor(r: 0.12, g: 0.68, b: 0.34),
        "todoist": RGBColor(r: 0.90, g: 0.28, b: 0.22),
        "airtable": RGBColor(r: 0.16, g: 0.68, b: 0.96),

        // Gaming
        "steam": RGBColor(r: 0.18, g: 0.60, b: 0.92),         // Steam blue
        "steampowered": RGBColor(r: 0.18, g: 0.60, b: 0.92),
        "roblox": RGBColor(r: 0.12, g: 0.64, b: 1.00),
        "chess": RGBColor(r: 0.50, g: 0.74, b: 0.30),         // Chess.com green
        "lichess": RGBColor(r: 0.64, g: 0.68, b: 0.74),
        "ign": RGBColor(r: 0.84, g: 0.16, b: 0.18),

        // Shopping, Travel & Finance
        "amazon": RGBColor(r: 1.00, g: 0.62, b: 0.10),        // Amazon amber
        "ebay": RGBColor(r: 0.90, g: 0.24, b: 0.26),
        "etsy": RGBColor(r: 0.95, g: 0.40, b: 0.14),
        "walmart": RGBColor(r: 0.08, g: 0.50, b: 0.92),
        "target": RGBColor(r: 0.88, g: 0.12, b: 0.16),
        "bestbuy": RGBColor(r: 0.12, g: 0.44, b: 0.92),
        "shopify": RGBColor(r: 0.56, g: 0.78, b: 0.28),       // Shopify green
        "homedepot": RGBColor(r: 0.98, g: 0.42, b: 0.08),
        "ikea": RGBColor(r: 0.14, g: 0.44, b: 0.86),
        "stripe": RGBColor(r: 0.40, g: 0.38, b: 1.00),        // Stripe indigo
        "paypal": RGBColor(r: 0.10, g: 0.50, b: 0.86),        // PayPal blue
        "venmo": RGBColor(r: 0.12, g: 0.60, b: 0.94),
        "robinhood": RGBColor(r: 0.08, g: 0.82, b: 0.16),     // Robinhood green
        "coinbase": RGBColor(r: 0.12, g: 0.38, b: 1.00),
        "chase": RGBColor(r: 0.12, g: 0.50, b: 0.84),
        "fidelity": RGBColor(r: 0.32, g: 0.66, b: 0.26),
        "airbnb": RGBColor(r: 1.00, g: 0.36, b: 0.40),        // Airbnb coral
        "doordash": RGBColor(r: 1.00, g: 0.22, b: 0.14),
        "instacart": RGBColor(r: 0.28, g: 0.72, b: 0.22),
        "zillow": RGBColor(r: 0.10, g: 0.48, b: 1.00),
        "yelp": RGBColor(r: 0.86, g: 0.18, b: 0.18),
        "patreon": RGBColor(r: 1.00, g: 0.28, b: 0.32),
        "kickstarter": RGBColor(r: 0.08, g: 0.82, b: 0.48),

        // News, Reading & Learning
        "bbc": RGBColor(r: 0.84, g: 0.18, b: 0.20),
        "cnn": RGBColor(r: 0.86, g: 0.14, b: 0.18),
        "espn": RGBColor(r: 0.88, g: 0.18, b: 0.22),
        "theverge": RGBColor(r: 0.64, g: 0.34, b: 0.92),      // The Verge purple
        "techcrunch": RGBColor(r: 0.12, g: 0.70, b: 0.16),    // TechCrunch green
        "substack": RGBColor(r: 1.00, g: 0.42, b: 0.12),      // Substack orange
        "medium": RGBColor(r: 0.18, g: 0.64, b: 0.24),
        "ycombinator": RGBColor(r: 1.00, g: 0.42, b: 0.08),   // Hacker News orange
        "duolingo": RGBColor(r: 0.36, g: 0.82, b: 0.10),      // Duolingo green
        "strava": RGBColor(r: 0.98, g: 0.32, b: 0.08),        // Strava orange
        "goodreads": RGBColor(r: 0.68, g: 0.52, b: 0.32),
    ]

    private static func curatedColor(forHost rawHost: String) -> RGBColor? {
        var host = rawHost
        for prefix in ["www.", "m.", "mobile.", "web.", "en."] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
            break
        }
        let parts = host.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return nil }

        // Check service-specific subdomains first (e.g. gemini.google.com, mail.google.com, drive.google.com).
        if parts.count >= 3 && parts[parts.count - 2] == "google" {
            switch parts[0] {
            case "gemini": return curatedBrands["gemini"]
            case "mail": return curatedBrands["gmail"]
            case "drive": return RGBColor(r: 0.14, g: 0.72, b: 0.42)
            case "docs": return RGBColor(r: 0.24, g: 0.52, b: 0.96)
            case "sheets": return RGBColor(r: 0.12, g: 0.68, b: 0.38)
            case "slides": return RGBColor(r: 0.96, g: 0.72, b: 0.12)
            case "calendar": return RGBColor(r: 0.24, g: 0.54, b: 0.96)
            case "meet": return RGBColor(r: 0.12, g: 0.70, b: 0.46)
            case "maps": return RGBColor(r: 0.20, g: 0.68, b: 0.38)
            case "music": return curatedBrands["youtube"]
            default: break
            }
        }
        if parts.count >= 2 && parts[0] == "music" && parts[1] == "apple" {
            return RGBColor(r: 0.98, g: 0.24, b: 0.36)
        }

        let core: String
        if parts.count == 1 {
            core = parts[0]
        } else if parts.count >= 3 && twoPartSuffixes.contains("\(parts[parts.count - 2]).\(parts[parts.count - 1])") {
            core = parts[parts.count - 3]
        } else if parts.count >= 2 {
            core = parts[parts.count - 2]
        } else {
            core = host
        }

        return curatedBrands[core]
    }

    // MARK: - Live Theme Color & Favicon Extraction

    private static func normalizedChromaticColor(from color: Color) -> RGBColor? {
        #if canImport(AppKit)
        guard let converted = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let r = Double(converted.redComponent)
        let g = Double(converted.greenComponent)
        let b = Double(converted.blueComponent)
        #elseif canImport(UIKit)
        var rF: CGFloat = 0, gF: CGFloat = 0, bF: CGFloat = 0, aF: CGFloat = 0
        guard UIColor(color).getRed(&rF, green: &gF, blue: &bF, alpha: &aF) else { return nil }
        let r = Double(rF), g = Double(gF), b = Double(bF)
        #endif
        return normalizeChromaticRGB(r: r, g: g, b: b)
    }

    private nonisolated static func normalizeChromaticRGB(r: Double, g: Double, b: Double) -> RGBColor? {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC
        guard maxC > 0.14 else { return nil }
        let sat = delta / maxC
        // Ignore near-neutral grays/blacks/whites so dark-mode page headers don't wash out the tint.
        guard sat >= 0.24, delta >= 0.12 else { return nil }

        // Compute hue and clamp saturation/brightness into a pleasant Liquid Glass range.
        var hue: Double = 0
        if delta > 0 {
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        let targetSat = min(0.84, max(0.55, sat))
        let targetVal = min(0.96, max(0.76, maxC))
        return rgbFromHSV(h: hue, s: targetSat, v: targetVal)
    }

    private nonisolated static func rgbFromHSV(h: Double, s: Double, v: Double) -> RGBColor {
        let i = Int((h * 6).rounded(.down))
        let f = h * 6 - Double(i)
        let p = v * (1 - s)
        let q = v * (1 - f * s)
        let t = v * (1 - (1 - f) * s)
        switch i % 6 {
        case 0: return RGBColor(r: v, g: t, b: p)
        case 1: return RGBColor(r: q, g: v, b: p)
        case 2: return RGBColor(r: p, g: v, b: t)
        case 3: return RGBColor(r: p, g: q, b: v)
        case 4: return RGBColor(r: t, g: p, b: v)
        default: return RGBColor(r: v, g: p, b: q)
        }
    }

    private func extractFaviconColor(forHost host: String, originalURL: URL) async {
        defer { inFlight.remove(host) }

        let scheme = originalURL.scheme ?? "https"
        let candidates: [URL] = [
            URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=64"),
            URL(string: "\(scheme)://\(host)/apple-touch-icon.png"),
            URL(string: "\(scheme)://\(host)/favicon.ico"),
        ].compactMap { $0 }

        for candidate in candidates {
            var request = URLRequest(url: candidate)
            request.timeoutInterval = 5
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count >= 64 else { continue }

            let extracted = await Task.detached(priority: .utility) {
                Self.dominantChromaticColor(from: data)
            }.value

            if let extracted {
                extractedColors[host] = extracted
                return
            }
        }

        failedHosts.insert(host)
    }

    private nonisolated static func dominantChromaticColor(from data: Data) -> RGBColor? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let raw = CGImageSourceCreateImageAtIndex(source, 0, nil),
              raw.width >= 8, raw.height >= 8 else { return nil }

        let size = 32
        let bytesPerRow = size * 4
        var pixels = [UInt8](repeating: 0, count: size * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .medium
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: size, height: size))

        // Bucket chromatic pixels into 24 hue bins weighted by saturation to find the dominant brand hue.
        let binCount = 24
        var binWeight = [Double](repeating: 0, count: binCount)
        var binR = [Double](repeating: 0, count: binCount)
        var binG = [Double](repeating: 0, count: binCount)
        var binB = [Double](repeating: 0, count: binCount)

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3])
            guard a > 120 else { continue }
            let invA = 1.0 / a
            let r = min(1.0, Double(pixels[i]) * invA)
            let g = min(1.0, Double(pixels[i + 1]) * invA)
            let b = min(1.0, Double(pixels[i + 2]) * invA)

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            guard maxC > 0.16, delta > 0.12 else { continue }
            let sat = delta / maxC
            guard sat >= 0.26 else { continue }

            var hue: Double = 0
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }

            let bin = min(binCount - 1, Int(hue * Double(binCount)))
            let weight = sat * sat * (a / 255.0)
            binWeight[bin] += weight
            binR[bin] += r * weight
            binG[bin] += g * weight
            binB[bin] += b * weight
        }

        var bestBin = -1
        var bestWeight = 2.0 // require a meaningful cluster of chromatic pixels
        for b in 0..<binCount where binWeight[b] > bestWeight {
            bestWeight = binWeight[b]
            bestBin = b
        }
        guard bestBin >= 0 else { return nil }

        let avgR = binR[bestBin] / bestWeight
        let avgG = binG[bestBin] / bestWeight
        let avgB = binB[bestBin] / bestWeight
        return normalizeChromaticRGB(r: avgR, g: avgG, b: avgB)
    }
}

// MARK: - Subtle Liquid Glass Site Pill Background

/// A gentle, translucent Liquid Glass highlight capsule tinted with the website's brand color.
struct SiteLiquidGlassPillBackground: View {
    let tint: Color
    let colorScheme: ColorScheme
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast

    var body: some View {
        if reduceTransparency || contrast == .increased {
            Capsule()
                .fill(tint.opacity(colorScheme == .dark ? 0.28 : 0.22))
                .overlay {
                    Capsule()
                        .strokeBorder(tint.opacity(contrast == .increased ? 0.72 : 0.45), lineWidth: 1)
                }
        } else {
            let topOpacity = colorScheme == .dark ? 0.22 : 0.18
            let bottomOpacity = colorScheme == .dark ? 0.11 : 0.09
            let sheenOpacity = colorScheme == .dark ? 0.14 : 0.34
            let rimOpacity = colorScheme == .dark ? 0.34 : 0.30

            Capsule()
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(topOpacity), tint.opacity(bottomOpacity)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.white.opacity(sheenOpacity), .clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                }
                .overlay {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [tint.opacity(rimOpacity), tint.opacity(rimOpacity * 0.45)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                }
                .shadow(color: tint.opacity(colorScheme == .dark ? 0.20 : 0.14), radius: 6, y: 1)
        }
    }
}
