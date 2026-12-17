import CoreGraphics
import Foundation
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Website Categorization & Liquid Glass Color Palette

enum BookmarkCategory: String, CaseIterable, Sendable {
    case entertainment
    case productivity
    case social
    case techAI
    case shopping
    case news
    case general

    var label: String {
        switch self {
        case .entertainment: "Entertainment"
        case .productivity: "Productivity"
        case .social: "Social"
        case .techAI: "Tech & AI"
        case .shopping: "Shopping"
        case .news: "News & Reading"
        case .general: "General"
        }
    }

    var fallbackSymbol: String {
        switch self {
        case .entertainment: "play.fill"
        case .productivity: "briefcase.fill"
        case .social: "bubble.left.and.bubble.right.fill"
        case .techAI: "sparkles"
        case .shopping: "bag.fill"
        case .news: "newspaper.fill"
        case .general: "globe"
        }
    }

    /// Vibrant neighboring-hue gradient for the circular icon badge.
    var badgeGradient: LinearGradient {
        let colors: [Color] = switch self {
        case .entertainment:
            [Color(red: 1.00, green: 0.27, blue: 0.23), Color(red: 1.00, green: 0.22, blue: 0.42)]
        case .productivity:
            [Color(red: 0.04, green: 0.52, blue: 1.00), Color(red: 0.49, green: 0.61, blue: 1.00)]
        case .social:
            [Color(red: 0.16, green: 0.80, blue: 0.29), Color(red: 0.28, green: 0.82, blue: 0.86)]
        case .techAI:
            [Color(red: 0.43, green: 0.36, blue: 0.90), Color(red: 0.60, green: 0.56, blue: 1.00)]
        case .shopping:
            [Color(red: 1.00, green: 0.73, blue: 0.05), Color(red: 1.00, green: 0.58, blue: 0.48)]
        case .news:
            [Color(red: 1.00, green: 0.55, blue: 0.04), Color(red: 1.00, green: 0.72, blue: 0.30)]
        case .general:
            [Color(red: 0.39, green: 0.39, blue: 0.42), Color(red: 0.56, green: 0.56, blue: 0.60)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var glowColor: Color {
        switch self {
        case .entertainment: Color(red: 1.00, green: 0.25, blue: 0.35)
        case .productivity: Color(red: 0.14, green: 0.54, blue: 1.00)
        case .social: Color(red: 0.18, green: 0.80, blue: 0.45)
        case .techAI: Color(red: 0.50, green: 0.43, blue: 0.96)
        case .shopping: Color(red: 1.00, green: 0.66, blue: 0.20)
        case .news: Color(red: 1.00, green: 0.60, blue: 0.14)
        case .general: Color(red: 0.48, green: 0.48, blue: 0.52)
        }
    }

    /// Soft Apple-inspired pastel hue used to gently tint Liquid Glass and canvas tiles.
    var pastelTint: Color {
        switch self {
        case .entertainment: Color(red: 1.00, green: 0.42, blue: 0.52)
        case .productivity: Color(red: 0.38, green: 0.68, blue: 1.00)
        case .social: Color(red: 0.36, green: 0.84, blue: 0.58)
        case .techAI: Color(red: 0.68, green: 0.56, blue: 0.98)
        case .shopping: Color(red: 1.00, green: 0.80, blue: 0.34)
        case .news: Color(red: 1.00, green: 0.66, blue: 0.34)
        case .general: Color(red: 0.64, green: 0.64, blue: 0.68)
        }
    }

    func glassTint(prefersLightContent: Bool) -> Color {
        pastelTint.opacity(prefersLightContent ? 0.18 : 0.22)
    }

    func canvasTileFill(colorScheme: ColorScheme) -> Color {
        pastelTint.opacity(colorScheme == .dark ? 0.16 : 0.15)
    }

    func canvasTileBorder(colorScheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast {
            return pastelTint.opacity(colorScheme == .dark ? 0.72 : 0.65)
        }
        return pastelTint.opacity(colorScheme == .dark ? 0.28 : 0.26)
    }

    // MARK: - Classification

    private static let domainMap: [String: BookmarkCategory] = [
        // Entertainment & Media
        "youtube": .entertainment, "youtu": .entertainment, "rumble": .entertainment,
        "netflix": .entertainment, "twitch": .entertainment, "spotify": .entertainment,
        "hulu": .entertainment, "disneyplus": .entertainment, "max": .entertainment,
        "hbomax": .entertainment, "peacocktv": .entertainment, "primevideo": .entertainment,
        "paramountplus": .entertainment, "crunchyroll": .entertainment, "vimeo": .entertainment,
        "soundcloud": .entertainment, "music": .entertainment, "imdb": .entertainment,
        "rottentomatoes": .entertainment, "letterboxd": .entertainment, "steam": .entertainment,
        "steampowered": .entertainment, "ign": .entertainment, "gamespot": .entertainment,
        "roblox": .entertainment, "chess": .entertainment, "lichess": .entertainment,
        "kick": .entertainment, "odysee": .entertainment, "bitchute": .entertainment,
        "pandora": .entertainment, "tidal": .entertainment, "bandcamp": .entertainment,
        "plex": .entertainment, "fandango": .entertainment, "goodreads": .entertainment,

        // Productivity & Work
        "google": .productivity, "gmail": .productivity, "docs": .productivity,
        "drive": .productivity, "calendar": .productivity, "notion": .productivity,
        "linear": .productivity, "slack": .productivity, "icloud": .productivity,
        "apple": .productivity, "outlook": .productivity, "office": .productivity,
        "microsoft": .productivity, "live": .productivity, "dropbox": .productivity,
        "figma": .productivity, "canva": .productivity, "trello": .productivity,
        "asana": .productivity, "jira": .productivity, "atlassian": .productivity,
        "airtable": .productivity, "todoist": .productivity, "evernote": .productivity,
        "miro": .productivity, "zoom": .productivity, "meet": .productivity,
        "proton": .productivity, "fastmail": .productivity, "bing": .productivity,
        "duckduckgo": .productivity, "yahoo": .productivity, "wolframalpha": .productivity,
        "maps": .productivity, "weather": .productivity,

        // Social & Communication
        "x": .social, "twitter": .social, "instagram": .social, "facebook": .social,
        "tiktok": .social, "reddit": .social, "discord": .social, "whatsapp": .social,
        "linkedin": .social, "threads": .social, "bsky": .social, "bluesky": .social,
        "mastodon": .social, "snapchat": .social, "pinterest": .social, "tumblr": .social,
        "telegram": .social, "signal": .social, "messenger": .social, "quora": .social,
        "nextdoor": .social, "meetup": .social, "twitchtv": .social,

        // Tech, Developer & AI
        "github": .techAI, "gitlab": .techAI, "bitbucket": .techAI, "stackoverflow": .techAI,
        "chatgpt": .techAI, "openai": .techAI, "claude": .techAI, "anthropic": .techAI,
        "gemini": .techAI, "perplexity": .techAI, "huggingface": .techAI, "vercel": .techAI,
        "cloudflare": .techAI, "netlify": .techAI, "supabase": .techAI, "railway": .techAI,
        "heroku": .techAI, "aws": .techAI, "digitalocean": .techAI, "npm": .techAI,
        "npmjs": .techAI, "pypi": .techAI, "swift": .techAI, "developer": .techAI,
        "mdn": .techAI, "mozilla": .techAI, "replit": .techAI, "codepen": .techAI,
        "cursor": .techAI, "grok": .techAI, "deepseek": .techAI, "mistral": .techAI,
        "producthunt": .techAI,

        // Shopping & Finance
        "amazon": .shopping, "ebay": .shopping, "etsy": .shopping, "walmart": .shopping,
        "target": .shopping, "bestbuy": .shopping, "costco": .shopping, "ikea": .shopping,
        "homedepot": .shopping, "lowes": .shopping, "wayfair": .shopping, "nike": .shopping,
        "adidas": .shopping, "shopify": .shopping, "aliexpress": .shopping, "temu": .shopping,
        "newegg": .shopping, "bhphotovideo": .shopping, "paypal": .shopping, "stripe": .shopping,
        "venmo": .shopping, "chase": .shopping, "bankofamerica": .shopping, "wellsfargo": .shopping,
        "citi": .shopping, "capitalone": .shopping, "amex": .shopping, "americanexpress": .shopping,
        "fidelity": .shopping, "vanguard": .shopping, "schwab": .shopping, "robinhood": .shopping,
        "coinbase": .shopping, "airbnb": .shopping, "expedia": .shopping, "booking": .shopping,
        "uber": .shopping, "doordash": .shopping, "instacart": .shopping, "zillow": .shopping,

        // News, Reference & Reading
        "wikipedia": .news, "nytimes": .news, "bbc": .news, "cnn": .news,
        "espn": .news, "reuters": .news, "apnews": .news, "wsj": .news,
        "washingtonpost": .news, "theguardian": .news, "theverge": .news, "techcrunch": .news,
        "wired": .news, "arstechnica": .news, "macrumors": .news, "9to5mac": .news,
        "bloomberg": .news, "forbes": .news, "economist": .news, "theatlantic": .news,
        "newyorker": .news, "substack": .news, "medium": .news, "ycombinator": .news,
        "npr": .news, "foxnews": .news, "cnbc": .news, "axios": .news,
        "politico": .news, "vox": .news, "usatoday": .news, "nbcnews": .news,
        "abcnews": .news, "cbsnews": .news, "time": .news, "nature": .news,
        "arxiv": .news, "britannica": .news, "merriam-webster": .news,
    ]

    private static let twoPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.au", "net.au", "org.au",
        "co.jp", "ne.jp", "or.jp",
        "com.br", "co.nz", "co.in", "com.mx", "co.za", "co.kr",
    ]

    static func classify(url: URL, title: String = "", folder: String? = nil) -> BookmarkCategory {
        if let rawHost = url.host()?.lowercased(), !rawHost.isEmpty {
            var host = rawHost
            for prefix in ["www.", "m.", "mobile.", "web.", "en."] where host.hasPrefix(prefix) {
                host.removeFirst(prefix.count)
                break
            }
            let parts = host.split(separator: ".").map(String.init)
            if parts.count >= 2 {
                // Check leading subdomain first for well-known services (e.g. gemini.google.com, mail.google.com, music.apple.com)
                let sub = parts[0]
                if sub == "gemini" { return .techAI }
                if sub == "mail" || sub == "docs" || sub == "drive" || sub == "calendar" || sub == "meet" {
                    return .productivity
                }
                if sub == "music" || sub == "tv" || sub == "play" || sub == "podcasts" {
                    return .entertainment
                }
                if sub == "news" { return .news }
                if sub == "shop" || sub == "store" { return .shopping }
                if sub == "developer" || sub == "developers" || sub == "api" || sub == "ai" {
                    return .techAI
                }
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

            if let matched = domainMap[core] {
                return matched
            }
        }

        // Fall back to folder / title / URL keywords
        let haystack = "\(folder ?? "") \(title) \(url.host() ?? "") \(url.path)".lowercased()
        if containsAny(haystack, ["game", "video", "music", "movie", "stream", "tv", "watch", "play", "podcast", "anime", "film"]) {
            return .entertainment
        }
        if containsAny(haystack, ["ai", "dev", "code", "git", "cloud", "tech", "programming", "software", "api", "llm"]) {
            return .techAI
        }
        if containsAny(haystack, ["shop", "store", "buy", "bank", "finance", "invest", "deal", "cart", "travel", "hotel", "flight"]) {
            return .shopping
        }
        if containsAny(haystack, ["news", "wiki", "blog", "read", "article", "sport", "journal", "magazine", "paper", "research"]) {
            return .news
        }
        if containsAny(haystack, ["social", "chat", "forum", "community", "message", "friend", "feed"]) {
            return .social
        }
        if containsAny(haystack, ["work", "mail", "doc", "calendar", "note", "task", "office", "school", "study", "productivity"]) {
            return .productivity
        }

        return .general
    }

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}

// MARK: - Favicon Fetcher & White Monochrome Logo Extractor

@MainActor
@Observable
final class BookmarkFaviconStore {
    static let shared = BookmarkFaviconStore()

    private(set) var whiteIcons: [String: PlatformImage] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var failedHosts: Set<String> = []
    @ObservationIgnored private let cacheDir: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDir = caches.appendingPathComponent("BookmarkFaviconsWhite", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    func whiteIcon(for url: URL) -> PlatformImage? {
        guard let host = normalizedHost(for: url) else { return nil }
        if let cached = whiteIcons[host] { return cached }
        if !inFlight.contains(host), !failedHosts.contains(host) {
            inFlight.insert(host)
            Task { [weak self] in
                await self?.loadWhiteIcon(forHost: host, originalURL: url)
            }
        }
        return nil
    }

    private func normalizedHost(for url: URL) -> String? {
        guard let raw = url.host()?.lowercased(), !raw.isEmpty else { return nil }
        return raw
    }

    private func cacheFileURL(for host: String) -> URL {
        let safe = host.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }
        return cacheDir.appendingPathComponent(String(safe) + ".png")
    }

    private func loadWhiteIcon(forHost host: String, originalURL: URL) async {
        defer { inFlight.remove(host) }

        let fileURL = cacheFileURL(for: host)
        if let diskImage = await Task.detached(priority: .utility, operation: { () -> CGImage? in
            guard let data = try? Data(contentsOf: fileURL),
                  let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }).value {
            whiteIcons[host] = Self.platformImage(from: diskImage)
            return
        }

        let scheme = originalURL.scheme ?? "https"
        let candidates: [URL] = [
            URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=128"),
            URL(string: "\(scheme)://\(host)/apple-touch-icon.png"),
            URL(string: "\(scheme)://\(host)/favicon.ico"),
        ].compactMap { $0 }

        var extracted: CGImage?
        for candidate in candidates {
            var request = URLRequest(url: candidate)
            request.timeoutInterval = 6
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count >= 64 else { continue }

            let processed = await Task.detached(priority: .utility, operation: {
                Self.extractWhiteMonochromeLogo(from: data)
            }).value

            if let processed {
                extracted = processed
                break
            }
        }

        guard let extracted else {
            failedHosts.insert(host)
            return
        }

        Task.detached(priority: .utility) {
            Self.writePNG(extracted, to: fileURL)
        }
        whiteIcons[host] = Self.platformImage(from: extracted)
    }

    private static func platformImage(from cgImage: CGImage) -> PlatformImage {
        #if canImport(AppKit)
        let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
        img.isTemplate = true
        return img
        #elseif canImport(UIKit)
        return UIImage(cgImage: cgImage, scale: 2, orientation: .up).withRenderingMode(.alwaysTemplate)
        #endif
    }

    private nonisolated static func writePNG(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return
        }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    /// Converts a raw favicon image into a clean white monochrome alpha-masked logo.
    /// Returns `nil` if the favicon is blank or too noisy/photographic to form a clean glyph.
    private nonisolated static func extractWhiteMonochromeLogo(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let raw = CGImageSourceCreateImageAtIndex(source, 0, nil),
              raw.width >= 16, raw.height >= 16 else { return nil }

        let size = 64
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

        ctx.interpolationQuality = .high
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: size, height: size))

        // Analyze transparency vs solid-background favicon.
        let total = size * size
        var transparentCount = 0
        var opaqueCount = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[i + 3]
            if a < 30 {
                transparentCount += 1
            } else if a > 220 {
                opaqueCount += 1
            }
        }

        let transparentRatio = Double(transparentCount) / Double(total)
        var outAlpha = [UInt8](repeating: 0, count: total)

        if transparentRatio >= 0.12 && Double(opaqueCount) / Double(total) <= 0.88 {
            // Transparent-background logo: preserve exact alpha silhouette as pure white.
            for p in 0..<total {
                outAlpha[p] = pixels[p * 4 + 3]
            }
        } else {
            // Opaque/solid-background icon: sample border pixels to detect dominant background color.
            let sampleCoords: [(Int, Int)] = [
                (2, 2), (size - 3, 2), (2, size - 3), (size - 3, size - 3),
                (size / 2, 2), (size / 2, size - 3), (2, size / 2), (size - 3, size / 2),
                (8, 2), (size - 9, 2), (8, size - 3), (size - 9, size - 3),
            ]
            var sumR = 0.0, sumG = 0.0, sumB = 0.0, count = 0.0
            for (x, y) in sampleCoords {
                let idx = (y * size + x) * 4
                let a = Double(pixels[idx + 3])
                guard a > 200 else { continue }
                let scale = 255.0 / a
                sumR += min(255.0, Double(pixels[idx]) * scale)
                sumG += min(255.0, Double(pixels[idx + 1]) * scale)
                sumB += min(255.0, Double(pixels[idx + 2]) * scale)
                count += 1
            }
            guard count >= 4 else { return nil }
            let bgR = sumR / count
            let bgG = sumG / count
            let bgB = sumB / count

            let lowDist = 30.0
            let highDist = 86.0
            for p in 0..<total {
                let idx = p * 4
                let a = Double(pixels[idx + 3])
                if a < 20 {
                    outAlpha[p] = 0
                    continue
                }
                let invA = 255.0 / a
                let r = min(255.0, Double(pixels[idx]) * invA)
                let g = min(255.0, Double(pixels[idx + 1]) * invA)
                let b = min(255.0, Double(pixels[idx + 2]) * invA)
                let dr = r - bgR, dg = g - bgG, db = b - bgB
                let dist = (dr * dr + dg * dg + db * db).squareRoot()
                let t = max(0.0, min(1.0, (dist - lowDist) / (highDist - lowDist)))
                outAlpha[p] = UInt8((t * a).rounded())
            }
        }

        // Compute foreground coverage and tight bounding box to trim excess padding.
        var fgPixels = 0
        var minX = size, minY = size, maxX = 0, maxY = 0
        for y in 0..<size {
            for x in 0..<size {
                let a = outAlpha[y * size + x]
                if a > 40 {
                    fgPixels += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        let fgRatio = Double(fgPixels) / Double(total)
        guard fgRatio >= 0.025 && fgRatio <= 0.85, maxX > minX, maxY > minY else {
            return nil
        }

        // Write pure white premultiplied RGBA pixels.
        var outPixels = [UInt8](repeating: 0, count: size * bytesPerRow)
        for p in 0..<total {
            let a = outAlpha[p]
            let idx = p * 4
            outPixels[idx] = a
            outPixels[idx + 1] = a
            outPixels[idx + 2] = a
            outPixels[idx + 3] = a
        }

        guard let outCtx = CGContext(
            data: &outPixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let fullWhite = outCtx.makeImage() else { return nil }

        // Crop to bounding box (square aspect) with slight margin so all logos appear evenly sized.
        let cropW = maxX - minX + 1
        let cropH = maxY - minY + 1
        let side = max(cropW, cropH)
        let pad = max(2, side / 12)
        let paddedSide = side + pad * 2
        let cx = (minX + maxX) / 2
        let cy = (minY + maxY) / 2
        let cropRect = CGRect(
            x: max(0, cx - paddedSide / 2),
            y: max(0, cy - paddedSide / 2),
            width: min(size, paddedSide),
            height: min(size, paddedSide)
        ).intersection(CGRect(x: 0, y: 0, width: size, height: size))

        return fullWhite.cropping(to: cropRect) ?? fullWhite
    }
}

// MARK: - Circular Liquid Glass Bookmark Badge

struct CategoryBookmarkBadge: View {
    let url: URL
    let category: BookmarkCategory
    var diameter: CGFloat = 30

    private var store: BookmarkFaviconStore { BookmarkFaviconStore.shared }

    var body: some View {
        let iconSize = (diameter * 0.56).rounded()
        ZStack {
            Circle()
                .fill(category.badgeGradient)
                .overlay {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [.white.opacity(0.28), .clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                }
                .overlay {
                    Circle()
                        .strokeBorder(.white.opacity(0.34), lineWidth: 0.75)
                }
                .shadow(color: category.glowColor.opacity(0.32), radius: 5, y: 2)

            if let whiteLogo = store.whiteIcon(for: url) {
                Image(platformImage: whiteLogo)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .frame(width: iconSize, height: iconSize)
                    .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
            } else {
                Image(systemName: category.fallbackSymbol)
                    .font(.system(size: (diameter * 0.44).rounded(), weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}
