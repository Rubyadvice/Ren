import AppKit
import Observation
import UniformTypeIdentifiers
import WebKit

/// The tabs of one NightVision window. Nothing here is saved to disk.
@MainActor
@Observable
final class NightVisionSession {
    private(set) var tabs: [NightVisionTab] = []
    private(set) var activeTabID: UUID?
    var preferDarkPages = true {
        didSet { for tab in tabs { tab.applyAppearance() } }
    }
    var downloadNotice: String?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    var activeTab: NightVisionTab? { tabs.first { $0.id == activeTabID } ?? tabs.first }

    init() {
        newTab()
        // A page loaded over one address shouldn't carry its cookies to another.
        observe(NightVisionProxySettings.didChange) { $0.burnAll() }
        observe(NightVisionOptions.didChange) { for tab in $0.tabs { tab.rebuildPage() } }
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (NightVisionSession) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        })
    }

    @discardableResult
    func newTab(url: URL? = nil, activate: Bool = true) -> NightVisionTab {
        let tab = NightVisionTab(session: self)
        tabs.append(tab)
        if activate { activeTabID = tab.id }
        if let url { tab.visit(url) }
        return tab
    }

    /// A window a page opened with script, such as a sign-in popup. It needs its
    /// opener's storage to work, so the two are burned together.
    fileprivate func openPopup(from opener: NightVisionTab, configuration: WKWebViewConfiguration) -> WKWebView {
        let tab = NightVisionTab(session: self, container: opener.container)
        tabs.append(tab)
        activeTabID = tab.id
        return tab.attachPopup(configuration)
    }

    func select(_ tab: NightVisionTab) { activeTabID = tab.id }

    func selectNext(_ step: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == activeTab?.id }), tabs.count > 1 else { return }
        activeTabID = tabs[(index + step + tabs.count) % tabs.count].id
    }

    /// Returns true when the last tab closed and the window should too.
    func close(_ tab: NightVisionTab) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return false }
        tabs.remove(at: index)
        let shared = tabs.contains { $0.container === tab.container }
        tab.tearDown()
        if !shared { tab.container.wipe() }
        if activeTabID == tab.id { activeTabID = tabs.isEmpty ? nil : tabs[max(0, index - 1)].id }
        return tabs.isEmpty
    }

    /// Wipes a tab and any popups sharing its storage, leaving an empty tab.
    func burn(_ tab: NightVisionTab) {
        let container = tab.container
        for popup in tabs where popup !== tab && popup.container === container { popup.tearDown() }
        tabs.removeAll { $0 !== tab && $0.container === container }
        tab.reset()
        container.wipe()
        if !tabs.contains(where: { $0.id == activeTabID }) { activeTabID = tab.id }
    }

    func burnAll() {
        for tab in tabs where tabs.contains(where: { $0 === tab }) { burn(tab) }
    }

    func shutdown() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        for tab in tabs {
            tab.tearDown()
            tab.container.wipe()
        }
        tabs = []
        activeTabID = nil
    }
}

/// In-memory cookies, cache and site data belonging to one tab.
@MainActor
final class NightVisionContainer {
    let store = WKWebsiteDataStore.nonPersistent()

    func wipe() {
        let store = store
        Task { await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) }
    }
}

@MainActor
@Observable
final class NightVisionTab: NSObject, Identifiable {
    let id = UUID()
    private(set) var webView: WKWebView?
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var errorMessage: String?
    /// The HTTP address that failed to load over HTTPS, if the page was asked for over HTTP.
    private(set) var insecureAddress: URL?
    private(set) var isOnStartPage = true
    private(set) var assistant = NightVisionAssistant()
    private var pageURL: URL?
    private var pageTitle = ""

    @ObservationIgnored fileprivate(set) var container: NightVisionContainer
    @ObservationIgnored private weak var session: NightVisionSession?
    @ObservationIgnored private var requestedAddress: URL?
    @ObservationIgnored private var insecureHosts: Set<String> = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var downloads: [ObjectIdentifier: (download: WKDownload, file: URL?)] = [:]

    var url: URL? { isOnStartPage ? nil : pageURL }
    var address: String { url.map { $0.scheme == "about" ? "" : $0.absoluteString } ?? "" }
    var isSecure: Bool { url?.scheme == "https" }

    var displayTitle: String {
        if isOnStartPage { return "NightVision" }
        return pageTitle.isEmpty ? (pageURL?.host() ?? "NightVision") : pageTitle
    }

    init(session: NightVisionSession, container: NightVisionContainer = NightVisionContainer()) {
        self.session = session
        self.container = container
    }

    // MARK: Navigation

    func visit(_ destination: URL) {
        loadTask?.cancel()
        webView?.stopLoading()
        errorMessage = nil
        insecureAddress = nil
        requestedAddress = destination
        isOnStartPage = false
        pageURL = destination
        pageTitle = ""
        isLoading = true
        loadTask = Task { [weak self] in
            do {
                // Nothing is requested until every protection is in place.
                let rules = try await NightVisionProtection.ruleLists()
                guard let self, !Task.isCancelled else { return }
                if webView == nil {
                    adopt(WKWebView(frame: .zero, configuration:
                        try NightVisionProtection.configuration(store: container.store, rules: rules)))
                }
                webView?.load(URLRequest(url: destination))
            } catch {
                guard let self, !Task.isCancelled else { return }
                isLoading = false
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Loads the failed page without encryption, for this site in this tab only.
    func loadWithoutHTTPS() {
        guard let insecureAddress, let host = insecureAddress.host() else { return }
        insecureHosts.insert(host)
        visit(insecureAddress)
    }

    func goBack() { resumePage { $0.goBack() } }
    func goForward() { resumePage { $0.goForward() } }

    private func resumePage(_ action: (WKWebView) -> WKNavigation?) {
        guard let webView else { return }
        errorMessage = nil
        isOnStartPage = false
        _ = action(webView)
    }

    func reloadOrStop() {
        if isLoading {
            loadTask?.cancel()
            webView?.stopLoading()
            isLoading = false
        } else if let pageURL, errorMessage != nil || webView == nil {
            visit(pageURL)
        } else {
            webView?.reload()
        }
    }

    func goHome() {
        loadTask?.cancel()
        webView?.stopLoading()
        webView?.pauseAllMediaPlayback(completionHandler: nil)
        isLoading = false
        errorMessage = nil
        isOnStartPage = true
    }

    func zoom(by step: CGFloat?) {
        guard let webView else { return }
        webView.pageZoom = step.map { min(3, max(0.5, webView.pageZoom + $0)) } ?? 1
    }

    func applyAppearance() {
        webView?.appearance = NSAppearance(named: session?.preferDarkPages == false ? .aqua : .darkAqua)
    }

    // MARK: Page contents for the assistant

    func pageText() async -> String {
        let script = "return (document.body?.innerText ?? '').slice(0, 400000)"
        return (try? await webView?.callAsyncJavaScript(script, contentWorld: .defaultClient)) as? String ?? ""
    }

    func pageLinks() async -> [NightVisionLink] {
        let script = """
            const seen = new Set(), links = [];
            for (const a of document.querySelectorAll('a[href]')) {
                const title = (a.innerText || '').trim().replace(/\\s+/g, ' ');
                if (title.length < 12 || !/^https?:$/.test(a.protocol) || !a.getClientRects().length) continue;
                if (a.closest('nav, header, footer')) continue;
                if (a.origin + a.pathname + a.search === location.origin + location.pathname + location.search) continue;
                const href = a.href.split('#')[0];
                if (seen.has(href)) continue;
                seen.add(href);
                links.push([title.slice(0, 140), href]);
                if (links.length === 30) break;
            }
            return links;
            """
        let found = (try? await webView?.callAsyncJavaScript(script, contentWorld: .defaultClient)) as? [[String]] ?? []
        return found.compactMap { pair in
            guard pair.count == 2, let url = BrowserLibrary.webURL(pair[1]) else { return nil }
            return NightVisionLink(title: pair[0], url: url)
        }
    }

    // MARK: Lifecycle

    private func adopt(_ view: WKWebView) {
        webView = view
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        applyAppearance()
        func observe<Value>(_ path: KeyPath<WKWebView, Value>, _ update: @escaping @MainActor (NightVisionTab, WKWebView) -> Void) {
            observations.append(view.observe(path, options: .new) { [weak self] view, _ in
                MainActor.assumeIsolated { if let self { update(self, view) } }
            })
        }
        observe(\.url) { tab, view in if let url = view.url { tab.pageURL = url } }
        observe(\.title) { $0.pageTitle = $1.title ?? "" }
        observe(\.isLoading) { $0.isLoading = $1.isLoading }
        observe(\.canGoBack) { $0.canGoBack = $1.canGoBack }
        observe(\.canGoForward) { $0.canGoForward = $1.canGoForward }
    }

    fileprivate func attachPopup(_ configuration: WKWebViewConfiguration) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: configuration)
        isOnStartPage = false
        adopt(view)
        return view
    }

    fileprivate func tearDown() {
        loadTask?.cancel()
        loadTask = nil
        assistant.clear()
        for (download, file) in downloads.values {
            download.cancel { _ in if let file { try? FileManager.default.removeItem(at: file) } }
        }
        downloads = [:]
        removePage()
    }

    private func removePage() {
        observations = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        canGoBack = false
        canGoForward = false
    }

    /// WebKit only reads these options when a page is created. The tab keeps its
    /// cookies but loses its back and forward list.
    fileprivate func rebuildPage() {
        guard webView != nil else { return }
        removePage()
        if !isOnStartPage, let pageURL { visit(pageURL) }
    }

    fileprivate func reset() {
        tearDown()
        container = NightVisionContainer()
        assistant = NightVisionAssistant()
        pageURL = nil
        pageTitle = ""
        requestedAddress = nil
        insecureAddress = nil
        insecureHosts = []
        isLoading = false
        canGoBack = false
        canGoForward = false
        errorMessage = nil
        isOnStartPage = true
    }

    private func fail(_ error: any Error) {
        let failure = error as NSError
        // Cancelled, or handed over to a download.
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
        if failure.domain == "WebKitErrorDomain" && failure.code == 102 { return }
        if let requestedAddress, requestedAddress.scheme == "http",
           !insecureHosts.contains(requestedAddress.host() ?? "") {
            insecureAddress = requestedAddress
        }
        errorMessage = NightVisionProxySettings.shared.active == nil
            ? error.localizedDescription
            : "\(error.localizedDescription) NightVision only connects through your proxy, so check that it’s running."
    }
}

// MARK: - Navigation policy

extension NightVisionTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        NightVisionProtection.apply(to: preferences, allowHTTP: action.request.url?.host().map(insecureHosts.contains) ?? false)
        if action.targetFrame?.isMainFrame == true { requestedAddress = action.request.url }
        // Other schemes would open another app, outside this window's protections.
        guard let url = action.request.url,
              ["http", "https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "") else {
            return (.cancel, preferences)
        }
        if action.shouldPerformDownload { return (.download, preferences) }
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command),
           let target = BrowserLibrary.webURL(url.absoluteString) {
            session?.newTab(url: target, activate: action.modifierFlags.contains(.shift))
            return (.cancel, preferences)
        }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let disposition = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        return !response.canShowMIMEType || disposition.hasPrefix("attachment") ? .download : .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        errorMessage = nil
        insecureAddress = nil
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { fail(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { errorMessage = "This page stopped responding." }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { track(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { track(download) }
}

// MARK: - Downloads, using this tab's cookies and proxy

extension NightVisionTab: WKDownloadDelegate {
    private func track(_ download: WKDownload) {
        download.delegate = self
        downloads[ObjectIdentifier(download)] = (download, nil)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let name = BrowserDownloader.cleanFilename(suggestedFilename, fallbackURL: response.url ?? URL(filePath: "/Download"))
        guard downloads[ObjectIdentifier(download)] != nil,
              let file = try? BrowserDownloader.uniqueDestination(named: name) else { return nil }
        downloads[ObjectIdentifier(download)]?.file = file
        session?.downloadNotice = "Downloading \(file.lastPathComponent)…"
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard var file = downloads.removeValue(forKey: ObjectIdentifier(download))?.file else { return }
        // Have macOS check the file before opening it. The source address is left out
        // because the system keeps a record of it.
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "Ren",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        try? file.setResourceValues(values)
        session?.downloadNotice = "Saved \(file.lastPathComponent) to Downloads. Burning a tab doesn’t delete it."
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard downloads.removeValue(forKey: ObjectIdentifier(download)) != nil else { return }
        session?.downloadNotice = "Download failed: \(error.localizedDescription)"
    }
}

// MARK: - Windows, dialogs and permissions

extension NightVisionTab: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // An ordinary link to a new tab gets its own storage.
        if action.navigationType == .linkActivated {
            if let url = action.request.url.flatMap({ BrowserLibrary.webURL($0.absoluteString) }) {
                session?.newTab(url: url)
            }
            return nil
        }
        return session?.openPopup(from: self, configuration: configuration)
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let session, session.tabs.count > 1 else { return }
        _ = session.close(self)
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        guard let window = webView.window else { return nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(message, from: frame, in: webView, cancellable: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, from: frame, in: webView)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        return await ask(prompt, from: frame, in: webView, accessory: field) ? field.stringValue : nil
    }

    private func ask(_ message: String, from frame: WKFrameInfo, in webView: WKWebView,
                     cancellable: Bool = true, accessory: NSView? = nil) async -> Bool {
        guard let window = webView.window else { return false }
        let alert = NSAlert()
        alert.messageText = "\(frame.securityOrigin.host) says"
        alert.informativeText = String(message.prefix(2000))
        alert.addButton(withTitle: "OK")
        if cancellable { alert.addButton(withTitle: "Cancel") }
        alert.accessoryView = accessory
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}
