import Foundation
import ImageIO
import Observation
import WebKit

@MainActor
@Observable
final class BrowserTab: Identifiable {
    let id = UUID()
    let page: WebPage
    let transition = PageTransition()
    private(set) var navigationError: String?
    private(set) var zoomPercent = 100
    private(set) var thumbnail: PlatformImage?
    private var navigation: Task<Void, Never>?
    @ObservationIgnored private var navigationObserver: Task<Void, Never>?
    private var zoomUpdate: Task<Void, Never>?
    private var homepageVisit: (requested: URL, landing: URL)?
    private let pageScripts: WKUserContentController
    private let zoomWorld = WKContentWorld.world(name: "Ren Page Zoom")
    private let crispTypeWorld = WKContentWorld.world(name: "Ren CrispType")
    private var crispType: CrispType
    private var typographyUpdate: Task<Void, Never>?
    private var thumbnailUpdate: Task<Void, Never>?

    init(crispType: CrispType = CrispType()) {
        self.crispType = crispType
        var configuration = WebPage.Configuration()
        // Keep WebKit's platform identity and add Safari compatibility tokens.
        let hostVersion = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        let safariVersion = Bundle(path: "/Applications/Safari.app")?
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "\(hostVersion.majorVersion).\(hostVersion.minorVersion)"
        configuration.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15"
        #else
        configuration.applicationNameForUserAgent =
            "Version/\(hostVersion.majorVersion).\(hostVersion.minorVersion) Mobile/15E148 Safari/604.1"
        #endif
        pageScripts = configuration.userContentController
        page = WebPage(configuration: configuration, navigationDecider: transition)
        transition.page = page
        configurePageScripts()
        navigationObserver = Task { [weak self, page] in
            while !Task.isCancelled {
                do {
                    for try await event in page.navigations {
                        guard let self, !Task.isCancelled else { return }
                        switch event {
                        case .committed: transition.navigationDidCommit()
                        case .finished:
                            transition.clear()
                            applyCrispType()
                            if zoomPercent != 100 { applyZoom() }
                            captureThumbnail(delayMilliseconds: 250)
                        default: break
                        }
                    }
                    return
                } catch WebPage.NavigationError.pageClosed {
                    return
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    transition.clear()
                    recordFailure(error)
                }
            }
        }
    }

    deinit { navigationObserver?.cancel() }

    var displayTitle: String {
        if !page.title.isEmpty { return page.title }
        return page.url?.host() ?? "Start Page"
    }

    var address: String {
        guard let url = page.url, url.scheme != "about" else { return "" }
        return url.absoluteString
    }

    var isOnStartPage: Bool {
        page.url == nil || page.url?.absoluteString == "about:blank"
    }

    func isShowingHomepage(_ homepage: URL?) -> Bool {
        guard let homepage, let current = page.url else { return false }
        if Self.pageLocation(current) == Self.pageLocation(homepage) { return true }
        guard let homepageVisit, homepageVisit.requested == homepage else { return false }
        return Self.pageLocation(current) == Self.pageLocation(homepageVisit.landing)
    }

    private static func pageLocation(_ url: URL) -> URLComponents? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        if components.percentEncodedPath.isEmpty { components.percentEncodedPath = "/" }
        if (components.scheme == "https" && components.port == 443)
            || (components.scheme == "http" && components.port == 80) {
            components.port = nil
        }
        return components
    }

    func setZoom(_ percent: Int) {
        let next = min(200, max(50, percent))
        guard next != zoomPercent else { return }
        zoomPercent = next
        configurePageScripts()
        applyZoom()
    }

    func setCrispType(_ settings: CrispType) {
        guard crispType != settings else { return }
        crispType = settings
        configurePageScripts()
        applyCrispType()
    }

    private func configurePageScripts() {
        pageScripts.removeAllUserScripts()
        if zoomPercent != 100 {
            pageScripts.addUserScript(WKUserScript(
                source: "((percent) => { \(Self.zoomScript) })(\(zoomPercent));",
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: zoomWorld
            ))
        }
        let css = crispType.stylesheet
        if !css.isEmpty, let literal = try? JSONEncoder().encode(css) {
            pageScripts.addUserScript(WKUserScript(
                source: "((css) => { \(CrispType.installScript) })(\(String(decoding: literal, as: UTF8.self)));",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: crispTypeWorld
            ))
        }
    }

    private func applyCrispType() {
        typographyUpdate?.cancel()
        guard !isOnStartPage else { return }
        let css = crispType.stylesheet
        typographyUpdate = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = try? await page.callJavaScript(CrispType.installScript, arguments: ["css": css],
                                               contentWorld: crispTypeWorld)
        }
    }

    func applyZoom() {
        zoomUpdate?.cancel()
        guard !isOnStartPage else { return }
        let percent = zoomPercent
        zoomUpdate = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = try? await page.callJavaScript(Self.zoomScript, arguments: ["percent": percent],
                                               contentWorld: zoomWorld)
        }
    }

    private static let zoomScript = """
        const root = document.documentElement;
        if (!root) return;
        const saved = globalThis.renPageZoom ??= new WeakMap();
        const previous = saved.get(root);
        if (percent === 100) {
            if (!previous) return;
            if (previous.inline) {
                root.style.setProperty("zoom", previous.inline, previous.priority);
            } else {
                root.style.removeProperty("zoom");
            }
            saved.delete(root);
            return;
        }
        if (!previous) {
            saved.set(root, {
                inline: root.style.getPropertyValue("zoom"),
                priority: root.style.getPropertyPriority("zoom"),
                base: parseFloat(getComputedStyle(root).zoom) || 1
            });
        }
        root.style.setProperty("zoom", String(saved.get(root).base * percent / 100), "important");
        """

    func captureThumbnail(delayMilliseconds: Int = 0) {
        thumbnailUpdate?.cancel()
        guard !isOnStartPage else {
            thumbnail = nil
            return
        }
        let viewport = transition.viewport
        guard !viewport.isEmpty else { return }
        let representation = WebPage.ExportedContentConfiguration.image(
            region: .rect(viewport), afterScreenUpdates: false
        )
        thumbnailUpdate = Task { [weak self] in
            if delayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            }
            guard let self, !Task.isCancelled, !isOnStartPage else { return }
            guard let data = try? await page.exported(as: representation), !Task.isCancelled else { return }
            let cgImage = await Task.detached(priority: .utility) {
                Self.downscaledThumbnail(from: data, maxPixelSize: 360)
            }.value
            guard !Task.isCancelled, !isOnStartPage else { return }
            if let cgImage {
                thumbnail = PlatformImage.fromCGImage(cgImage)
            }
        }
    }

    private nonisolated static func downscaledThumbnail(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func showStartPage() {
        guard let file = Bundle.main.url(forResource: "Start", withExtension: "html"),
              let html = try? String(contentsOf: file, encoding: .utf8) else {
            navigationError = "The browser’s start page could not be opened."
            return
        }
        thumbnailUpdate?.cancel()
        thumbnail = nil
        runNavigation(holdStartPage: false) { page.load(html: html) }
    }

    func visit(_ url: URL) {
        runNavigation { page.load(url) }
    }

    func visitHomepage(_ url: URL) {
        runNavigation(onCommit: { [weak self] in
            guard let self, let landing = page.url else { return }
            homepageVisit = (requested: url, landing: landing)
        }) { page.load(url) }
    }

    func move(_ offset: Int) {
        guard let item = page.backForwardList[offset] else { return }
        runNavigation { page.load(item) }
    }

    func reloadOrStop() {
        if page.isLoading {
            navigation?.cancel()
            page.stopLoading()
            transition.clear()
        } else {
            runNavigation { page.reload() }
        }
    }

    func close() {
        navigation?.cancel()
        navigation = nil
        zoomUpdate?.cancel()
        zoomUpdate = nil
        typographyUpdate?.cancel()
        typographyUpdate = nil
        thumbnailUpdate?.cancel()
        thumbnailUpdate = nil
        transition.clear()
        page.stopLoading()
    }

    func dismissError() {
        navigationError = nil
    }

    func recordFailure(_ error: Error) {
        if case WebPage.NavigationError.failedProvisionalNavigation(let cause) = error {
            recordFailure(cause)
            return
        }
        let failure = error as NSError
        guard !Task.isCancelled, !(error is CancellationError),
              failure.domain != NSURLErrorDomain || failure.code != NSURLErrorCancelled else { return }
        navigationError = error.localizedDescription
    }

    private func runNavigation<Events: AsyncSequence>(
        holdStartPage: Bool = true, onCommit: (() -> Void)? = nil, _ start: () -> Events
    ) where Events.Element == WebPage.NavigationEvent {
        navigation?.cancel()
        navigationError = nil
        if holdStartPage && isOnStartPage { transition.holdStartPage() }
        let events = start()
        navigation = Task { [weak self] in
            do {
                for try await event in events where !Task.isCancelled {
                    if event == .committed { onCommit?() }
                }
            } catch {
                self?.recordFailure(error)
            }
        }
    }
}

@MainActor
@Observable
final class BrowserSession {
    let library: BrowserLibrary
    private(set) var active: BrowserTab
    private(set) var tabs: [BrowserTab]
    private var openedInitialPage = false

    init(library: BrowserLibrary) {
        self.library = library
        let first = BrowserTab(crispType: library.crispType)
        active = first
        tabs = [first]
        wireTab(first)
    }

    private func makeTab() -> BrowserTab {
        let tab = BrowserTab(crispType: library.crispType)
        wireTab(tab)
        return tab
    }

    private func wireTab(_ tab: BrowserTab) {
        tab.transition.onOpenNewTab = { [weak self] url in
            self?.openInNewTab(url)
        }
    }

    func openInitialPage() {
        guard !openedInitialPage else { return }
        openedInitialPage = true
        goHome()
    }

    func goHome() {
        if let homepage = library.homepage {
            active.visitHomepage(homepage)
        } else {
            active.showStartPage()
        }
    }

    func newTab() {
        let tab = makeTab()
        tabs.append(tab)
        active = tab
        tab.showStartPage()
    }

    func openInNewTab(_ url: URL) {
        let tab = makeTab()
        tabs.append(tab)
        active = tab
        tab.visit(url)
    }

    func select(_ tab: BrowserTab) {
        if active !== tab, active.thumbnail == nil { active.captureThumbnail() }
        active = tab
    }

    func cycleTab(forward: Bool) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === active }) else { return }
        let offset = forward ? 1 : tabs.count - 1
        select(tabs[(index + offset) % tabs.count])
    }

    func swipeTabs(by offset: Int) {
        guard let index = tabs.firstIndex(where: { $0 === active }) else { return }
        select(tabs[min(max(index + offset, 0), tabs.count - 1)])
    }

    func updateCrispType() {
        for tab in tabs { tab.setCrispType(library.crispType) }
    }

    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.close()
        if tabs.count == 1 {
            newTab()
        } else if active === tab {
            active = tabs[index > 0 ? index - 1 : 1]
        }
        tabs.remove(at: index)
    }

    static func destination(for input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let url = URL(string: text),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           url.host() != nil {
            return url
        }

        if !text.contains(where: \.isWhitespace),
           let url = URL(string: "https://" + text),
           let host = url.host(),
           host.contains(".") || host.contains(":") || host.lowercased() == "localhost",
           url.user == nil {
            let lowerHost = host.lowercased()
            let isLoopback = lowerHost == "localhost"
                || lowerHost == "127.0.0.1"
                || lowerHost == "::1"
                || lowerHost == "[::1]"
            if isLoopback, let httpURL = URL(string: "http://" + text) {
                return httpURL
            }
            return url
        }

        var search = URLComponents()
        search.scheme = "https"
        search.host = "www.google.com"
        search.path = "/search"
        search.queryItems = [.init(name: "q", value: text), .init(name: "gl", value: "ca")]
        return search.url
    }
}
