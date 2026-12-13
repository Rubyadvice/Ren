import CoreGraphics
import Foundation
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
    var viewport: CGRect = .zero
    weak var page: WebPage?
    var onOpenNewTab: ((URL) -> Void)?
    private var preparation = UUID()
    private var commitTimeout: Task<Void, Never>?
    private var reveal: Task<Void, Never>?

    func holdStartPage() {
        if cover == nil {
            cover = .startPage
            scheduleCommitTimeout()
        }
    }

    func decidePolicy(for action: WebPage.NavigationAction,
                      preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        if action.target == nil, !action.shouldPerformDownload,
           let destination = action.request.url,
           ["http", "https"].contains(destination.scheme?.lowercased() ?? "") {
            onOpenNewTab?(destination)
            return .cancel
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
                cover = .startPage
                scheduleCommitTimeout()
            }
            return .allow
        }
        guard !viewport.isEmpty else { return .allow }

        let capture = UUID()
        preparation = capture
        let representation = WebPage.ExportedContentConfiguration.image(
            region: .rect(viewport), afterScreenUpdates: false
        )
        if let data = try? await page.exported(as: representation), let image = PlatformImage.fromData(data),
           preparation == capture, !viewport.isEmpty {
            cover = .webpage(image)
            scheduleCommitTimeout()
        }
        return .allow
    }

    func navigationDidCommit() {
        commitTimeout?.cancel()
        commitTimeout = nil
        reveal?.cancel()
        guard cover != nil else { return }
        reveal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.25))
            while !Task.isCancelled {
                guard let page = self?.page else { return }
                if !page.isLoading {
                    self?.clear()
                    return
                }
                let ready = try? await page.callJavaScript(Self.essentialsAreReady, contentWorld: .defaultClient)
                guard !Task.isCancelled else { return }
                if ready as? Bool == true || (ready == nil && page.estimatedProgress > 0.90) {
                    self?.clear()
                    return
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    func clear() {
        commitTimeout?.cancel()
        commitTimeout = nil
        reveal?.cancel()
        reveal = nil
        preparation = UUID()
        cover = nil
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

    // DOMContentLoaded waits for parser-blocking scripts and their stylesheets.
    // Only count images in view, since offscreen media may intentionally load later.
    private static let essentialsAreReady = """
        const timing = performance.getEntriesByType('navigation')[0];
        if (!document.body || (document.readyState !== 'complete' && !timing?.domContentLoadedEventEnd)) return false;
        const images = Array.from(document.images).filter(image => {
            const rect = image.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0 && rect.bottom > 0 &&
                rect.right > 0 && rect.top < innerHeight && rect.left < innerWidth;
        });
        return !images.length || images.filter(image => image.complete).length / images.length > 0.90;
        """
}
