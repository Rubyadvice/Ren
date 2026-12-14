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
    private(set) var zoomPercent: Int
    private(set) var thumbnail: PlatformImage?
    private var navigation: Task<Void, Never>?
    @ObservationIgnored private var navigationObserver: Task<Void, Never>?
    private var homepageVisit: (requested: URL, landing: URL)?
    private let pageScripts: WKUserContentController
    private let crispTypeWorld = WKContentWorld.world(name: "Ren CrispType")
    private var crispType: CrispType
    private var scrollBoostEnabled: Bool
    private var trackerBlockingEnabled: Bool
    private var globalPrivacyControlEnabled: Bool
    private var attachedTrackerRules: WKContentRuleList?
    private var typographyUpdate: Task<Void, Never>?
    private var thumbnailUpdate: Task<Void, Never>?
    private var trackerRuleUpdate: Task<Void, Never>?
    var onThumbnailCapture: ((PlatformImage) -> Void)?

    init(
        crispType: CrispType = CrispType(),
        scrollBoostEnabled: Bool = true,
        trackerBlockingEnabled: Bool = true,
        globalPrivacyControlEnabled: Bool = true
    ) {
        self.crispType = crispType
        self.scrollBoostEnabled = scrollBoostEnabled
        self.trackerBlockingEnabled = trackerBlockingEnabled
        self.globalPrivacyControlEnabled = globalPrivacyControlEnabled
        var configuration = WebPage.Configuration()
        if #available(macOS 27.0, iOS 27.0, *) {
            configuration.defaultNavigationPreferences.isGlobalPrivacyControlEnabled = globalPrivacyControlEnabled
        }
        configuration.defaultNavigationPreferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP
        // Keep WebKit's platform identity and add Safari compatibility tokens.
        let hostVersion = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        zoomPercent = 110
        let safariVersion = Bundle(path: "/Applications/Safari.app")?
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "\(hostVersion.majorVersion).\(hostVersion.minorVersion)"
        configuration.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15"
        #else
        zoomPercent = 100
        configuration.applicationNameForUserAgent =
            "Version/\(hostVersion.majorVersion).\(hostVersion.minorVersion) Mobile/15E148 Safari/604.1"
        #endif
        pageScripts = configuration.userContentController
        if trackerBlockingEnabled, let prepared = WebPerformanceBoost.preparedTrackerRuleList {
            pageScripts.add(prepared)
            attachedTrackerRules = prepared
        }
        transition.globalPrivacyControlEnabled = globalPrivacyControlEnabled
        page = WebPage(configuration: configuration, navigationDecider: transition)
        transition.page = page
        transition.beforeNavigation = { [weak self] in
            await self?.ensureTrackerRulesAttached()
        }
        #if os(macOS)
        pageScripts.add(ModifiedLinkClicks(transition: transition), contentWorld: ModifiedLinkClicks.world,
                        name: ModifiedLinkClicks.name)
        #endif
        configurePageScripts()
        configureTrackerBlocking()
        navigationObserver = Task { [weak self, page] in
            while !Task.isCancelled {
                do {
                    for try await event in page.navigations {
                        guard let self, !Task.isCancelled else { return }
                        switch event {
                        case .startedProvisionalNavigation:
                            discardThumbnail()
                        case .committed: transition.navigationDidCommit()
                        case .finished:
                            transition.clear()
                            applyCrispType()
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
    }

    func setCrispType(_ settings: CrispType) {
        guard crispType != settings else { return }
        crispType = settings
        configurePageScripts()
        applyCrispType()
    }

    func setPerformanceSettings(scrollBoost: Bool, trackerBlocking: Bool, globalPrivacyControl: Bool) {
        if scrollBoostEnabled != scrollBoost {
            scrollBoostEnabled = scrollBoost
            configurePageScripts()
        }
        if trackerBlockingEnabled != trackerBlocking {
            trackerBlockingEnabled = trackerBlocking
            configureTrackerBlocking()
        }
        if globalPrivacyControlEnabled != globalPrivacyControl {
            globalPrivacyControlEnabled = globalPrivacyControl
            transition.globalPrivacyControlEnabled = globalPrivacyControl
        }
    }

    private func configurePageScripts() {
        pageScripts.removeAllUserScripts()
        #if os(macOS)
        pageScripts.addUserScript(ModifiedLinkClicks.script)
        #endif
        if scrollBoostEnabled {
            pageScripts.addUserScript(WebPerformanceBoost.asyncImageDecodeScript)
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

    private func configureTrackerBlocking() {
        trackerRuleUpdate?.cancel()
        trackerRuleUpdate = nil
        if !trackerBlockingEnabled {
            if let attachedTrackerRules {
                pageScripts.remove(attachedTrackerRules)
                self.attachedTrackerRules = nil
            }
            return
        }
        guard attachedTrackerRules == nil else { return }
        if let prepared = WebPerformanceBoost.preparedTrackerRuleList {
            pageScripts.add(prepared)
            attachedTrackerRules = prepared
            return
        }
        trackerRuleUpdate = Task { [weak self] in
            await self?.ensureTrackerRulesAttached()
        }
    }

    func ensureTrackerRulesAttached() async {
        guard trackerBlockingEnabled, attachedTrackerRules == nil else { return }
        if let prepared = WebPerformanceBoost.preparedTrackerRuleList {
            pageScripts.add(prepared)
            attachedTrackerRules = prepared
            return
        }
        guard let rules = await WebPerformanceBoost.trackerRuleList(),
              trackerBlockingEnabled, attachedTrackerRules == nil else { return }
        pageScripts.add(rules)
        attachedTrackerRules = rules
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

    @ObservationIgnored weak var owner: BrowserSession?
    @ObservationIgnored private var previewPending = false

    func discardThumbnail() {
        suspendThumbnail()
        previewPending = false
        thumbnail = nil
    }

    func suspendThumbnail() {
        thumbnailUpdate?.cancel()
        thumbnailUpdate = nil
    }

    func resumeThumbnail() {
        if previewPending { captureThumbnail(delayMilliseconds: 100) }
    }

    func captureThumbnail(delayMilliseconds: Int = 0) {
        suspendThumbnail()
        guard !isOnStartPage else {
            discardThumbnail()
            return
        }
        previewPending = true
        guard owner?.isScrolling != true else { return }
        let viewport = transition.viewport
        guard !viewport.isEmpty else { return }
        let representation = WebPage.ExportedContentConfiguration.image(
            region: .rect(viewport), snapshotWidth: min(180, viewport.width), afterScreenUpdates: false
        )
        let previous = owner?.previewTail
        thumbnailUpdate = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            if delayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            }
            guard let self, !Task.isCancelled, owner?.isScrolling != true,
                  !page.isLoading, !isOnStartPage, let sourceURL = page.url else { return }
            guard let data = try? await page.exported(as: representation), !Task.isCancelled else { return }
            let cgImage = await Task.detached(priority: .utility) {
                Self.downscaledThumbnail(from: data, maxPixelSize: 360)
            }.value
            guard !Task.isCancelled, !isOnStartPage, page.url == sourceURL else { return }
            if let cgImage {
                let image = PlatformImage.fromCGImage(cgImage)
                previewPending = false
                thumbnail = image
                onThumbnailCapture?(image)
            }
        }
        owner?.previewTail = thumbnailUpdate
    }

    private nonisolated static func downscaledThumbnail(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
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
        discardThumbnail()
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
        typographyUpdate?.cancel()
        typographyUpdate = nil
        trackerRuleUpdate?.cancel()
        trackerRuleUpdate = nil
        discardThumbnail()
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
    private(set) var isScrolling = false
    // Each export waits for the previous one, including cancelled exports still inside WebKit.
    @ObservationIgnored fileprivate var previewTail: Task<Void, Never>?
    @ObservationIgnored private var previewOrder: [UUID] = []
    #if os(macOS)
    @ObservationIgnored private let pressure = DispatchSource.makeMemoryPressureSource(
        eventMask: [.warning, .critical], queue: .main)
    #endif

    func setScrolling(_ moving: Bool) {
        guard moving != isScrolling else { return }
        isScrolling = moving
        if moving {
            for tab in tabs { tab.suspendThumbnail() }
        } else {
            active.resumeThumbnail()
        }
    }

    private var openedInitialPage = false
    private var cachedHomepage: (url: URL, image: PlatformImage)?

    var homepageThumbnail: PlatformImage? {
        guard let cachedHomepage, cachedHomepage.url == library.homepage else { return nil }
        return cachedHomepage.image
    }

    init(library: BrowserLibrary) {
        self.library = library
        if library.trackerBlockingEnabled {
            WebPerformanceBoost.prewarmTrackerRuleList()
        }
        let first = BrowserTab(
            crispType: library.crispType,
            scrollBoostEnabled: library.scrollBoostEnabled,
            trackerBlockingEnabled: library.trackerBlockingEnabled,
            globalPrivacyControlEnabled: library.globalPrivacyControlEnabled
        )
        active = first
        tabs = [first]
        wireTab(first)
        #if os(macOS)
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            cachedHomepage = nil
            previewOrder.removeAll()
            for tab in tabs { tab.discardThumbnail() }
        }
        pressure.resume()
        #endif
    }

    private func makeTab() -> BrowserTab {
        let tab = BrowserTab(
            crispType: library.crispType,
            scrollBoostEnabled: library.scrollBoostEnabled,
            trackerBlockingEnabled: library.trackerBlockingEnabled,
            globalPrivacyControlEnabled: library.globalPrivacyControlEnabled
        )
        wireTab(tab)
        return tab
    }

    private func wireTab(_ tab: BrowserTab) {
        tab.owner = self
        tab.transition.onOpenNewTab = { [weak self] url, activate in
            self?.openInNewTab(url, activate: activate)
        }
        tab.onThumbnailCapture = { [weak self, weak tab] image in
            guard let self, let tab else { return }
            previewOrder.removeAll { $0 == tab.id }
            previewOrder.append(tab.id)
            if previewOrder.count > 20 {
                let oldest = previewOrder.removeFirst()
                tabs.first { $0.id == oldest }?.discardThumbnail()
            }
            guard let homepage = library.homepage, tab.isShowingHomepage(homepage) else { return }
            cachedHomepage = (homepage, image)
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
        // On macOS a fresh page already displays StartPageView. Loading blank
        // HTML here can race a URL opened in the same run loop.
        #if !os(macOS)
        tab.showStartPage()
        #endif
    }

    func openInNewTab(_ url: URL, activate: Bool = true) {
        let tab = makeTab()
        tabs.append(tab)
        if activate { select(tab) }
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

    func updatePerformanceSettings() {
        if library.trackerBlockingEnabled {
            WebPerformanceBoost.prewarmTrackerRuleList()
        }
        for tab in tabs {
            tab.setPerformanceSettings(
                scrollBoost: library.scrollBoostEnabled,
                trackerBlocking: library.trackerBlockingEnabled,
                globalPrivacyControl: library.globalPrivacyControlEnabled
            )
        }
    }

    /// Keeps `tab` open in the tab bar and switches the view to a Start Page tab.
    func minimizeToTabBar(_ tab: BrowserTab) {
        guard !tab.isOnStartPage,
              tabs.contains(where: { $0 === tab }) else { return }
        tab.transition.clear()
        if let existingStart = tabs.first(where: { $0.isOnStartPage }) {
            active = existingStart
        } else {
            let startTab = makeTab()
            tabs.append(startTab)
            active = startTab
            #if !os(macOS)
            startTab.showStartPage()
            #endif
        }
    }

    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        previewOrder.removeAll { $0 == tab.id }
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
