import Foundation
import ImageIO
import Observation
import WebKit
import OSLog

@MainActor
@Observable
final class BrowserTab: Identifiable {
    let id = UUID()
    let page: WebPage
    let transition = PageTransition()
    let shieldTelemetry = TabShieldTelemetry()
    private(set) var navigationError: String?
    private(set) var zoomPercent: Int
    private(set) var isReaderMode = false
    private(set) var thumbnail: PlatformImage?
    @ObservationIgnored private var navigation: Task<Void, Never>?
    @ObservationIgnored private var navigationID = UUID()
    @ObservationIgnored private var navigationObserver: Task<Void, Never>?
    private var homepageVisit: (requested: URL, landing: URL)?
    private let pageScripts: WKUserContentController
    /// This tab's script controller. Its WKWebView shares the same instance,
    /// which lets view code find the right web view when several tabs are loaded.
    var contentController: WKUserContentController { pageScripts }
    #if os(iOS)
    // Keep viewport state with its web view when switching between loaded tabs.
    var hasRoomForFloatingToolbar = false
    var webZoomScale: CGFloat = 1
    var resetZoomTrigger = 0
    #endif
    private let crispTypeWorld = WKContentWorld.world(name: "Ren CrispType")
    private var crispType: CrispType
    private var scrollBoostEnabled: Bool
    private var turboModeEnabled: Bool
    private var trackerBlockingEnabled: Bool
    private var popupBlockingEnabled: Bool
    private var autoDismissBannersEnabled: Bool
    private var shadowShieldEnabled: Bool
    private var globalPrivacyControlEnabled: Bool
    private var attachedTrackerRules: WKContentRuleList?
    private var attachedPopupRules: WKContentRuleList?
    private var attachedShieldRules: WKContentRuleList?
    private var typographyUpdate: Task<Void, Never>?
    private var thumbnailUpdate: Task<Void, Never>?
    private var trackerRuleUpdate: Task<Void, Never>?
    var onThumbnailCapture: ((PlatformImage) -> Void)?

    init(
        crispType: CrispType = CrispType(),
        scrollBoostEnabled: Bool = true,
        turboModeEnabled: Bool = true,
        trackerBlockingEnabled: Bool = true,
        popupBlockingEnabled: Bool = true,
        autoDismissBannersEnabled: Bool = true,
        shadowShieldEnabled: Bool = true,
        globalPrivacyControlEnabled: Bool = true
    ) {
        self.crispType = crispType
        self.scrollBoostEnabled = scrollBoostEnabled
        self.turboModeEnabled = turboModeEnabled
        self.trackerBlockingEnabled = trackerBlockingEnabled
        self.popupBlockingEnabled = popupBlockingEnabled
        self.autoDismissBannersEnabled = autoDismissBannersEnabled
        self.shadowShieldEnabled = shadowShieldEnabled
        self.globalPrivacyControlEnabled = globalPrivacyControlEnabled
        var configuration = WebPage.Configuration()
        if #available(macOS 27.0, iOS 27.0, *) {
            configuration.defaultNavigationPreferences.isGlobalPrivacyControlEnabled = globalPrivacyControlEnabled
        }
        configuration.defaultNavigationPreferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP
        #if os(macOS)
        // Keep WebKit's platform identity and add Safari compatibility tokens.
        zoomPercent = 110
        configuration.applicationNameForUserAgent = Self.safariUserAgentSuffix
        #else
        zoomPercent = 100
        configuration.mediaPlaybackBehavior = .allowsInlinePlayback
        #endif
        pageScripts = configuration.userContentController
        if trackerBlockingEnabled, let prepared = WebPerformanceBoost.preparedTrackerRuleList {
            pageScripts.add(prepared)
            attachedTrackerRules = prepared
        }
        if popupBlockingEnabled, let prepared = WebPerformanceBoost.preparedPopupRuleList {
            pageScripts.add(prepared)
            attachedPopupRules = prepared
        }
        if ShieldEngine.shared.enabled, let shieldRules = ShieldEngine.shared.activeRuleList {
            pageScripts.add(shieldRules)
            attachedShieldRules = shieldRules
        }
        transition.globalPrivacyControlEnabled = globalPrivacyControlEnabled
        page = WebPage(configuration: configuration, navigationDecider: transition)
        transition.page = page
        transition.beforeNavigation = { [weak self] in
            await self?.ensureTrackerRulesAttached()
        }
        pageScripts.add(ModifiedLinkClicks(transition: transition), contentWorld: ModifiedLinkClicks.world,
                        name: ModifiedLinkClicks.name)
        pageScripts.add(TabShieldMessageHandler(telemetry: shieldTelemetry, engine: ShieldEngine.shared, page: page),
                        contentWorld: ShieldEngine.world, name: ShieldEngine.telemetryMessageName)
        pageScripts.add(SponsorBlockMessageHandler(page: page),
                        contentWorld: SponsorBlock.world, name: SponsorBlock.messageName)
        pageScripts.add(RenBirdPerchTrackHandler(),
                        contentWorld: RenBirdWebPerches.world, name: RenBirdWebPerches.trackMessageName)
        if ScrollProbe.isEnabled {
            pageScripts.add(ScrollProbeHandler(), contentWorld: ScrollProbe.world, name: ScrollProbe.messageName)
        }
        configurePageScripts()
        configureTrackerBlocking()
        navigationObserver = Task { [weak self, page] in
            while !Task.isCancelled {
                do {
                    for try await event in page.navigations {
                        guard let self, !Task.isCancelled else { return }
                        switch event {
                        case .startedProvisionalNavigation:
                            isReaderMode = false
                            shieldTelemetry.reset()
                            discardThumbnail()
                        case .committed:
                            transition.navigationDidCommit()
                            applyShieldCosmeticCSS()
                            applyAdaptiveDarkMode(active: owner?.effectiveAdaptiveDarkMode ?? false)
                        case .finished:
                            transition.clear()
                            applyCrispType()
                            applyShieldCosmeticCSS()
                            applyAdaptiveDarkMode(active: owner?.effectiveAdaptiveDarkMode ?? false)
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

    /// A tab with the user's saved settings.
    convenience init(library: BrowserLibrary) {
        self.init(
            crispType: library.crispType,
            scrollBoostEnabled: library.scrollBoostEnabled,
            turboModeEnabled: library.turboModeEnabled,
            trackerBlockingEnabled: library.trackerBlockingEnabled,
            popupBlockingEnabled: library.popupBlockingEnabled,
            autoDismissBannersEnabled: library.autoDismissBannersEnabled,
            shadowShieldEnabled: library.shadowShieldEnabled,
            globalPrivacyControlEnabled: library.globalPrivacyControlEnabled
        )
    }

    #if os(macOS)
    static var safariUserAgentSuffix: String {
        let hostVersion = ProcessInfo.processInfo.operatingSystemVersion
        let safariVersion = Bundle(path: "/Applications/Safari.app")?
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "\(hostVersion.majorVersion).\(hostVersion.minorVersion)"
        return "Version/\(safariVersion) Safari/605.1.15"
    }
    #endif

    var displayTitle: String {
        if !page.title.isEmpty { return page.title }
        return siteName ?? page.url?.host() ?? "Start Page"
    }

    /// Clean human-readable website name derived from the current URL (e.g. `https://www.google.com` -> `"Google"`).
    var siteName: String? {
        guard let url = page.url, url.scheme != "about", let rawHost = url.host(), !rawHost.isEmpty else {
            return nil
        }
        return Self.friendlySiteName(forHost: rawHost)
    }

    private static let knownSiteNames: [String: String] = [
        "google": "Google",
        "youtube": "YouTube",
        "x": "X",
        "twitter": "X",
        "github": "GitHub",
        "apple": "Apple",
        "icloud": "iCloud",
        "amazon": "Amazon",
        "instagram": "Instagram",
        "facebook": "Facebook",
        "tiktok": "TikTok",
        "reddit": "Reddit",
        "wikipedia": "Wikipedia",
        "linkedin": "LinkedIn",
        "whatsapp": "WhatsApp",
        "chatgpt": "ChatGPT",
        "openai": "OpenAI",
        "stackoverflow": "Stack Overflow",
        "netflix": "Netflix",
        "spotify": "Spotify",
        "ebay": "eBay",
        "paypal": "PayPal",
        "imdb": "IMDb",
        "bbc": "BBC",
        "cnn": "CNN",
        "espn": "ESPN",
        "nytimes": "NYTimes",
        "twitch": "Twitch",
        "discord": "Discord",
        "rumble": "Rumble",
        "gemini": "Gemini",
    ]

    private static let twoPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.au", "net.au", "org.au",
        "co.jp", "ne.jp", "or.jp",
        "com.br", "co.nz", "co.in", "com.mx", "co.za", "co.kr",
    ]

    private static func friendlySiteName(forHost rawHost: String) -> String {
        var host = rawHost.lowercased()
        for prefix in ["www.", "m.", "mobile.", "web.", "en."] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
            break
        }
        let parts = host.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return rawHost }

        let core: String
        if parts.count == 1 {
            core = parts[0]
        } else if parts.count >= 3 && twoPartSuffixes.contains("\(parts[parts.count - 2]).\(parts[parts.count - 1])") {
            core = parts[parts.count - 3]
        } else if parts.count >= 3 && parts[0] == "gemini" && parts[1] == "google" {
            core = "gemini"
        } else {
            core = parts[parts.count - 2]
        }

        if let branded = knownSiteNames[core] {
            return branded
        }
        return core.prefix(1).uppercased() + core.dropFirst()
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

    func setPerformanceSettings(
        scrollBoost: Bool,
        turboMode: Bool,
        trackerBlocking: Bool,
        popupBlocking: Bool,
        autoDismissBanners: Bool,
        shadowShield: Bool,
        globalPrivacyControl: Bool
    ) {
        var scriptsChanged = false
        if scrollBoostEnabled != scrollBoost {
            scrollBoostEnabled = scrollBoost
            scriptsChanged = true
        }
        if turboModeEnabled != turboMode {
            turboModeEnabled = turboMode
            scriptsChanged = true
            // Re-run Adaptive Dark Mode so the open page switches between the Turbo and classic paths.
            applyAdaptiveDarkMode(active: owner?.effectiveAdaptiveDarkMode ?? false)
        }
        if popupBlockingEnabled != popupBlocking {
            popupBlockingEnabled = popupBlocking
            scriptsChanged = true
            configureTrackerBlocking()
        }
        if autoDismissBannersEnabled != autoDismissBanners {
            autoDismissBannersEnabled = autoDismissBanners
            scriptsChanged = true
        }
        if shadowShieldEnabled != shadowShield {
            shadowShieldEnabled = shadowShield
            scriptsChanged = true
        }
        if scriptsChanged {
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
        pageScripts.addUserScript(ModifiedLinkClicks.script)
        if ScrollProbe.isEnabled {
            pageScripts.addUserScript(ScrollProbe.userScript)
        }
        if scrollBoostEnabled {
            pageScripts.addUserScript(WebPerformanceBoost.asyncImageDecodeScript)
        }
        if turboModeEnabled {
            pageScripts.addUserScript(TurboMode.userScript)
            pageScripts.addUserScript(TurboMode.youTubePreloadScript)
        }
        if popupBlockingEnabled {
            pageScripts.addUserScript(WebPerformanceBoost.popupDismissScript)
        }
        if autoDismissBannersEnabled {
            pageScripts.addUserScript(WebPerformanceBoost.bannerDismissScript)
        }
        if shadowShieldEnabled {
            pageScripts.addUserScript(ShadowShield.userScript)
        }
        if ShieldEngine.shared.enabled {
            pageScripts.addUserScript(ShieldEngine.telemetryUserScript)
        }
        if ShieldEngine.shared.sponsorBlockEnabled {
            pageScripts.addUserScript(SponsorBlock.userScript)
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
        if !trackerBlockingEnabled, let attachedTrackerRules {
            pageScripts.remove(attachedTrackerRules)
            self.attachedTrackerRules = nil
        }
        if !popupBlockingEnabled, let attachedPopupRules {
            pageScripts.remove(attachedPopupRules)
            self.attachedPopupRules = nil
        }
        if trackerBlockingEnabled && attachedTrackerRules == nil,
           let prepared = WebPerformanceBoost.preparedTrackerRuleList {
            pageScripts.add(prepared)
            attachedTrackerRules = prepared
        }
        if popupBlockingEnabled && attachedPopupRules == nil,
           let prepared = WebPerformanceBoost.preparedPopupRuleList {
            pageScripts.add(prepared)
            attachedPopupRules = prepared
        }
        guard (trackerBlockingEnabled && attachedTrackerRules == nil)
            || (popupBlockingEnabled && attachedPopupRules == nil) else { return }
        trackerRuleUpdate = Task { [weak self] in
            await self?.ensureTrackerRulesAttached()
        }
    }

    func ensureTrackerRulesAttached() async {
        if trackerBlockingEnabled && attachedTrackerRules == nil {
            if let prepared = WebPerformanceBoost.preparedTrackerRuleList {
                pageScripts.add(prepared)
                attachedTrackerRules = prepared
            } else if let rules = await WebPerformanceBoost.trackerRuleList(),
                      trackerBlockingEnabled, attachedTrackerRules == nil {
                pageScripts.add(rules)
                attachedTrackerRules = rules
            }
        }
        if popupBlockingEnabled && attachedPopupRules == nil {
            if let prepared = WebPerformanceBoost.preparedPopupRuleList {
                pageScripts.add(prepared)
                attachedPopupRules = prepared
            } else if let rules = await WebPerformanceBoost.popupRuleList(),
                      popupBlockingEnabled, attachedPopupRules == nil {
                pageScripts.add(rules)
                attachedPopupRules = rules
            }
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

    func syncShieldRules() {
        if let attachedShieldRules {
            pageScripts.remove(attachedShieldRules)
            self.attachedShieldRules = nil
        }
        if ShieldEngine.shared.enabled, let latest = ShieldEngine.shared.activeRuleList {
            pageScripts.add(latest)
            attachedShieldRules = latest
        }
        configurePageScripts()
        applyShieldCosmeticCSS()
    }

    func applyShieldCosmeticCSS() {
        guard !isOnStartPage else { return }
        let css = ShieldEngine.shared.cosmeticStylesheet(forHost: page.url?.host())
        Task { [weak self] in
            guard let self else { return }
            _ = try? await page.callJavaScript(
                ShieldEngine.injectCosmeticCSSScript,
                arguments: ["css": css],
                contentWorld: ShieldEngine.world
            )
        }
    }

    func applyAdaptiveDarkMode(active: Bool) {
        guard !isOnStartPage else { return }
        Task { [weak self] in
            guard let self else { return }
            _ = try? await page.callJavaScript(
                AdaptiveDarkMode.applyScript,
                arguments: ["active": active, "turbo": turboModeEnabled],
                contentWorld: AdaptiveDarkMode.world
            )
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

    /// Called when scrolling settles. Waits for a full second of quiet: flick-and-pause scrolling
    /// otherwise starts a WebKit snapshot just as the next flick begins, and an export already
    /// inside WebKit can't be cancelled. A new scroll cancels the wait.
    func resumeThumbnail() {
        if previewPending { captureThumbnail(delayMilliseconds: 1000) }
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
            let exportSignpost = ScrollProbe.signposter.beginInterval("PreviewExport")
            let exported = try? await page.exported(as: representation)
            ScrollProbe.signposter.endInterval("PreviewExport", exportSignpost)
            guard let data = exported, !Task.isCancelled else { return }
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
        isReaderMode = false
        discardThumbnail()
        runNavigation(holdStartPage: false) { page.load(html: html) }
    }

    func toggleReaderMode() {
        guard !isOnStartPage else { return }
        Task { [weak self] in
            guard let self else { return }
            if let active = try? await page.callJavaScript(ReaderMode.toggleScript, contentWorld: ReaderMode.world) as? Bool {
                isReaderMode = active
            }
        }
    }

    func findInPage(_ query: String) async -> (current: Int, total: Int) {
        guard !isOnStartPage else { return (0, 0) }
        guard let result = try? await page.callJavaScript(
            PageFind.searchScript,
            arguments: ["query": query],
            contentWorld: PageFind.world
        ) as? [NSNumber], result.count == 2 else {
            return (0, 0)
        }
        return (result[0].intValue, result[1].intValue)
    }

    func stepFind(forward: Bool) async -> (current: Int, total: Int) {
        guard !isOnStartPage else { return (0, 0) }
        guard let result = try? await page.callJavaScript(
            PageFind.stepScript,
            arguments: ["forward": forward],
            contentWorld: PageFind.world
        ) as? [NSNumber], result.count == 2 else {
            return (0, 0)
        }
        return (result[0].intValue, result[1].intValue)
    }

    func clearFind() {
        guard !isOnStartPage else { return }
        Task { [weak self] in
            guard let self else { return }
            _ = try? await page.callJavaScript(PageFind.clearScript, contentWorld: PageFind.world)
        }
    }

    func visit(_ url: URL) {
        if isOnStartPage { RenBirdEventHub.shared.notify(.navigatingAway) }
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
            navigationID = UUID()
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
        // Ignore the previous load instead of cancelling its task. Ending a WebPage event sequence
        // early stops loading on the page, and that lands after the new load has begun: a quick
        // second navigation never reached the network and the tab spun until it was stopped.
        let id = UUID()
        navigationID = id
        navigationError = nil
        if holdStartPage && isOnStartPage { transition.holdStartPage() }
        let events = start()
        navigation = Task { [weak self] in
            do {
                for try await event in events {
                    if event == .committed, self?.navigationID == id { onCommit?() }
                }
            } catch {
                if let self, navigationID == id { recordFailure(error) }
            }
        }
    }
}

#if os(macOS)
struct DetachedWindowPlacement: Sendable {
    let screenPoint: CGPoint
    let size: CGSize
}

@MainActor
final class DetachedTabHandoff {
    static let shared = DetachedTabHandoff()

    private struct Entry {
        let tab: BrowserTab
        let placement: DetachedWindowPlacement?
        var session: BrowserSession?
    }

    private var entries: [UUID: Entry] = [:]

    private init() {}

    func stage(tab: BrowserTab, placement: DetachedWindowPlacement?) -> UUID {
        let token = UUID()
        entries[token] = Entry(tab: tab, placement: placement, session: nil)
        return token
    }

    func resolve(token: UUID, library: BrowserLibrary) -> (session: BrowserSession, placement: DetachedWindowPlacement?)? {
        guard var entry = entries[token] else { return nil }
        if let existing = entry.session {
            return (existing, entry.placement)
        }
        let session = BrowserSession(library: library, initialTab: entry.tab)
        entry.session = session
        entries[token] = entry
        return (session, entry.placement)
    }

    func finish(token: UUID) {
        entries.removeValue(forKey: token)
    }
}

struct SplitViewPair {
    let left: BrowserTab
    let right: BrowserTab

    func contains(_ tab: BrowserTab) -> Bool {
        left === tab || right === tab
    }
}

enum TabSlot: Identifiable {
    case single(BrowserTab)
    case split(SplitViewPair)

    var id: UUID {
        switch self {
        case .single(let tab): tab.id
        case .split(let pair): pair.left.id
        }
    }

    var primaryTab: BrowserTab {
        switch self {
        case .single(let tab): tab
        case .split(let pair): pair.left
        }
    }

    @MainActor
    var displayTitle: String {
        switch self {
        case .single(let tab): tab.displayTitle
        case .split(let pair): "\(pair.left.displayTitle) | \(pair.right.displayTitle)"
        }
    }

    @MainActor
    var subtitle: String {
        switch self {
        case .single(let tab):
            return tab.page.url?.host() ?? "Start Page"
        case .split(let pair):
            let l = pair.left.page.url?.host() ?? "Start Page"
            let r = pair.right.page.url?.host() ?? "Start Page"
            return "\(l)  •  \(r)"
        }
    }

    func contains(_ tab: BrowserTab) -> Bool {
        switch self {
        case .single(let candidate): candidate === tab
        case .split(let pair): pair.contains(tab)
        }
    }
}
#endif

@MainActor
@Observable
final class BrowserSession {
    let library: BrowserLibrary
    let downloader = BrowserDownloader()
    private(set) var systemIsDark = false
    private(set) var active: BrowserTab
    private(set) var tabs: [BrowserTab]

    var effectiveAdaptiveDarkMode: Bool {
        guard library.adaptiveDarkModeEnabled else { return false }
        switch library.appearance {
        case .dark: return true
        case .light: return false
        case .system: return systemIsDark
        }
    }
    #if os(macOS)
    private(set) var splitGroups: [SplitViewPair] = []

    var splitPair: SplitViewPair? {
        splitGroups.first { $0.contains(active) }
    }

    var tabSlots: [TabSlot] {
        var result: [TabSlot] = []
        var consumed = Set<UUID>()
        for tab in tabs {
            guard !consumed.contains(tab.id) else { continue }
            if let pair = splitGroups.first(where: { $0.contains(tab) }) {
                consumed.insert(pair.left.id)
                consumed.insert(pair.right.id)
                result.append(.split(pair))
            } else {
                consumed.insert(tab.id)
                result.append(.single(tab))
            }
        }
        return result
    }

    var activeSlotIndex: Int {
        tabSlots.firstIndex { $0.contains(active) } ?? 0
    }
    #endif
    private(set) var isScrolling = false
    // Each export waits for the previous one, including cancelled exports still inside WebKit.
    @ObservationIgnored fileprivate var previewTail: Task<Void, Never>?
    @ObservationIgnored private var previewOrder: [UUID] = []
    #if os(macOS)
    @ObservationIgnored private let pressure = DispatchSource.makeMemoryPressureSource(
        eventMask: [.warning, .critical], queue: .main)
    #endif

    @ObservationIgnored private var scrollSignpost: OSSignpostIntervalState?

    func setScrolling(_ moving: Bool) {
        guard moving != isScrolling else { return }
        isScrolling = moving
        if moving {
            scrollSignpost = ScrollProbe.signposter.beginInterval("Scrolling")
        } else if let scrollSignpost {
            ScrollProbe.signposter.endInterval("Scrolling", scrollSignpost)
            self.scrollSignpost = nil
        }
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

    init(library: BrowserLibrary, initialTab: BrowserTab? = nil) {
        self.library = library
        ShieldEngine.shared.startIfNeeded()
        TurboPower.shared.turboEnabled = library.turboModeEnabled
        if library.trackerBlockingEnabled {
            WebPerformanceBoost.prewarmTrackerRuleList()
        }
        if library.popupBlockingEnabled {
            WebPerformanceBoost.prewarmPopupRuleList()
        }
        let first = initialTab ?? BrowserTab(library: library)
        if initialTab != nil {
            openedInitialPage = true
        }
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
        let tab = BrowserTab(library: library)
        wireTab(tab)
        return tab
    }

    private func wireTab(_ tab: BrowserTab) {
        tab.owner = self
        tab.transition.onOpenNewTab = { [weak self] url, activate in
            self?.openInNewTab(url, activate: activate)
        }
        tab.transition.onDownload = { [weak self, weak tab] url, suggestedFilename in
            guard let self, let tab else { return }
            self.downloader.startDownload(
                from: url,
                suggestedFilename: suggestedFilename,
                referer: tab.page.url,
                page: tab.page
            )
        }
        #if os(macOS)
        tab.transition.onOpenSplitTab = { [weak self, weak tab] url in
            guard let self else { return }
            self.openSplitView(from: tab, url: url)
        }
        #endif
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

    #if os(macOS)
    func openSplitView(from source: BrowserTab? = nil, url: URL? = nil) {
        let left = source ?? active
        if let existing = splitGroups.first(where: { $0.contains(left) }) {
            if let url {
                let target = existing.left === left ? existing.right : existing.left
                active = target
                target.visit(url)
            } else {
                exitSplitView()
            }
            return
        }
        let right = makeTab()
        if let leftIndex = tabs.firstIndex(where: { $0 === left }) {
            tabs.insert(right, at: leftIndex + 1)
        } else {
            tabs.append(right)
        }
        splitGroups.append(SplitViewPair(left: left, right: right))
        active = right
        if let url {
            right.visit(url)
        }
    }

    func exitSplitView() {
        guard let groupIndex = splitGroups.firstIndex(where: { $0.contains(active) }) else { return }
        let pair = splitGroups.remove(at: groupIndex)
        // Always keep `pair.left` as active so it stays in the primary WebView slot
        // and never triggers SwiftUI double-binding of `pair.right`'s WebPage.
        active = pair.left
        if pair.right.isOnStartPage, let rightIndex = tabs.firstIndex(where: { $0 === pair.right }) {
            pair.right.close()
            tabs.remove(at: rightIndex)
        }
    }

    func selectSlot(_ slot: TabSlot) {
        if slot.contains(active) { return }
        select(slot.primaryTab)
    }

    func closeSplitGroup(_ pair: SplitViewPair) {
        splitGroups.removeAll { $0.left === pair.left && $0.right === pair.right }
        let leftIndex = tabs.firstIndex(where: { $0 === pair.left }) ?? 0
        let remaining = tabs.filter { !pair.contains($0) }
        previewOrder.removeAll { $0 == pair.left.id || $0 == pair.right.id }
        pair.left.close()
        pair.right.close()
        tabs = remaining
        if let next = remaining.indices.contains(leftIndex - 1) ? remaining[leftIndex - 1]
            : remaining.indices.contains(leftIndex) ? remaining[leftIndex]
            : remaining.first {
            active = next
        }
    }
    #endif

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
        #if os(macOS)
        let slots = tabSlots
        guard slots.count > 1, let index = slots.firstIndex(where: { $0.contains(active) }) else { return }
        let offset = forward ? 1 : slots.count - 1
        selectSlot(slots[(index + offset) % slots.count])
        #else
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === active }) else { return }
        let offset = forward ? 1 : tabs.count - 1
        select(tabs[(index + offset) % tabs.count])
        #endif
    }

    func swipeTabs(by offset: Int) {
        guard let index = tabs.firstIndex(where: { $0 === active }) else { return }
        select(tabs[min(max(index + offset, 0), tabs.count - 1)])
    }

    func updateCrispType() {
        for tab in tabs { tab.setCrispType(library.crispType) }
    }

    func updatePerformanceSettings() {
        TurboPower.shared.turboEnabled = library.turboModeEnabled
        if library.trackerBlockingEnabled {
            WebPerformanceBoost.prewarmTrackerRuleList()
        }
        if library.popupBlockingEnabled {
            WebPerformanceBoost.prewarmPopupRuleList()
        }
        for tab in tabs {
            tab.setPerformanceSettings(
                scrollBoost: library.scrollBoostEnabled,
                turboMode: library.turboModeEnabled,
                trackerBlocking: library.trackerBlockingEnabled,
                popupBlocking: library.popupBlockingEnabled,
                autoDismissBanners: library.autoDismissBannersEnabled,
                shadowShield: library.shadowShieldEnabled,
                globalPrivacyControl: library.globalPrivacyControlEnabled
            )
        }
    }

    func syncShieldRules() {
        for tab in tabs {
            tab.syncShieldRules()
        }
    }

    func updateAdaptiveDarkMode(systemIsDark: Bool) {
        self.systemIsDark = systemIsDark
        let active = effectiveAdaptiveDarkMode
        for tab in tabs {
            tab.applyAdaptiveDarkMode(active: active)
        }
    }

    /// Keeps `tab` open in the tab bar and switches the view to a Start Page tab.
    func minimizeToTabBar(_ tab: BrowserTab) {
        guard !tab.isOnStartPage,
              tabs.contains(where: { $0 === tab }) else { return }
        tab.transition.clear()
        RenBirdEventHub.shared.notify(.minimizedToStartPage)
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
        #if os(macOS)
        if let groupIndex = splitGroups.firstIndex(where: { $0.contains(tab) }) {
            let pair = splitGroups.remove(at: groupIndex)
            let remaining = pair.left === tab ? pair.right : pair.left
            tab.close()
            tabs.remove(at: index)
            if active === tab {
                active = remaining
            }
            return
        }
        #endif
        tab.close()
        if tabs.count == 1 {
            newTab()
        } else if active === tab {
            active = tabs[index > 0 ? index - 1 : 1]
        }
        tabs.remove(at: index)
    }

    #if os(macOS)
    /// Detaches a live tab from this window's session without closing its WebPage,
    /// so it can be handed off seamlessly into a new browser window.
    @discardableResult
    func detach(_ tab: BrowserTab) -> Bool {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === tab }) else { return false }
        previewOrder.removeAll { $0 == tab.id }
        if let groupIndex = splitGroups.firstIndex(where: { $0.contains(tab) }) {
            let pair = splitGroups.remove(at: groupIndex)
            let remaining = pair.left === tab ? pair.right : pair.left
            tabs.remove(at: index)
            if active === tab {
                active = remaining
            }
            return true
        }
        if active === tab {
            active = tabs[index > 0 ? index - 1 : 1]
        }
        tabs.remove(at: index)
        return true
    }
    #endif

    enum SearchPage {
        case google
        /// Used by NightVision, so searches aren't tied to a Google profile.
        case duckDuckGo
    }

    static func destination(for input: String, searchPage: SearchPage = .google) -> URL? {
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
        switch searchPage {
        case .google:
            search.host = "www.google.com"
            search.path = "/search"
            search.queryItems = [.init(name: "q", value: text), .init(name: "gl", value: "ca")]
        case .duckDuckGo:
            search.host = "duckduckgo.com"
            search.path = "/"
            search.queryItems = [.init(name: "q", value: text)]
        }
        // URLComponents leaves "+" as is, and servers read it as a space ("c++").
        search.percentEncodedQuery = search.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return search.url
    }
}
