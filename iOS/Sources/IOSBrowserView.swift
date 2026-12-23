import SwiftUI
import WebKit

private enum ToolbarGestureMode {
    case undecided
    case tabSwipe
    case verticalDrag
}

private enum ToolbarLayout {
    static let height: CGFloat = 50
    static let resetHeight: CGFloat = 44
    // Keep the web view inside the safe area. SwiftUI otherwise extends a
    // scrollable view touching its edge under the status bar or home indicator.
    static let edgeGap: CGFloat = 1
    static let topGap: CGFloat = 8
    static let bottomGap: CGFloat = 10
}

private struct ToolbarScrollState: Hashable {
    let step: Int
    let canFloat: Bool?

    init(_ geometry: ScrollGeometry) {
        let y = geometry.contentOffset.y + geometry.contentInsets.top
        step = max(0, Int((y / 12).rounded()))
        // Moving the toolbar below the page costs one toolbar height. Leave
        // a dead band so the resize cannot immediately reverse that decision.
        let clearance = ToolbarLayout.height + ToolbarLayout.bottomGap
        let remaining = geometry.contentSize.height - geometry.visibleRect.maxY
        canFloat = remaining <= clearance ? false : remaining > 2 * clearance ? true : nil
    }
}

// Instagram can reserve 45px for a 60px fixed header. Keep this correction
// inside the feed so WebKit's viewport and Instagram's bottom bar stay put.
private enum InstagramStories {
    static let script = """
    const id = 'ren-instagram-story-clearance';
    document.querySelector('style#' + id)?.remove();
    if (location.pathname !== '/') return true;
    const header = document.querySelector('header');
    const row = document.querySelector('main [role="presentation"]:has(ul li [role="button"] canvas)');
    if (!header || !row) return false;
    if (getComputedStyle(header).position !== 'fixed') return true;
    const bar = header.getBoundingClientRect();
    const top = row.getBoundingClientRect().top + window.scrollY;
    const missing = Math.ceil(bar.bottom - top);
    if (bar.top < 0 || bar.width < innerWidth * 0.8 || top < 0 || missing <= 0 || missing > 48) return true;
    const style = document.createElement('style');
    style.id = id;
    const main = row.closest('main');
    const padding = parseFloat(getComputedStyle(main).paddingTop) + missing;
    style.textContent = 'main:has([role="presentation"] ul li [role="button"] canvas) { padding-top: ' + padding + 'px !important; }';
    document.head.append(style);
    return true;
    """

    @MainActor
    static func adjust(_ page: WebPage) async {
        guard let host = page.url?.host(), ["www.instagram.com", "instagram.com", "m.instagram.com"].contains(host) else { return }
        // The feed may hydrate after navigation finishes.
        for delay in [0, 200, 500, 1000, 2000, 4000] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled else { return }
            if (try? await page.callJavaScript(script, contentWorld: .defaultClient)) as? Bool == true { return }
        }
    }
}

private enum SiteBottomToolbarDetector {
    /// O(1) hit-test probe using `elementsFromPoint` across the bottom strip of the viewport.
    /// Walks ancestors (including Shadow DOM hosts and custom elements like `<ytm-pivot-bar-renderer>`)
    /// so it catches mobile bottom bars on YouTube, Reddit, X, Instagram, etc. regardless of DOM size.
    static let detectScript = """
    return (() => {
      const vw = window.innerWidth || document.documentElement.clientWidth || 0;
      const vh = window.innerHeight || document.documentElement.clientHeight || 0;
      if (vw < 200 || vh < 300) return 0;
      const seen = new Set();
      let maxH = 0;
      const xs = [vw * 0.2, vw * 0.5, vw * 0.8];
      const ys = [vh - 8, vh - 28, vh - 48];
      const barTagRe = /(bar|nav|tab|footer|pivot)/i;
      for (const x of xs) {
        for (const y of ys) {
          if (y < 0 || y >= vh) continue;
          const hits = document.elementsFromPoint ? document.elementsFromPoint(x, y) : [];
          for (const hit of hits) {
            let el = hit;
            let depth = 0;
            while (el && depth < 12) {
              if (el.nodeType === 1 && !seen.has(el)) {
                seen.add(el);
                const rect = el.getBoundingClientRect();
                if (rect.height >= 34 && rect.height <= 115 && rect.width >= vw * 0.65 && rect.bottom >= vh - 24 && rect.top >= vh - 135) {
                  const style = window.getComputedStyle(el);
                  if ((style.position === 'fixed' || style.position === 'sticky')
                      && style.display !== 'none'
                      && style.visibility !== 'hidden'
                      && parseFloat(style.opacity || '1') > 0.1) {
                    const role = (el.getAttribute('role') || '').toLowerCase();
                    const tag = el.tagName || '';
                    const isSemantic = tag === 'NAV' || tag === 'FOOTER'
                      || role === 'navigation' || role === 'tablist' || role === 'toolbar' || role === 'menubar'
                      || (tag.includes('-') && barTagRe.test(tag));
                    let qualifies = isSemantic;
                    if (!qualifies && !el.querySelector('textarea, [contenteditable=true], [role=textbox]')) {
                      const controls = el.querySelectorAll('a, button, [role="button"], [role="tab"], input');
                      qualifies = controls.length >= 2;
                    }
                    if (qualifies) {
                      const visibleHeight = Math.min(rect.height, vh - Math.max(0, rect.top));
                      if (visibleHeight > maxH) maxH = visibleHeight;
                    }
                  }
                }
              }
              const parent = el.parentElement;
              if (parent) {
                el = parent;
              } else {
                const root = el.getRootNode ? el.getRootNode() : null;
                el = (root && root.host) ? root.host : null;
              }
              depth++;
            }
          }
        }
      }
      return Math.round(maxH);
    })()
    """

    @MainActor
    static func measureHeight(in page: WebPage) async -> CGFloat {
        guard let value = try? await page.callJavaScript(detectScript, contentWorld: .defaultClient) else { return 0 }
        if let n = value as? NSNumber {
            let h = CGFloat(n.doubleValue)
            return h >= 34 ? min(h, 115) : 0
        }
        return 0
    }
}

/// Owns the window's session. SwiftUI runs a view's initializer on every parent update, and
/// `State(initialValue:)` evaluates its argument each time, so building the session there made
/// (and discarded) a tab with its own WebPage per update. This creates it once, on first use.
struct IOSBrowserView: View {
    let library: BrowserLibrary
    @State private var owner = SessionOwner()

    var body: some View {
        IOSBrowserWindowView(session: owner.session(library: library))
    }

    @MainActor
    private final class SessionOwner {
        private var session: BrowserSession?

        func session(library: BrowserLibrary) -> BrowserSession {
            if let session { return session }
            let created = BrowserSession(library: library)
            session = created
            return created
        }
    }
}

private struct IOSBrowserWindowView: View {
    let session: BrowserSession
    @State private var address = ""
    @State private var showingAddressSearch = false
    @State private var toolbarExpanded = true
    @State private var toolbarHidden = false
    @State private var isFullscreenMode = false
    @State private var toolbarAtTop = false
    @State private var showingTabGrid = false
    @State private var showingSettings = false
    @State private var showingFindBar = false
    @State private var showingWebRenBird = false
    @State private var webRenPerches: [RenBirdPerchTarget] = []
    @State private var findQuery = ""
    @State private var findCurrent = 0
    @State private var findTotal = 0
    @State private var viewportSize: CGSize = .zero
    @State private var compactStripWidth: CGFloat = 0
    @State private var tabsButtonFrame: CGRect = .zero
    @State private var minimizingFlight: MinimizingTabFlight?
    @State private var minimizeTask: Task<Void, Never>?
    @State private var pageLiftOffset: CGFloat = 0
    @State private var isDismissingTabFlyOff = false
    @State private var startPageBookmarksVisible = true
    @State private var tabSwipeOffset: CGFloat = 0
    @State private var isTabSwiping = false
    @State private var isSettlingTabSwipe = false
    @State private var siteBottomBarHeight: CGFloat = 0
    @State private var tabGridHapticTick = 0
    @State private var closeTabHapticTick = 0
    @State private var tabSwipeHapticTick = 0
    @State private var fullscreenHapticTick = 0
    @FocusState private var editingAddress: Bool
    @FocusState private var findFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(session: BrowserSession) {
        self.session = session
    }

    private var tabStripPinned: Bool {
        session.active.isOnStartPage || session.active.isShowingHomepage(session.library.homepage)
    }

    private var isAddressInputActive: Bool {
        editingAddress || showingAddressSearch
    }

    private var toolbarVisibleExpanded: Bool {
        tabStripPinned || toolbarExpanded || isAddressInputActive
    }

    private var isPageZoomed: Bool {
        !session.active.isOnStartPage && (session.active.webZoomScale > 1.03 || session.active.zoomPercent != 100)
    }

    private var liftProgress: CGFloat {
        let span = max(220, viewportSize.height * 0.42)
        return min(1, max(0, -pageLiftOffset / span))
    }

    private var isLiftingPage: Bool {
        pageLiftOffset < 0 || isDismissingTabFlyOff
    }

    private var activeTabIndex: Int {
        session.tabs.firstIndex(where: { $0 === session.active }) ?? 0
    }

    private var toolbarIsHidden: Bool {
        (toolbarHidden || isFullscreenMode) && !isAddressInputActive && !tabStripPinned && !isPageZoomed
    }

    private var hasDetectedSiteBottomBar: Bool {
        !session.active.isOnStartPage && siteBottomBarHeight > 0
    }

    private var effectiveDockAtTop: Bool {
        let autoTop = hasDetectedSiteBottomBar && session.library.siteBottomBarBehavior == .moveToTop
        return (toolbarAtTop || autoTop) && !isAddressInputActive && !isPageZoomed
    }

    private var floatsAboveSiteBar: Bool {
        hasDetectedSiteBottomBar && session.active.hasRoomForFloatingToolbar
            && session.library.siteBottomBarBehavior == .floatAbove
            && !effectiveDockAtTop && !isPageZoomed && !isAddressInputActive
    }

    var body: some View {
        let tab = session.active
        let swipeWidth = max(300, viewportSize.width)
        let swipeProgress = min(1, abs(tabSwipeOffset) / swipeWidth)
        let swipeLift = min(1, swipeProgress * 2)
        let easedSwipeLift = swipeLift * swipeLift * (3 - 2 * swipeLift)
        let firstWarmIndex = max(0, activeTabIndex - 1)
        let lastWarmIndex = min(session.tabs.count, activeTabIndex + 2)
        let warmTabIDs = Set(session.tabs[firstWarmIndex..<lastWarmIndex].map(\.id))

        let holdingStartPage: Bool = {
            if case .startPage = tab.transition.cover { return true }
            return false
        }()
        let skyIsVisible = tab.isOnStartPage || holdingStartPage || showingAddressSearch || isLiftingPage || abs(tabSwipeOffset) > 1
        let liftedBackdrop = Group {
            if isLiftingPage && session.tabs.count > 1 {
                let fallbackIndex = activeTabIndex > 0 ? activeTabIndex - 1 : 1
                tabSlidePreview(for: session.tabs[fallbackIndex])
                    .scaleEffect(reduceMotion ? 1 : (0.94 + liftProgress * 0.06))
                    .opacity(isDismissingTabFlyOff ? 1 : min(1, liftProgress * 1.15))
                    .allowsHitTesting(false)
            }
        }

        let base = ZStack {
            persistentStartPageBackground(isActive: skyIsVisible)
            liftedBackdrop
            ForEach(session.tabs) { warmTab in
                let isActive = warmTab === tab
                let isWarm = warmTabIDs.contains(warmTab.id)
                let side: CGFloat = session.tabs[firstWarmIndex] === warmTab ? -1 : 1
                let horizontalOffset = isActive ? tabSwipeOffset : (isWarm ? tabSwipeOffset + side * (swipeWidth + 18) : 0)
                let showingNeighbor = !isActive && isWarm && side * tabSwipeOffset < 0
                let cornerRadius = isActive
                    ? (isLiftingPage ? min(38, liftProgress * 44) : 24 * easedSwipeLift)
                    : 24 * (1 - swipeProgress)
                let scale = reduceMotion ? 1 : (isActive
                    ? (isDismissingTabFlyOff ? 0.68 : isLiftingPage ? 1 - liftProgress * 0.24 : 1 - 0.08 * easedSwipeLift)
                    : 0.92 + 0.08 * swipeProgress)
                pageContent(for: warmTab, showStartPageContent: isActive || showingNeighbor)
                    .background {
                        if !isActive && isWarm && warmTab.isOnStartPage {
                            Color(uiColor: .systemBackground).ignoresSafeArea()
                        }
                    }
                    .mask { RoundedRectangle(cornerRadius: isWarm ? cornerRadius : 0).ignoresSafeArea() }
                    .shadow(color: .black.opacity(isActive
                        ? (isLiftingPage ? 0.28 * liftProgress : 0.20 * easedSwipeLift) : (isWarm ? 0.18 : 0)),
                            radius: isLiftingPage && isActive ? 26 : 16,
                            y: isLiftingPage && isActive ? 12 : 4)
                    .scaleEffect(isWarm ? scale : 1)
                    .offset(x: horizontalOffset, y: isActive
                        ? (isDismissingTabFlyOff ? -(viewportSize.height + 180) : pageLiftOffset * 0.84) : 0)
                    .opacity(!isWarm ? 0 : (isActive && isDismissingTabFlyOff ? 0 : 1))
                    .allowsHitTesting(isActive && !isTabSwiping)
                    .accessibilityHidden(!isActive)
                    .zIndex(isActive ? 2 : (isWarm ? 1 : 0))
                    .transition(.identity)
            }
            if showingAddressSearch && !tab.isOnStartPage {
                IOSStartPageView(
                    library: session.library,
                    openBookmark: { url in
                        dismissAddressSearch(for: tab)
                        tab.visit(url)
                    },
                    openSettings: {
                        dismissAddressSearch(for: tab)
                        showingSettings = true
                    },
                    showBackground: false
                )
                .background {
                    persistentStartPageBackground(isActive: true)
                }
                .transition(.opacity)
                .zIndex(5)
            }
        }
            .overlay {
                if showingWebRenBird && !tab.isOnStartPage && tab.page.fullscreenState == .notInFullscreen && !isLiftingPage {
                    RenBirdStageOverlay(
                        soundEnabled: session.library.renBirdSoundEnabled,
                        usesSkyBackground: false,
                        weatherScene: session.library.weatherSkyScene,
                        viewportSize: viewportSize,
                        perches: webRenPerches,
                        draggedTileID: nil,
                        roamIntervalRange: 60...240,
                        preferNonToolbarInitial: true,
                        onRefreshPerches: {
                            let refreshed = await RenBirdWebPerches.scan(
                                page: tab.page,
                                viewportSize: viewportSize,
                                toolbarTopY: viewportSize.height - 60
                            )
                            webRenPerches = refreshed
                            return refreshed
                        },
                        onPerchChanged: { perchID in
                            RenBirdWebPerches.setTrackedElement(perchID: perchID, on: tab.page, turbo: false)
                        }
                    )
                    .id(tab.id)
                }
            }
            .overlay {
                if tab.page.fullscreenState == .notInFullscreen {
                    floatingToolbarOverlay(for: tab)
                }
            }
            .overlay {
                if let minimizingFlight {
                    MinimizingTabFlightView(flight: minimizingFlight, contrast: contrast)
                }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if showingFindBar && !tab.isOnStartPage && tab.page.fullscreenState == .notInFullscreen {
                        iosFindBar(for: tab)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if let download = session.downloader.latest, tab.page.fullscreenState == .notInFullscreen {
                        downloadToast(download)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.top, 12)
                .padding(.horizontal, 16)
            }

        let interactive = base
            .statusBarHidden(isFullscreenMode && !tab.isOnStartPage)
            .coordinateSpace(name: "browserViewport")
            .onGeometryChange(for: CGSize.self, of: \.size) { viewportSize = $0 }
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.08), value: session.downloader.latest)
            .sensoryFeedback(.selection, trigger: tabSwipeHapticTick)
            .sensoryFeedback(.impact(weight: .medium), trigger: tabGridHapticTick)
            .sensoryFeedback(.impact(weight: .medium), trigger: fullscreenHapticTick)
            .sensoryFeedback(.impact(weight: .light), trigger: closeTabHapticTick)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: session.tabs.count) { previous, current in
                current > previous
            }

        let observed = interactive
            .onAppear {
                session.openInitialPage()
                session.updateAdaptiveDarkMode(systemIsDark: colorScheme == .dark)
            }
            .onChange(of: colorScheme) { session.updateAdaptiveDarkMode(systemIsDark: colorScheme == .dark) }
            .onChange(of: session.library.appearance) { session.updateAdaptiveDarkMode(systemIsDark: colorScheme == .dark) }
            .onChange(of: session.library.adaptiveDarkModeEnabled) { session.updateAdaptiveDarkMode(systemIsDark: colorScheme == .dark) }
            .onChange(of: session.library.crispType) { session.updateCrispType() }
            .onChange(of: session.library.scrollBoostEnabled) { session.updatePerformanceSettings() }
            .onChange(of: session.library.turboModeEnabled) { session.updatePerformanceSettings() }
            .onChange(of: session.library.trackerBlockingEnabled) { session.updatePerformanceSettings() }
            .onChange(of: session.library.popupBlockingEnabled) { session.updatePerformanceSettings() }
            .onChange(of: session.library.autoDismissBannersEnabled) { session.updatePerformanceSettings() }
            .onChange(of: session.library.shadowShieldEnabled) { session.updatePerformanceSettings() }
            .onChange(of: session.library.globalPrivacyControlEnabled) { session.updatePerformanceSettings() }
            .onChange(of: ShieldEngine.shared.ruleGeneration) { session.syncShieldRules() }

        let layoutID = "\(tab.id)|\(tab.address)|\(tab.page.isLoading)|\(viewportSize.width)"
        return observed
            .task(id: layoutID) {
                if !tab.page.isLoading { await InstagramStories.adjust(tab.page) }
            }
            .task(id: layoutID) {
                guard !tab.isOnStartPage else {
                    if siteBottomBarHeight != 0 {
                        animateControls { siteBottomBarHeight = 0 }
                    }
                    return
                }
                guard !tab.page.isLoading else { return }
                let firstPass = await SiteBottomToolbarDetector.measureHeight(in: tab.page)
                guard !Task.isCancelled else { return }
                if abs(siteBottomBarHeight - firstPass) > 1 {
                    animateControls { siteBottomBarHeight = firstPass }
                }
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, !tab.isOnStartPage else { return }
                let secondPass = await SiteBottomToolbarDetector.measureHeight(in: tab.page)
                guard !Task.isCancelled else { return }
                if abs(siteBottomBarHeight - secondPass) > 1 {
                    animateControls { siteBottomBarHeight = secondPass }
                }
                if secondPass == 0 {
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled, !tab.isOnStartPage else { return }
                    let thirdPass = await SiteBottomToolbarDetector.measureHeight(in: tab.page)
                    guard !Task.isCancelled else { return }
                    if abs(siteBottomBarHeight - thirdPass) > 1 {
                        animateControls { siteBottomBarHeight = thirdPass }
                    }
                }
            }
            .onChange(of: tab.id) {
                address = tab.address
                editingAddress = false
                showingAddressSearch = false
                siteBottomBarHeight = 0
                if tab.isOnStartPage { isFullscreenMode = false }
                if showingFindBar { closeIOSFindBar(for: tab) }
                if toolbarHidden { animateControls { toolbarHidden = false } }
            }
            .onChange(of: tab.address, initial: true) {
                if !isAddressInputActive { address = tab.address }
                if tab.isOnStartPage {
                    isFullscreenMode = false
                    showingAddressSearch = false
                    tab.webZoomScale = 1.0
                    siteBottomBarHeight = 0
                }
            }
            .onChange(of: tab.page.isLoading) { wasLoading, isLoading in
                if wasLoading && !isLoading && tab.transition.awaitingPresentation {
                    tab.transition.clear()
                }
            }
            .onChange(of: tab.page.fullscreenState) {
                if tab.page.fullscreenState != .notInFullscreen {
                    editingAddress = false
                    showingAddressSearch = false
                }
            }
            .onChange(of: editingAddress) { _, editing in
                if editing {
                    animateControls {
                        toolbarExpanded = true
                        isFullscreenMode = false
                    }
                } else if !showingAddressSearch {
                    address = tab.address
                }
            }
            .sheet(isPresented: $showingTabGrid) {
                IOSTabGridSheet(
                    session: session,
                    onSelect: { selected in
                        animateControls {
                            session.select(selected)
                            toolbarExpanded = true
                        }
                    },
                    onClose: { target in
                        animateControls { session.close(target) }
                    },
                    onNewTab: {
                        openNewTab()
                    }
                )
            }
            .sheet(isPresented: $showingSettings) {
                IOSSettingsView(library: session.library)
            }
            .alert("Couldn’t open the page", isPresented: Binding(
                get: { tab.navigationError != nil },
                set: { if !$0 { tab.dismissError() } }
            )) {
                Button("OK") { tab.dismissError() }
            } message: {
                Text(tab.navigationError ?? "")
            }
            .alert("Bookmarks", isPresented: Binding(
                get: { session.library.bookmarkError != nil },
                set: { if !$0 { session.library.bookmarkError = nil } }
            )) {
                Button("OK") { session.library.bookmarkError = nil }
            } message: {
                Text(session.library.bookmarkError ?? "")
            }
    }

    @ViewBuilder
    private func persistentStartPageBackground(isActive: Bool) -> some View {
        if session.library.weatherSkyBackgroundEnabled {
            SkyBackgroundView(scene: session.library.weatherSkyScene, isActive: isActive)
        } else {
            (colorScheme == .dark
                ? Color(red: 0.118, green: 0.118, blue: 0.118)
                : Color.white)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func pageContent(for tab: BrowserTab, showStartPageContent: Bool) -> some View {
        let isActive = tab === session.active
        let cover = tab.transition.cover
        let holdingStartPage = if case .startPage = cover { true } else { false }
        let showsStartPage = tab.isOnStartPage || holdingStartPage
        let fullscreen = isActive && (isFullscreenMode || tab.page.fullscreenState != .notInFullscreen)
        let reserveToolbar = !fullscreen && (!isActive || !toolbarIsHidden)
        let atTop = isActive && effectiveDockAtTop
        let toolbarHeight = isActive && isPageZoomed && !isAddressInputActive
            ? ToolbarLayout.resetHeight : ToolbarLayout.height
        let edgeGap = fullscreen ? 0 : ToolbarLayout.edgeGap
        let top = reserveToolbar && atTop ? toolbarHeight + ToolbarLayout.topGap : edgeGap
        let bottom = reserveToolbar && !atTop && !(isActive && floatsAboveSiteBar)
            ? toolbarHeight + ToolbarLayout.bottomGap : edgeGap
        let horizontal = viewportSize.width > viewportSize.height ? edgeGap : 0
        let fade: Animation? = reduceMotion ? nil : .easeOut(duration: 0.24)

        return ZStack {
            if showsStartPage && showStartPageContent {
                IOSStartPageView(
                    library: session.library,
                    openBookmark: tab.visit,
                    openSettings: { showingSettings = true },
                    showBackground: false,
                    bookmarksOpacity: startPageBookmarksVisible ? 1 : 0
                )
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
            WebView(tab.page)
                .background {
                    WebViewTuning(
                        zoomPercent: tab.zoomPercent,
                        isStartPage: tab.isOnStartPage,
                        highRefreshRate: HighRefreshRate.pageRenderingUnlocked(
                            setting: session.library.highRefreshRateEnabled,
                            turboMode: session.library.turboModeEnabled,
                            url: tab.page.url
                        ),
                        resetZoomTrigger: tab.resetZoomTrigger,
                        contentController: tab.contentController,
                        onZoomScaleChanged: { scale in
                            if abs(tab.webZoomScale - scale) > 0.01 {
                                withAnimation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.16)) {
                                    tab.webZoomScale = scale
                                }
                            }
                        }
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .webViewElementFullscreenBehavior(.enabled)
                .webViewBackForwardNavigationGestures(.enabled)
                .webViewOnScrollGeometryChange(for: ToolbarScrollState.self, of: {
                    ToolbarScrollState($0)
                }) { old, new in
                    if let canFloat = new.canFloat, tab.hasRoomForFloatingToolbar != canFloat {
                        tab.hasRoomForFloatingToolbar = canFloat
                    }
                    let previous = old.step
                    let current = new.step
                    guard session.active === tab, !editingAddress, !tab.page.isLoading else { return }
                    if toolbarHidden && current != previous {
                        animateControls {
                            toolbarHidden = false
                            toolbarExpanded = current < previous
                        }
                        return
                    }
                    guard !tabStripPinned else { return }
                    if current > previous && current > 3 && toolbarExpanded {
                        animateControls { toolbarExpanded = false }
                    } else if (current + 1 < previous || current <= 1) && !toolbarExpanded {
                        animateControls { toolbarExpanded = true }
                    }
                }
                .onGeometryChange(for: CGSize.self, of: \.size) {
                    tab.transition.viewport = CGRect(origin: .zero, size: $0)
                }
                .onDisappear { tab.transition.viewport = .zero }
                // Give WebKit the actual usable rectangle from the first layout. Changing
                // obscuredContentInsets after navigation can leave the document scrolled
                // under the status bar, especially when switching between loaded tabs.
                .clipped()
                .padding(.horizontal, horizontal)
                .padding(.top, top)
                .padding(.bottom, bottom)
                .ignoresSafeArea(.container, edges: fullscreen ? .all : [])
                .background(Color(uiColor: .systemBackground).ignoresSafeArea())
                .opacity(showsStartPage ? 0 : 1)
                .allowsHitTesting(!showsStartPage && cover == nil)
                .accessibilityHidden(showsStartPage || cover != nil)
                .zIndex(1)
            if case .webpage(let image) = cover {
                Image(platformImage: image)
                    .resizable()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, horizontal)
                    .padding(.top, top)
                    .padding(.bottom, bottom)
                    .ignoresSafeArea(.container, edges: fullscreen ? .all : [])
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(2)
            }
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onEnded { value in
                    guard session.active === tab, !tab.isOnStartPage,
                          tab.page.fullscreenState == .notInFullscreen,
                          !isTabSwiping,
                          !isLiftingPage,
                          tab.webZoomScale <= 1.05 else { return }
                    if isFullscreenMode {
                        if value.magnification < 0.78 || value.magnification > 1.22 {
                            fullscreenHapticTick += 1
                            animateControls {
                                isFullscreenMode = false
                                toolbarHidden = false
                            }
                        }
                    } else if value.magnification < 0.72 {
                        fullscreenHapticTick += 1
                        animateControls {
                            isFullscreenMode = true
                            toolbarHidden = true
                            editingAddress = false
                        }
                    }
                }
        )
        .animation(cover == nil ? fade : nil, value: cover == nil)
    }

    @ViewBuilder
    private func tabSlidePreview(for tab: BrowserTab) -> some View {
        if tab.isOnStartPage {
            IOSStartPageView(
                library: session.library,
                openBookmark: { _ in },
                openSettings: {},
                showBackground: false
            )
        } else if let thumbnail = tab.thumbnail {
            Image(platformImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .ignoresSafeArea()
                .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        } else {
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                VStack(spacing: 8) {
                    Image(systemName: "globe")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(tab.siteName ?? tab.displayTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func floatingToolbarOverlay(for tab: BrowserTab) -> some View {
        let extraBottom = floatsAboveSiteBar ? siteBottomBarHeight : 0
        return ZStack(alignment: .bottom) {
            IOSDraggableToolbar(
                dockAtTop: effectiveDockAtTop,
                isExpanded: toolbarVisibleExpanded,
                useCompactWidth: !toolbarVisibleExpanded || (tab.isOnStartPage && !isAddressInputActive),
                compactTabCount: session.tabs.count,
                isZoomResetMode: isPageZoomed && !isAddressInputActive,
                extraBottomOffset: extraBottom,
                isHidden: toolbarIsHidden,
                canSwipeTabs: !isSettlingTabSwipe && !isAddressInputActive && !isPageZoomed && session.tabs.count > 1,
                canDragVertically: !isSettlingTabSwipe && !isAddressInputActive && !isPageZoomed,
                canLongPress: !isAddressInputActive && !isPageZoomed,
                reduceMotion: reduceMotion,
                reduceTransparency: reduceTransparency,
                contrast: contrast,
                onTabSwipeStart: {
                    session.active.captureThumbnail()
                    isTabSwiping = true
                },
                onTabSwipeChanged: { translation in
                    let dx = translation.sign == .minus
                        ? min(0, translation + 12) : max(0, translation - 12)
                    let idx = activeTabIndex
                    if (dx > 0 && idx == 0) || (dx < 0 && idx + 1 >= session.tabs.count) {
                        tabSwipeOffset = dx * 0.22
                    } else {
                        tabSwipeOffset = dx
                    }
                },
                onTabSwipeEnded: { dx, predictedDx in
                    let width = max(300, viewportSize.width)
                    let idx = activeTabIndex
                    let commitNext = (dx < -width * 0.26 || predictedDx < -width * 0.42) && idx + 1 < session.tabs.count
                    let commitPrev = (dx > width * 0.26 || predictedDx > width * 0.42) && idx > 0
                    if commitNext || commitPrev {
                        let targetTab = session.tabs[commitNext ? idx + 1 : idx - 1]
                        let targetX = commitNext ? -(width + 18) : (width + 18)
                        tabSwipeHapticTick += 1
                        isSettlingTabSwipe = true
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
                            tabSwipeOffset = targetX
                        } completion: {
                            if session.active === tab, session.tabs.contains(where: { $0 === targetTab }) {
                                session.select(targetTab)
                                toolbarHidden = false
                                toolbarExpanded = true
                            }
                            tabSwipeOffset = 0
                            isTabSwiping = false
                            isSettlingTabSwipe = false
                        }
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.14)) {
                            tabSwipeOffset = 0
                        }
                        isTabSwiping = false
                    }
                },
                onVerticalLiftChanged: { dy in
                    if dy < 0 {
                        let canClose = !session.active.isOnStartPage || session.tabs.count > 1
                        let lift = min(0, dy + 12)
                        pageLiftOffset = canClose ? lift * 0.92 : lift * 0.22
                    } else if pageLiftOffset != 0 {
                        pageLiftOffset = 0
                    }
                },
                onVerticalLiftEnded: { translationY, predictedEndY in
                    let canClose = !session.active.isOnStartPage || session.tabs.count > 1
                    let closeThreshold = max(150, viewportSize.height * 0.24)
                    let flingThreshold = max(260, viewportSize.height * 0.44)
                    let shouldClose = canClose && (translationY < -closeThreshold || predictedEndY < -flingThreshold)
                    if shouldClose {
                        closeTabHapticTick += 1
                        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.24)) {
                            isDismissingTabFlyOff = true
                            pageLiftOffset = -(viewportSize.height + 180)
                        }
                        let closingToStartPage = session.tabs.count <= 1
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(reduceMotion ? 10 : 240))
                            if closingToStartPage {
                                startPageBookmarksVisible = false
                            }
                            session.close(session.active)
                            isDismissingTabFlyOff = false
                            pageLiftOffset = 0
                            toolbarHidden = false
                            isFullscreenMode = false
                            toolbarExpanded = true
                            if closingToStartPage {
                                await Task.yield()
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.34)) {
                                    startPageBookmarksVisible = true
                                }
                            }
                        }
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14)) {
                            pageLiftOffset = 0
                        }
                    }
                },
                onSwipeDownHideToolbar: {
                    guard !tabStripPinned else { return }
                    animateControls { toolbarHidden = true }
                },
                onLongPressTabGrid: {
                    tabGridHapticTick += 1
                    session.active.captureThumbnail()
                    showingTabGrid = true
                }
            ) {
                ZStack {
                    if isPageZoomed && !isAddressInputActive {
                        Button {
                            resetPageZoom(for: tab)
                        } label: {
                            Text("Reset")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 20)
                                .frame(minHeight: 44)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reset zoom")
                        .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.88)))
                    } else if toolbarVisibleExpanded {
                        expandedControls(for: tab)
                            .transition(.opacity)
                    } else {
                        compactControls(for: tab)
                            .transition(.opacity)
                    }
                }
            }

            if toolbarIsHidden {
                Color.clear
                    .frame(height: 24)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 8)
                            .onEnded { value in
                                if value.translation.height < -10 {
                                    animateControls {
                                        toolbarHidden = false
                                        isFullscreenMode = false
                                    }
                                }
                            }
                    )
                    .onTapGesture {
                        animateControls {
                            toolbarHidden = false
                            isFullscreenMode = false
                        }
                    }
                    .accessibilityLabel("Show browser toolbar")
            }
        }
    }

    private func resetPageZoom(for tab: BrowserTab) {
        closeTabHapticTick += 1
        tab.setZoom(100)
        tab.resetZoomTrigger += 1
        withAnimation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.16)) {
            tab.webZoomScale = 1.0
        }
    }

    private func beginAddressSearch(for tab: BrowserTab) {
        address = ""
        animateControls {
            showingAddressSearch = true
            toolbarExpanded = true
            isFullscreenMode = false
            toolbarHidden = false
        }
        Task { @MainActor in
            await Task.yield()
            editingAddress = true
        }
    }

    private func dismissAddressSearch(for tab: BrowserTab) {
        editingAddress = false
        animateControls {
            showingAddressSearch = false
        }
        address = tab.address
    }

    private func siteBrandTint(for tab: BrowserTab) -> Color? {
        guard session.library.siteToolbarTintEnabled, !tab.isOnStartPage else { return nil }
        return SiteBrandTintStore.shared.tintColor(for: tab.page.url, pageThemeColor: tab.page.themeColor)
    }

    private func expandedControls(for tab: BrowserTab) -> some View {
        let isInsecure = !tab.address.isEmpty && !tab.page.hasOnlySecureContent
            && (tab.page.url?.scheme?.lowercased() == "http" || !tab.page.isLoading)
        let showSearchInput = isAddressInputActive || tab.isOnStartPage
        let siteTint = showSearchInput ? nil : siteBrandTint(for: tab)
        let iconSymbol = (showSearchInput || tab.address.isEmpty) ? "magnifyingglass" : (isInsecure ? "exclamationmark.triangle" : "lock")
        let iconColor: Color = (!showSearchInput && isInsecure) ? .orange : (siteTint?.opacity(0.88) ?? .secondary)

        return HStack(spacing: 4) {
            if !isAddressInputActive && !tab.isOnStartPage {
                iconButton("chevron.left", "Back", disabled: tab.page.backForwardList[-1] == nil) {
                    tab.move(-1)
                }
                if tab.page.backForwardList[1] != nil {
                    iconButton("chevron.right", "Forward") {
                        tab.move(1)
                    }
                }
            }

            HStack(spacing: 6) {
                if showSearchInput {
                    Image(systemName: iconSymbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .accessibilityHidden(true)

                    TextField(tab.isOnStartPage && !isAddressInputActive ? "Search" : "Search or enter URL", text: $address)
                        .font(.system(size: 15))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.webSearch)
                        .submitLabel(.go)
                        .focused($editingAddress)
                        .accessibilityLabel("Address and search, \(tab.displayTitle)")
                        .onSubmit {
                            guard let url = BrowserSession.destination(for: address) else { return }
                            dismissAddressSearch(for: tab)
                            tab.visit(url)
                        }
                } else {
                    Button {
                        beginAddressSearch(for: tab)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: iconSymbol)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(iconColor)
                                .accessibilityLabel(isInsecure ? "Connection is not secure" : "")
                                .accessibilityHidden(!isInsecure)
                            Text(tab.siteName ?? tab.displayTitle)
                                .font(.system(size: 15, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search or enter URL, \(tab.displayTitle)")
                }

                if isAddressInputActive {
                    if !address.isEmpty {
                        Button {
                            address = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Clear address")
                    }
                    Button("Cancel") {
                        dismissAddressSearch(for: tab)
                    }
                    .font(.system(size: 14, weight: .medium))
                } else if !tab.isOnStartPage {
                    iconButton(tab.page.isLoading ? "xmark" : "arrow.clockwise",
                               tab.page.isLoading ? "Stop Loading" : "Reload", width: 28) {
                        tab.reloadOrStop()
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background {
                if let siteTint {
                    SiteLiquidGlassPillBackground(
                        tint: siteTint,
                        colorScheme: colorScheme,
                        reduceTransparency: reduceTransparency,
                        contrast: contrast
                    )
                } else {
                    Capsule().fill(.primary.opacity(0.07))
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.30), value: tab.address)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: session.library.siteToolbarTintEnabled)
            .overlay(alignment: .bottom) {
                AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 1)
            }

            if !isAddressInputActive {
                if !tab.isOnStartPage || session.tabs.count > 1 {
                    Button {
                        session.active.captureThumbnail()
                        showingTabGrid = true
                    } label: {
                        Text("\(session.tabs.count)")
                            .font(.system(size: 12, weight: .bold))
                            .monospacedDigit()
                            .frame(minWidth: 22, minHeight: 22)
                            .padding(.horizontal, 4)
                            .overlay {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(.primary.opacity(0.65), lineWidth: 1.5)
                            }
                            .frame(width: 34, height: 34)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("browserViewport")) }) { frame in
                        if !frame.isEmpty { tabsButtonFrame = frame }
                    }
                    .accessibilityLabel("\(session.tabs.count) open tabs")
                }

                iconButton("plus", "New Tab", width: 30, action: openNewTab)

                toolbarMenu(for: tab)
            }
        }
        .padding(.horizontal, 8)
    }

    private func compactTabTitle(for tab: BrowserTab) -> String {
        if let site = tab.siteName, !site.isEmpty { return site }
        if tab.isOnStartPage { return "Start" }
        return tab.page.title.isEmpty ? "Tab" : tab.page.title
    }

    private func compactControls(for tab: BrowserTab) -> some View {
        let showBack = !tab.isOnStartPage
        let showHome = showBack && !tab.isShowingHomepage(session.library.homepage)
        let leftChrome: CGFloat = (showBack ? 36 : 0) + (showHome ? 32 : 0)
        let maxToolbarWidth = viewportSize.width > 0 ? min(360, viewportSize.width - 28) : 360
        let maxStripWidth = max(60, maxToolbarWidth - 82 - leftChrome)
        return HStack(spacing: 4) {
            if showBack {
                iconButton("chevron.left", "Back", disabled: tab.page.backForwardList[-1] == nil) {
                    tab.move(-1)
                }
                if showHome {
                    iconButton("house", "Home", width: 28) {
                        animateControls {
                            session.goHome()
                            toolbarExpanded = true
                        }
                    }
                }
            }
            if session.tabs.count >= 2 {
                ScrollViewReader { scroll in
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(session.tabs) { slotTab in
                                let isActive = slotTab === session.active
                                let slotTint = isActive ? siteBrandTint(for: slotTab) : nil
                                Button {
                                    if isActive {
                                        animateControls { toolbarExpanded = true }
                                    } else {
                                        animateControls { session.select(slotTab) }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        if isActive {
                                            Image(systemName: slotTab.isOnStartPage ? "magnifyingglass" : "globe")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(slotTint?.opacity(0.92) ?? .secondary)
                                        }
                                        Text(compactTabTitle(for: slotTab))
                                            .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                                            .foregroundStyle(isActive ? .primary : .secondary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    .padding(.horizontal, 9)
                                    .frame(minWidth: 48, maxWidth: 108, minHeight: 28)
                                    .background {
                                        if let slotTint {
                                            SiteLiquidGlassPillBackground(
                                                tint: slotTint,
                                                colorScheme: colorScheme,
                                                reduceTransparency: reduceTransparency,
                                                contrast: contrast
                                            )
                                        } else {
                                            Capsule().fill(
                                                isActive
                                                    ? Color.blue.opacity(contrast == .increased ? 0.26 : 0.18)
                                                    : Color.primary.opacity(contrast == .increased ? 0.12 : 0.06)
                                            )
                                        }
                                    }
                                    .overlay {
                                        if contrast == .increased && slotTint == nil {
                                            Capsule().strokeBorder(.primary.opacity(isActive ? 0.55 : 0.30), lineWidth: 1)
                                        }
                                    }
                                    .overlay(alignment: .bottom) {
                                        if isActive {
                                            AddressLoadingGlow(waiting: slotTab.transition.awaitingPresentation)
                                                .padding(.horizontal, 8)
                                                .padding(.bottom, 1)
                                        }
                                    }
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(isActive ? "Expand toolbar, \(slotTab.displayTitle)" : "Switch to \(slotTab.displayTitle)")
                                .accessibilityValue(isActive && slotTab.transition.awaitingPresentation ? "Loading" : "")
                                .id(slotTab.id)
                            }
                        }
                        .frame(height: 34)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                            if width > 0 { compactStripWidth = width }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: compactStripWidth > 0 ? min(compactStripWidth, maxStripWidth) : min(160, maxStripWidth))
                    .onChange(of: session.active.id, initial: true) { _, activeID in
                        animateControls { scroll.scrollTo(activeID) }
                    }
                }
            } else {
                let siteTint = siteBrandTint(for: tab)
                Button {
                    animateControls { toolbarExpanded = true }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.isOnStartPage ? "magnifyingglass" : "globe")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(siteTint?.opacity(0.92) ?? .secondary)
                        Text(tab.siteName ?? "Search")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, siteTint != nil ? 12 : 0)
                    .frame(maxWidth: .infinity, minHeight: 30)
                    .background {
                        if let siteTint {
                            SiteLiquidGlassPillBackground(
                                tint: siteTint,
                                colorScheme: colorScheme,
                                reduceTransparency: reduceTransparency,
                                contrast: contrast
                            )
                        }
                    }
                    .padding(.horizontal, siteTint != nil ? 2 : 0)
                    .frame(minHeight: 34)
                    .contentShape(Capsule())
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.30), value: tab.address)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: session.library.siteToolbarTintEnabled)
                .buttonStyle(.plain)
                .accessibilityLabel("Expand toolbar, \(tab.displayTitle)")
                .accessibilityValue(tab.transition.awaitingPresentation ? "Loading" : "")
                .overlay(alignment: .bottom) {
                    AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)
                }
            }

            iconButton("plus", "New Tab", width: 28, action: openNewTab)

            toolbarMenu(for: tab)
        }
        .padding(.horizontal, 8)
    }

    private func toolbarMenu(for tab: BrowserTab) -> some View {
        let canBookmark = tab.page.url.flatMap { BrowserLibrary.webURL($0.absoluteString) } != nil
        return Menu {
            Button("New Tab", systemImage: "plus") { openNewTab() }
            Button("Home", systemImage: "house") {
                animateControls {
                    session.goHome()
                    toolbarExpanded = true
                }
            }
            Button("Start Page", systemImage: "square.grid.2x2") {
                animateControls {
                    tab.showStartPage()
                    toolbarExpanded = true
                }
            }
            if canBookmark, let url = tab.page.url {
                Button("Bookmark This Page", systemImage: "bookmark") {
                    session.library.addBookmark(title: tab.displayTitle, url: url)
                }
            }

            if !tab.isOnStartPage {
                Divider()
                if let host = tab.page.url?.host() {
                    let paused = ShieldEngine.shared.isPaused(host: host)
                    Button(
                        paused
                            ? "Remove Website from Whitelist"
                            : "Add Website to Whitelist",
                        systemImage: paused ? "shield.slash" : "shield.lefthalf.filled"
                    ) {
                        Task { @MainActor in
                            await ShieldEngine.shared.togglePauseAndApply(for: host)
                            session.syncShieldRules()
                            tab.reloadOrStop()
                        }
                    }
                }
                Menu("Zoom (\(tab.zoomPercent)%)", systemImage: "plus.magnifyingglass") {
                    Button("Zoom In", systemImage: "plus.magnifyingglass") {
                        tab.setZoom(tab.zoomPercent + 10)
                    }
                    .disabled(tab.zoomPercent >= 200)
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") {
                        tab.setZoom(tab.zoomPercent - 10)
                    }
                    .disabled(tab.zoomPercent <= 50)
                    Button("Actual Size (100%)", systemImage: "1.magnifyingglass") {
                        tab.setZoom(100)
                    }
                    .disabled(tab.zoomPercent == 100)
                }
                Button("Find on Page…", systemImage: "doc.text.magnifyingglass") {
                    openIOSFindBar()
                }
                Button(showingWebRenBird ? "Dismiss Ren" : "Ren", systemImage: "bird") {
                    toggleIOSWebRenBird(for: tab)
                }
            }

            Button {
                session.library.adaptiveDarkModeEnabled.toggle()
            } label: {
                Label(
                    "Adaptive Dark Mode: \(session.library.adaptiveDarkModeEnabled ? "On" : "Off")",
                    systemImage: "circle.lefthalf.filled"
                )
            }

            Divider()
            if siteBottomBarHeight > 0 && !tab.isOnStartPage {
                Label("Site Bottom Bar Detected", systemImage: "menubar.dock.rectangle")
            }
            Button(toolbarAtTop ? "Move Toolbar to Bottom" : "Move Toolbar to Top",
                   systemImage: toolbarAtTop ? "arrow.down.to.line" : "arrow.up.to.line") {
                animateControls { toolbarAtTop.toggle() }
            }
            Button("Settings", systemImage: "gearshape") {
                showingSettings = true
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
                .contentShape(.rect)
        }
        .accessibilityLabel("Browser menu")
    }

    private func iconButton(_ symbol: String, _ label: String, disabled: Bool = false,
                            width: CGFloat = 34, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: width < 30 ? 12 : 14, weight: .semibold))
                .frame(width: width, height: 34)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(label)
    }

    private func openNewTab() {
        animateControls {
            session.newTab()
            toolbarExpanded = true
        }
    }

    private func minimizeActiveTab() {
        let target = session.active
        guard !target.isOnStartPage else { return }
        minimizeTask?.cancel()

        guard !reduceMotion, viewportSize.width > 0, viewportSize.height > 0 else {
            animateControls {
                session.minimizeToTabBar(target)
                toolbarExpanded = true
            }
            return
        }

        let size = viewportSize
        let startScale: CGFloat = 0.86
        let startRect = CGRect(
            x: (size.width * (1 - startScale)) / 2,
            y: (size.height * (1 - startScale)) / 2,
            width: size.width * startScale,
            height: size.height * startScale
        )

        minimizingFlight = MinimizingTabFlight(
            tabID: target.id,
            title: target.displayTitle,
            image: target.thumbnail,
            startRect: startRect,
            startCornerRadius: 20,
            tileCornerRadius: 10
        )
        session.minimizeToTabBar(target)
        animateControls { toolbarExpanded = true }

        minimizeTask = Task {
            await Task.yield()
            let fallbackRect = CGRect(x: size.width - 96, y: size.height - 48, width: 34, height: 34)
            launchMinimizeFlight(for: target.id, to: tabsButtonFrame.isEmpty ? fallbackRect : tabsButtonFrame)

            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            if minimizingFlight?.tabID == target.id {
                minimizingFlight = nil
            }
        }
    }

    private func launchMinimizeFlight(for tabID: UUID, to frame: CGRect) {
        guard let flight = minimizingFlight, flight.tabID == tabID, !flight.landed else { return }
        withAnimation(.spring(duration: 0.42, bounce: 0.12)) {
            minimizingFlight?.targetRect = frame
            minimizingFlight?.landed = true
        }
        minimizeTask?.cancel()
        minimizeTask = Task {
            try? await Task.sleep(for: .milliseconds(460))
            guard !Task.isCancelled else { return }
            if minimizingFlight?.tabID == tabID {
                minimizingFlight = nil
            }
        }
    }

    private func animateControls(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.12), action)
    }

    private func openIOSFindBar() {
        guard !session.active.isOnStartPage else { return }
        editingAddress = false
        animateControls { showingFindBar = true }
        Task { @MainActor in
            await Task.yield()
            findFocused = true
        }
    }

    private func toggleIOSWebRenBird(for tab: BrowserTab) {
        if showingWebRenBird {
            showingWebRenBird = false
            webRenPerches = []
            return
        }
        guard !tab.isOnStartPage, viewportSize.width > 0, viewportSize.height > 0 else { return }
        Task { @MainActor in
            let perches = await RenBirdWebPerches.scan(
                page: tab.page,
                viewportSize: viewportSize,
                toolbarTopY: viewportSize.height - 60
            )
            webRenPerches = perches
            showingWebRenBird = true
        }
    }

    private func closeIOSFindBar(for tab: BrowserTab) {
        tab.clearFind()
        findFocused = false
        findQuery = ""
        findCurrent = 0
        findTotal = 0
        animateControls { showingFindBar = false }
    }

    private func stepIOSFind(in tab: BrowserTab, forward: Bool) {
        guard !findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { @MainActor in
            let result = await tab.stepFind(forward: forward)
            findCurrent = result.current
            findTotal = result.total
        }
    }

    private func iosFindBar(for tab: BrowserTab) -> some View {
        let bar = HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField("Find on page", text: $findQuery)
                .font(.system(size: 15))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($findFocused)
                .onSubmit { stepIOSFind(in: tab, forward: true) }
                .task(id: findQuery) {
                    let trimmed = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        tab.clearFind()
                        findCurrent = 0
                        findTotal = 0
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(70))
                    guard !Task.isCancelled else { return }
                    let result = await tab.findInPage(trimmed)
                    guard !Task.isCancelled else { return }
                    findCurrent = result.current
                    findTotal = result.total
                }

            if !findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(findTotal > 0 ? "\(findCurrent)/\(findTotal)" : "0")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            iconButton("chevron.up", "Previous Match", disabled: findTotal == 0, width: 26) {
                stepIOSFind(in: tab, forward: false)
            }
            iconButton("chevron.down", "Next Match", disabled: findTotal == 0, width: 26) {
                stepIOSFind(in: tab, forward: true)
            }
            iconButton("xmark", "Close Find", width: 26) {
                closeIOSFindBar(for: tab)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)

        return Group {
            if reduceTransparency || contrast == .increased {
                bar
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                    .overlay { Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.78 : 0.24)) }
            } else {
                bar.glassEffect(.regular.interactive(), in: .capsule)
            }
        }
    }

    private func downloadToast(_ record: DownloadRecord) -> some View {
        let toast = HStack(spacing: 8) {
            switch record.status {
            case .downloading:
                ProgressView()
                Text("Downloading \(record.filename)…")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            case .completed(let url):
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.green)
                Text(record.filename)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                ShareLink(item: url) {
                    Text("Save")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Download failed: \(message)")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            Button {
                session.downloader.dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)

        return Group {
            if reduceTransparency || contrast == .increased {
                toast
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                    .overlay { Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.78 : 0.24)) }
            } else {
                toast.glassEffect(.regular.interactive(), in: .capsule)
            }
        }
    }
}

private struct IOSDraggableToolbar<Content: View>: View {
    let dockAtTop: Bool
    let isExpanded: Bool
    let useCompactWidth: Bool
    let compactTabCount: Int
    let isZoomResetMode: Bool
    let extraBottomOffset: CGFloat
    let isHidden: Bool
    let canSwipeTabs: Bool
    let canDragVertically: Bool
    let canLongPress: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    let onTabSwipeStart: () -> Void
    let onTabSwipeChanged: (CGFloat) -> Void
    let onTabSwipeEnded: (CGFloat, CGFloat) -> Void
    let onVerticalLiftChanged: (CGFloat) -> Void
    let onVerticalLiftEnded: (CGFloat, CGFloat) -> Void
    let onSwipeDownHideToolbar: () -> Void
    let onLongPressTabGrid: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var verticalDragOffset: CGFloat = 0
    @State private var gestureMode: ToolbarGestureMode = .undecided
    @State private var longPressTriggered = false

    private var flickProgress: CGFloat {
        min(1, max(0, -verticalDragOffset / 120))
    }

    private var hideDragProgress: CGFloat {
        min(1, max(0, verticalDragOffset / 60))
    }

    var body: some View {
        let drag = DragGesture(minimumDistance: 10)
            .onChanged { value in
                handleDragChanged(value)
            }
            .onEnded { value in
                handleDragEnded(value)
            }

        let longPress = LongPressGesture(minimumDuration: 0.35)
            .onEnded { _ in
                guard canLongPress, gestureMode == .undecided else { return }
                longPressTriggered = true
                onLongPressTabGrid()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    longPressTriggered = false
                }
            }

        VStack {
            if !dockAtTop { Spacer(minLength: 0) }
            surface {
                content()
                    .allowsHitTesting(gestureMode == .undecided && !longPressTriggered)
                    .clipped()
            }
            .frame(maxWidth: (isZoomResetMode || (useCompactWidth && compactTabCount >= 2)) ? nil : (useCompactWidth ? 250 : 540))
            .contentShape(Capsule())
            .highPriorityGesture(drag)
            .highPriorityGesture(longPress)
            .padding(.horizontal, 14)
            .padding(.top, dockAtTop ? ToolbarLayout.topGap : 0)
            .padding(.bottom, dockAtTop ? 0 : (ToolbarLayout.bottomGap + extraBottomOffset))
            .scaleEffect(1 - flickProgress * 0.05)
            .opacity(isHidden ? 0 : (1 - flickProgress * 0.55 - hideDragProgress * 0.4))
            .offset(y: isHidden ? (dockAtTop ? -100 : 110) : max(-44, verticalDragOffset))
            .allowsHitTesting(!isHidden)
            if dockAtTop { Spacer(minLength: 0) }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.16), value: isZoomResetMode)
        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14), value: useCompactWidth)
        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14), value: compactTabCount)
        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14), value: isExpanded)
        .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.08), value: isHidden)
        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.12), value: dockAtTop)
        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.12), value: extraBottomOffset)
    }

    @ViewBuilder
    private func surface<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        let pillHeight = isZoomResetMode ? ToolbarLayout.resetHeight : ToolbarLayout.height
        if reduceTransparency || contrast == .increased {
            inner()
                .frame(height: pillHeight)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.78 : 0.24))
                }
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        } else {
            inner()
                .frame(height: pillHeight)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        let dx = value.translation.width
        let dy = value.translation.height

        if gestureMode == .undecided {
            if canSwipeTabs && abs(dx) >= 12 && abs(dx) > abs(dy) * 1.3 {
                gestureMode = .tabSwipe
                onTabSwipeStart()
            } else if canDragVertically && abs(dy) >= 12 && abs(dy) > abs(dx) * 1.3 {
                gestureMode = .verticalDrag
            }
        }

        switch gestureMode {
        case .tabSwipe:
            onTabSwipeChanged(dx)
        case .verticalDrag:
            if dy < 0 {
                verticalDragOffset = dy * 0.25
                onVerticalLiftChanged(dy)
            } else {
                verticalDragOffset = min(90, dy * 0.65)
                onVerticalLiftChanged(0)
            }
        case .undecided:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        let mode = gestureMode
        gestureMode = .undecided

        switch mode {
        case .tabSwipe:
            onTabSwipeEnded(value.translation.width, value.predictedEndTranslation.width)
        case .verticalDrag:
            let shouldHide = value.translation.height > 40 || value.predictedEndTranslation.height > 85
            withAnimation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.12)) {
                verticalDragOffset = 0
            }
            if value.translation.height < 0 {
                onVerticalLiftEnded(value.translation.height, value.predictedEndTranslation.height)
            } else {
                onVerticalLiftChanged(0)
                if shouldHide {
                    onSwipeDownHideToolbar()
                }
            }
        case .undecided:
            verticalDragOffset = 0
        }
    }
}
