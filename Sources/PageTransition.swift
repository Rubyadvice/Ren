import CoreGraphics
import Foundation
import ImageIO
import Observation
import WebKit

@MainActor
@Observable
final class PageTransition: WebPage.NavigationDeciding {
    enum Cover {
        case startPage
        case webpage(PlatformImage)
    }

    private(set) var cover: Cover?
    private(set) var awaitingPresentation = false
    var viewport: CGRect = .zero
    weak var page: WebPage?
    var onOpenNewTab: ((URL, Bool) -> Void)?
    var onOpenSplitTab: ((URL) -> Void)?
    var onDownload: ((URL, String?) -> Void)?
    var beforeNavigation: (() async -> Void)?
    var globalPrivacyControlEnabled = true
    private var preparation = UUID()
    private var commitTimeout: Task<Void, Never>?
    private var reveal: Task<Void, Never>?
    private var coverCapture: Task<Void, Never>?

    func holdStartPage() {
        if cover == nil {
            cover = .startPage
            awaitingPresentation = true
            scheduleCommitTimeout()
        }
    }

    func decidePolicy(for action: WebPage.NavigationAction,
                      preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        if #available(macOS 27.0, iOS 27.0, *) {
            preferences.isGlobalPrivacyControlEnabled = globalPrivacyControlEnabled
        }
        preferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP
        #if os(iOS)
        if action.target?.isMainFrame == true,
           let host = action.request.url?.host()?.lowercased(),
           ["youtube.com", "youtu.be", "instagram.com"].contains(where: {
               host == $0 || host.hasSuffix("." + $0)
           }) {
            preferences.preferredContentMode = .mobile
        }
        #endif

        if action.shouldPerformDownload,
           let destination = action.request.url,
           ["http", "https"].contains(destination.scheme?.lowercased() ?? "") {
            clear()
            onDownload?(destination, nil)
            return .cancel
        }

        #if os(macOS)
        // YouTube's phone site sends account actions to Google's basic account
        // page, which can't switch accounts. Always use desktop YouTube on the Mac.
        if (action.request.httpMethod ?? "GET").uppercased() == "GET",
           let destination = action.request.url,
           let desktop = Self.desktopYouTubeURL(for: destination) {
            if action.target == nil {
                onOpenNewTab?(desktop, true)
            } else if action.target?.isMainFrame == true, let page {
                // Start the desktop load after this navigation is cancelled.
                Task { @MainActor in _ = page.load(desktop) }
            } else {
                return .allow
            }
            return .cancel
        }
        #endif

        if action.target == nil, !action.shouldPerformDownload,
           let destination = action.request.url,
           ["http", "https"].contains(destination.scheme?.lowercased() ?? "") {
            onOpenNewTab?(destination, true)
            return .cancel
        }

        if let scheme = action.request.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            await beforeNavigation?()
        }

        guard let page, action.target?.isMainFrame == true, !action.shouldPerformDownload,
              let destination = action.request.url,
              ["http", "https", "about"].contains(destination.scheme?.lowercased() ?? ""),
              page.fullscreenState == .notInFullscreen else { return .allow }

        if let current = action.source.request.url ?? page.url,
           current.absoluteString.split(separator: "#", maxSplits: 1).first
            == destination.absoluteString.split(separator: "#", maxSplits: 1).first,
           current.fragment != nil || destination.fragment != nil {
            return .allow
        }

        reveal?.cancel()
        guard cover == nil else { return .allow }
        if page.url == nil || page.url?.absoluteString == "about:blank" {
            if destination.absoluteString != "about:blank" {
                holdStartPage()
            }
            return .allow
        }
        guard !viewport.isEmpty else { return .allow }

        awaitingPresentation = true
        scheduleCommitTimeout()
        captureOutgoingPage(page)
        return .allow
    }

    /// Covers a slow navigation with a picture of the page being left. This never holds up the
    /// request: it runs after the navigation is allowed, and a page that commits quickly skips
    /// it, because WebKit keeps the old page on screen until the new one has something to paint.
    private func captureOutgoingPage(_ page: WebPage) {
        let capture = UUID()
        preparation = capture
        let representation = WebPage.ExportedContentConfiguration.image(
            region: .rect(viewport), afterScreenUpdates: false
        )
        coverCapture?.cancel()
        coverCapture = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, self?.preparation == capture,
                  let data = try? await page.exported(as: representation) else { return }
            let decoded = await Task.detached(priority: .userInitiated) { Self.decodedImage(from: data) }.value
            guard let self, !Task.isCancelled, preparation == capture, !viewport.isEmpty, let decoded else { return }
            cover = .webpage(PlatformImage.fromCGImage(decoded))
            scheduleCommitTimeout()
        }
    }

    private nonisolated static func decodedImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        let httpResponse = response.response as? HTTPURLResponse
        let disposition = httpResponse?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        let isAttachment = disposition.contains("attachment")
        let shouldDownload = !response.canShowMimeType || isAttachment

        if shouldDownload,
           let url = response.response.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            clear()
            onDownload?(url, response.response.suggestedFilename)
            return .cancel
        }
        return .allow
    }

    func navigationDidCommit() {
        commitTimeout?.cancel()
        commitTimeout = nil
        reveal?.cancel()
        // A picture of the old page that isn't up yet would only hide the new one.
        coverCapture?.cancel()
        coverCapture = nil
        preparation = UUID()
        guard awaitingPresentation else { return }
        // Feeds and SPAs (like X.com) can paginate or keep streaming media indefinitely.
        // Once the document commits, limit how long the previous page/Start Page can cover it.
        commitTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.clear()
        }
        reveal = Task { [weak self] in
            let clock = ContinuousClock()
            var firstPaint: ContinuousClock.Instant?
            while !Task.isCancelled {
                guard let page = self?.page else { return }
                if !page.isLoading {
                    self?.clear()
                    return
                }
                let state = try? await page.callJavaScript(Self.presentationState, contentWorld: .defaultClient)
                guard !Task.isCancelled else { return }
                switch (state as? NSNumber)?.intValue ?? 0 {
                case 2:
                    self?.clear()
                    return
                case 1:
                    // Painted, but images in view are still arriving. Give them a moment, no more.
                    let painted = firstPaint ?? clock.now
                    firstPaint = painted
                    if clock.now - painted > .milliseconds(300) {
                        self?.clear()
                        return
                    }
                default: break
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    /// `m.youtube.com/...` as the same page on `www.youtube.com`, without the
    /// phone-site query flags; nil for any other address.
    static func desktopYouTubeURL(for url: URL) -> URL? {
        guard url.host()?.lowercased() == "m.youtube.com",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.host = "www.youtube.com"
        let items = parts.queryItems?.filter { !["ra", "app"].contains($0.name.lowercased()) }
        parts.queryItems = (items?.isEmpty ?? true) ? nil : items
        return parts.url
    }

    func clear() {
        commitTimeout?.cancel()
        commitTimeout = nil
        reveal?.cancel()
        reveal = nil
        coverCapture?.cancel()
        coverCapture = nil
        preparation = UUID()
        cover = nil
        awaitingPresentation = false
    }

    private func scheduleCommitTimeout() {
        commitTimeout?.cancel()
        commitTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled else { return }
            if self.page?.isLoading != true {
                self.clear()
                return
            }
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            self.clear()
        }
    }

    // 0: nothing painted yet. 1: painted. 2: painted, parsed, and images in view have loaded.
    // DOMContentLoaded waits for parser-blocking scripts and their stylesheets.
    // Only count images in view, since offscreen media may intentionally load later.
    private static let presentationState = """
        if (!document.body || !performance.getEntriesByName('first-contentful-paint').length) return 0;
        const timing = performance.getEntriesByType('navigation')[0];
        if (document.readyState !== 'complete' && !timing?.domContentLoadedEventEnd) return 1;
        // Keep exact coverage on small pages. Sample the visible surface on long feeds.
        let candidates = document.images;
        if (candidates.length > 512) {
            candidates = new Set();
            for (let y = 0.5; y < 6; y++) {
                for (let x = 0.5; x < 5; x++) {
                    for (const node of document.elementsFromPoint(x * innerWidth / 5, y * innerHeight / 6).slice(0, 8)) {
                        if (node instanceof HTMLImageElement) candidates.add(node);
                    }
                }
            }
            if (!candidates.size) return document.readyState === 'complete' ? 2 : 1;
        }
        let visible = 0, loaded = 0;
        const width = innerWidth, height = innerHeight;
        for (const image of candidates) {
            const rect = image.getBoundingClientRect();
            if (rect.width <= 0 || rect.height <= 0 || rect.bottom <= 0 ||
                rect.right <= 0 || rect.top >= height || rect.left >= width) continue;
            visible++;
            if (image.complete) loaded++;
        }
        return !visible || loaded / visible > 0.90 ? 2 : 1;
        """
}
