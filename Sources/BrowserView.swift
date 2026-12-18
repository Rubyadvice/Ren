import AppKit
import SwiftUI
import WebKit

private struct AddressFocusRequest: Equatable {
    let id = UUID()
    let tabID: UUID
    let selectAll: Bool
}

private struct TabSwitcherState: Equatable {
    var anchorIndex: Int
    var offset: Int
}

private struct TabTearOffState: Equatable {
    let tabID: UUID
    let title: String
    let subtitle: String
    let startCenter: CGPoint
    var currentLocation: CGPoint
    let pillWidth: CGFloat
    var isDetached: Bool = false
    var isSettling: Bool = false
    var isCommitting: Bool = false
}

struct BrowserView: View {
    @State private var session: BrowserSession
    @State private var detachedToken: UUID?
    @State private var detachedPlacement: DetachedWindowPlacement?
    @State private var address = ""
    @State private var showsControls = true
    @State private var toolbarExpanded = true
    @State private var pointerOverToolbar: Bool?
    @State private var toolbarAnchor = FloatingToolbarLayout.bottomCenter
    @State private var compactStripWidth: CGFloat = 0
    @State private var requestedAddressFocus: AddressFocusRequest?
    @State private var tabSwitcher: TabSwitcherState?
    @State private var tearOff: TabTearOffState?
    @State private var tearOffTab: BrowserTab?
    @State private var tearOffTask: Task<Void, Never>?
    @State private var pinchProgress: CGFloat = 0
    @State private var viewportSize: CGSize = .zero
    @State private var tabBarFrames: [UUID: CGRect] = [:]
    @State private var minimizingFlight: MinimizingTabFlight?
    @State private var minimizeTask: Task<Void, Never>?
    @State private var pinchSnapshot: PlatformImage?
    @State private var pinchSnapshotTask: Task<Void, Never>?
    @State private var splitRatio: CGFloat = 0.5
    @State private var showingTabOverview = false
    @State private var showingFindBar = false
    @State private var showingWebRenBird = false
    @State private var webRenPerches: [RenBirdPerchTarget] = []
    @State private var findQuery = ""
    @State private var findCurrent = 0
    @State private var findTotal = 0
    @FocusState private var editingTabID: UUID?
    @FocusState private var findFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(library: BrowserLibrary, detachedToken: UUID? = nil) {
        if let detachedToken, let resolved = DetachedTabHandoff.shared.resolve(token: detachedToken, library: library) {
            _session = State(initialValue: resolved.session)
            _detachedToken = State(initialValue: detachedToken)
            _detachedPlacement = State(initialValue: resolved.placement)
        } else {
            _session = State(initialValue: BrowserSession(library: library))
            _detachedToken = State(initialValue: nil)
            _detachedPlacement = State(initialValue: nil)
        }
    }

    private var tabStripPinned: Bool {
        if case .startPage = session.active.transition.cover { return false }
        return session.active.isOnStartPage || session.active.isShowingHomepage(session.library.homepage)
    }

    private var tabStripVisible: Bool {
        tabStripPinned || toolbarExpanded || editingTabID != nil || showingTabOverview
    }

    var body: some View {
        let tab = session.active
        let actions = commandActions(for: tab)
        let content = mainWorkspace(for: tab)
            .overlay(alignment: .top) {
                if tab.page.fullscreenState == .notInFullscreen { windowDragArea }
            }
            .overlay {
                HoverWindowControls(videoFullscreen: tab.page.fullscreenState != .notInFullscreen)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 8) {
                    if showingFindBar && !tab.isOnStartPage && tab.page.fullscreenState == .notInFullscreen {
                        findBar(for: tab)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if let download = session.downloader.latest, tab.page.fullscreenState == .notInFullscreen {
                        downloadToast(download)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.top, 16)
                .padding(.trailing, 18)
                .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.08), value: session.downloader.latest)
            }
            .overlay {
                if showingTabOverview && showsControls && tab.page.fullscreenState == .notInFullscreen {
                    let layout = FloatingToolbarLayout(
                        viewport: viewportSize,
                        expanded: tabStripVisible,
                        slotCount: session.tabSlots.count,
                        isStartPage: tab.isOnStartPage && editingTabID == nil
                    )
                    DesktopTabOverviewView(
                        slots: session.tabSlots,
                        activeTab: tab,
                        toolbarCenter: layout.center(for: toolbarAnchor),
                        viewportSize: viewportSize,
                        onSelectSlot: { slot in
                            animateControls {
                                showingTabOverview = false
                                session.selectSlot(slot)
                            }
                        },
                        onCloseSlot: { slot in
                            closeSlotFromOverview(slot)
                        },
                        onNewTab: {
                            showingTabOverview = false
                            openTab()
                        },
                        onDismiss: {
                            animateControls { showingTabOverview = false }
                        }
                    )
                }
            }
            .overlay {
                if showingWebRenBird && !tab.isOnStartPage && tab.page.fullscreenState == .notInFullscreen {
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
                                toolbarTopY: viewportSize.height - 16 - FloatingToolbarLayout.height
                            )
                            webRenPerches = refreshed
                            return refreshed
                        },
                        onPerchChanged: { perchID in
                            RenBirdWebPerches.setTrackedElement(
                                perchID: perchID, on: tab.page, turbo: session.library.turboModeEnabled)
                        }
                    )
                    .id(tab.id)
                    // Turbo Mode: hide the bird during scrolling so it needs no per-frame updates.
                    .opacity(session.library.turboModeEnabled && session.isScrolling ? 0 : 1)
                    .animation(.easeOut(duration: 0.18), value: session.isScrolling)
                }
            }
            .overlay {
                if showsControls && tab.page.fullscreenState == .notInFullscreen { floatingToolbar }
            }
            .overlay {
                if let tearOff, let tearOffTab {
                    tabTearOffPreview(state: tearOff, tab: tearOffTab)
                        .allowsHitTesting(false)
                        .zIndex(20)
                }
            }
            .overlay {
                if let minimizingFlight {
                    MinimizingTabFlightView(flight: minimizingFlight, contrast: contrast)
                }
            }
            .overlay {
                if let tabSwitcher, session.tabSlots.count > 1, tab.page.fullscreenState == .notInFullscreen {
                    TabSwitcherOverlay(
                        slots: session.tabSlots,
                        selectedIndex: tabSwitcher.anchorIndex + tabSwitcher.offset
                    )
                    .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.96)))
                }
            }
            .coordinateSpace(name: "browserViewport")
            .onGeometryChange(for: CGSize.self, of: \.size) { viewportSize = $0 }
            .ignoresSafeArea(.container, edges: .top)
            .frame(minWidth: 660, minHeight: 420)
            .navigationTitle(tab.displayTitle)
        return content
            .background {
                if let placement = detachedPlacement {
                    DetachedWindowPositioner(placement: placement, reduceMotion: reduceMotion) {
                        if let token = detachedToken {
                            DetachedTabHandoff.shared.finish(token: token)
                            detachedToken = nil
                        }
                        detachedPlacement = nil
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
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
            // Scroll start/stop is read inside this modifier so it never re-runs the whole window body.
            .modifier(ToolbarHoverTask(session: session, pointer: pointerOverToolbar) { await updateToolbarHover() })
            .onChange(of: tab.page.fullscreenState) {
                if tab.page.fullscreenState != .notInFullscreen {
                    resetToolbarHover()
                    tabSwitcher = nil
                    showingTabOverview = false
                }
            }
            .onChange(of: tab.id) {
                address = tab.address
                if showingFindBar { closeFindBar(for: tab) }
            }
            .onChange(of: tab.address, initial: true) {
                if editingTabID != tab.id { address = tab.address }
            }
            .onChange(of: tab.page.isLoading) { wasLoading, isLoading in
                if wasLoading && !isLoading && tab.transition.awaitingPresentation {
                    tab.transition.clear()
                }
            }
            .onChange(of: editingTabID) {
                if editingTabID != tab.id { address = tab.address }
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
                get: { session.library.bookmarkError != nil && controlActiveState == .key },
                set: { if !$0 { session.library.bookmarkError = nil } }
            )) {
                Button("OK") { session.library.bookmarkError = nil }
            } message: {
                Text(session.library.bookmarkError ?? "")
            }
            .background { BrowserShortcutMonitor(actions: actions).allowsHitTesting(false) }
            .background {
                TabSwipeMonitor(settings: session.library.tabSwipe,
                                available: session.tabSlots.count > 1 && tab.page.fullscreenState == .notInFullscreen,
                                onScrolling: scrollingChanged, onEvent: handleTabSwipe)
                    .accessibilityHidden(true)
            }
            .background {
                PinchMinimizeMonitor(
                    enabled: !tab.isOnStartPage && tab.page.fullscreenState == .notInFullscreen && tabSwitcher == nil,
                    onBegan: {
                        prewarmPinchSnapshot(for: tab)
                    },
                    onProgress: { progress in
                        if progress == 0 {
                            pinchSnapshotTask?.cancel()
                            pinchSnapshot = nil
                            animateControls { pinchProgress = 0 }
                        } else {
                            pinchProgress = progress
                        }
                    },
                    onMinimize: {
                        minimizeActiveTab()
                    }
                )
                .accessibilityHidden(true)
            }
            .focusedSceneValue(\.browserActions, actions)
    }

    private func mainWorkspace(for tab: BrowserTab) -> some View {
        let primaryTab = session.splitPair?.left ?? tab
        let secondaryTab = session.splitPair?.right
        return GeometryReader { geometry in
            let totalWidth = max(2, geometry.size.width)
            let dividerWidth: CGFloat = secondaryTab == nil ? 0 : 1
            let leftWidth: CGFloat = if secondaryTab != nil {
                max(220, min(totalWidth - 220 - dividerWidth, (totalWidth - dividerWidth) * splitRatio))
            } else {
                totalWidth
            }
            let rightWidth = max(0, totalWidth - dividerWidth - leftWidth)

            ZStack(alignment: .leading) {
                // Keep all tabs mounted in the window hierarchy so background audio/video
                // continues playing uninterrupted when switching tabs.
                ForEach(session.tabs) { candidate in
                    let isLeft = candidate === primaryTab
                    let isRight = candidate === secondaryTab
                    let isVisible = isLeft || isRight
                    let paneWidth = isRight ? rightWidth : (isLeft ? leftWidth : totalWidth)
                    let paneOffsetX: CGFloat = isRight ? (leftWidth + dividerWidth) : 0

                    splitPane(
                        for: candidate,
                        isSplit: secondaryTab != nil && isVisible,
                        isFocused: secondaryTab != nil && session.active === candidate,
                        isVisible: isVisible
                    )
                    .frame(width: paneWidth, height: geometry.size.height)
                    .offset(x: paneOffsetX)
                    .opacity(isVisible ? 1 : 0)
                    .allowsHitTesting(isVisible)
                    .accessibilityHidden(!isVisible)
                    .zIndex(isVisible ? 1 : 0)
                }

                if secondaryTab != nil {
                    splitDivider(totalWidth: totalWidth)
                        .frame(height: geometry.size.height)
                        .offset(x: leftWidth)
                        .zIndex(5)
                }
            }
        }
    }

    private func splitPane(for tab: BrowserTab, isSplit: Bool, isFocused: Bool, isVisible: Bool) -> some View {
        let showsSky = isVisible && (showsStartPage(for: tab) || pinchProgress > 0)
        return pageContent(for: tab, isVisible: isVisible)
            .background {
                // The sky belongs to the pane. Changing its tab only replaces the page above it.
                if isVisible && session.library.weatherSkyBackgroundEnabled {
                    SkyBackgroundView(scene: session.library.weatherSkyScene, isActive: showsSky)
                        .opacity(showsSky ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: showsSky)
                }
            }
            .clipped()
            .overlay(alignment: .top) {
                if isFocused {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.65))
                        .frame(height: 2)
                        .allowsHitTesting(false)
                }
            }
            .background {
                if isSplit {
                    PaneFocusTracker {
                        if session.active !== tab {
                            session.select(tab)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }

    private func splitDivider(totalWidth: CGFloat) -> some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(.rect)
                    .onHover { inside in
                        if inside {
                            NSCursor.resizeLeftRight.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("browserViewport"))
                            .onChanged { value in
                                let next = value.location.x / max(1, totalWidth)
                                splitRatio = min(0.75, max(0.25, next))
                            }
                    )
                    .onTapGesture(count: 2) {
                        animateControls { splitRatio = 0.5 }
                    }
            }
            .zIndex(5)
    }

    private func showsStartPage(for tab: BrowserTab) -> Bool {
        if case .startPage = tab.transition.cover { return true }
        return tab.isOnStartPage
    }

    private func pageContent(for tab: BrowserTab, isVisible: Bool) -> some View {
        let collapsible = isVisible && tabStripVisible && !tabStripPinned
        let cover = tab.transition.cover
        let showsStartPage = showsStartPage(for: tab)
        let fade: Animation? = reduceMotion ? nil : .easeOut(duration: 0.24)

        let duplicateSource: BrowserTab? = {
            guard isVisible, let pair = session.splitPair, pair.right === tab, !pair.left.isOnStartPage,
                  pair.left.page.url != nil else { return nil }
            return pair.left
        }()
        return ZStack {
            if isVisible && (showsStartPage || pinchProgress > 0) {
                StartPageView(
                    library: session.library,
                    duplicateSplitHost: duplicateSource.map { $0.page.url?.host() ?? $0.displayTitle },
                    openBookmark: tab.visit,
                    openBookmarkInBackground: { url in
                        session.openInNewTab(url, activate: false)
                    },
                    onDuplicateSplit: duplicateSource.flatMap { source in
                        source.page.url.map { url in { tab.visit(url) } }
                    }
                )
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
            PageWebView(tab: tab, session: session, collapsible: collapsible, onCollapse: collapseToolbar)
                .clipShape(.rect(cornerRadius: (isVisible && !reduceMotion) ? pinchProgress * 18 : 0))
                .scaleEffect((isVisible && !reduceMotion) ? 1 - pinchProgress * 0.14 : 1)
                .opacity(showsStartPage ? 0 : 1)
                .allowsHitTesting(isVisible && !showsStartPage && cover == nil)
                .accessibilityHidden(!isVisible || showsStartPage || cover != nil)
                .zIndex(1)
            if isVisible, case .webpage(let image) = cover {
                Image(platformImage: image)
                    .resizable()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(2)
            }
        }
        .animation(cover == nil ? fade : nil, value: cover == nil)
    }

    private func commandActions(for tab: BrowserTab) -> BrowserActions {
        let canBookmark = tab.page.url.flatMap { BrowserLibrary.webURL($0.absoluteString) } != nil
        let canUsePageTools = !tab.isOnStartPage
        let toggle: (() -> Void)? = tabStripPinned ? nil : { toggleToolbarExpansion() }
        let canZoomIn = !tab.isOnStartPage && tab.zoomPercent < 200
        let canZoomOut = !tab.isOnStartPage && tab.zoomPercent > 50
        let canResetZoom = !tab.isOnStartPage && tab.zoomPercent != 100
        return BrowserActions(
            state: .init(tabID: tab.id, canToggleToolbar: toggle != nil, canCycleTabs: session.tabSlots.count > 1,
                         canZoomIn: canZoomIn, canZoomOut: canZoomOut, canResetZoom: canResetZoom,
                         canBookmark: canBookmark, canUsePageTools: canUsePageTools,
                         showingFind: showingFindBar),
            focusAddress: focusAddress,
            toggleControls: toggleControls,
            toggleToolbarExpansion: toggle,
            recenterToolbar: recenterToolbar,
            newTab: openTab,
            closeTab: { closeActiveOrSwitcherTab(tab) },
            nextTab: session.tabSlots.count > 1 ? { cycleTab(forward: true) } : nil,
            previousTab: session.tabSlots.count > 1 ? { cycleTab(forward: false) } : nil,
            reload: { tab.reloadOrStop() },
            zoomIn: canZoomIn ? { tab.setZoom(tab.zoomPercent + 10) } : nil,
            zoomOut: canZoomOut ? { tab.setZoom(tab.zoomPercent - 10) } : nil,
            resetZoom: canResetZoom ? { tab.setZoom(100) } : nil,
            openStartPage: { showTabs { tab.showStartPage() } },
            bookmarkPage: canBookmark ? { bookmark(tab) } : nil,
            toggleReaderMode: canUsePageTools ? { tab.toggleReaderMode() } : nil,
            findInPage: canUsePageTools ? { openFindBar() } : nil,
            findNext: showingFindBar ? { stepFind(in: tab, forward: true) } : nil,
            findPrevious: showingFindBar ? { stepFind(in: tab, forward: false) } : nil
        )
    }

    private var floatingToolbar: some View {
        let tab = session.active
        let canBookmark = tab.page.url.flatMap { BrowserLibrary.webURL($0.absoluteString) } != nil
        let canUsePageTools = !tab.isOnStartPage
        return DraggableFloatingToolbar(
            anchor: $toolbarAnchor,
            isExpanded: tabStripVisible,
            isPinned: tabStripPinned,
            isStartPageCompact: tab.isOnStartPage && editingTabID == nil,
            slotCount: session.tabSlots.count,
            tabCount: session.tabs.count,
            isSplitView: session.splitPair != nil,
            showingTabOverview: showingTabOverview,
            canBookmark: canBookmark,
            canUsePageTools: canUsePageTools,
            isReaderMode: tab.isReaderMode,
            showingWebRenBird: showingWebRenBird,
            zoomPercent: tab.zoomPercent,
            adaptiveDarkMode: session.library.adaptiveDarkModeEnabled,
            shieldHost: tab.page.url?.host(),
            shieldPaused: ShieldEngine.shared.isPaused(host: tab.page.url?.host()),
            shieldBlockedCount: tab.shieldTelemetry.totalBlocked,
            shieldAdsBlocked: tab.shieldTelemetry.adsBlocked,
            shieldTrackersBlocked: tab.shieldTelemetry.trackersBlocked,
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            onPointerChange: { pointerOverToolbar = $0 },
            onExitCommand: {
                if showingTabOverview {
                    animateControls { showingTabOverview = false }
                } else {
                    collapseToolbar()
                }
            },
            onToggleTabOverview: toggleTabOverview,
            onNewTab: openTab,
            onSplitView: openSplitView,
            onExitSplitView: { session.exitSplitView() },
            onToggleSiteShield: {
                Task { @MainActor in
                    await ShieldEngine.shared.togglePauseAndApply(for: tab.page.url?.host())
                    session.syncShieldRules()
                    tab.reloadOrStop()
                }
            },
            onBookmark: { bookmark(tab) },
            onToggleReader: { tab.toggleReaderMode() },
            onFind: openFindBar,
            onZoomIn: { tab.setZoom(tab.zoomPercent + 10) },
            onZoomOut: { tab.setZoom(tab.zoomPercent - 10) },
            onResetZoom: { tab.setZoom(100) },
            onToggleAdaptiveDarkMode: { session.library.adaptiveDarkModeEnabled.toggle() },
            onToggleWebRenBird: { toggleWebRenBird(for: tab) },
            onRecenter: recenterToolbar,
            onToggleExpansion: toggleToolbarExpansion
        ) {
            if !tab.isOnStartPage {
                navigationControls
                Divider().frame(height: 16)
            }
            tabStrip
        } compactContent: { maxToolbarWidth in
            compactControls(maxToolbarWidth: maxToolbarWidth)
        }
    }

    private func compactControls(maxToolbarWidth: CGFloat) -> some View {
        let tab = session.active
        let showBack = !tab.isOnStartPage
        let showHome = showBack && !tab.isShowingHomepage(session.library.homepage)
        let leftChrome: CGFloat = (showBack ? 36 : 0) + (showHome ? 32 : 0)
        let maxStripWidth = max(60, maxToolbarWidth - 110 - leftChrome)
        return HStack(spacing: 4) {
            if showBack {
                iconButton("chevron.left", "Back", disabled: tab.page.backForwardList[-1] == nil) {
                    tab.move(-1)
                }
                if showHome {
                    iconButton("house", "Home", width: 28) {
                        showTabs { session.goHome() }
                    }
                }
            }
            if session.tabs.count >= 2 {
                compactTabStrip(maxWidth: maxStripWidth)
            } else {
                let siteTint = siteBrandTint(for: tab)
                Button {
                    setToolbarExpanded(true)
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
                    .padding(.horizontal, siteTint != nil ? 11 : 0)
                    .frame(maxWidth: .infinity, minHeight: 28)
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
                    .frame(minHeight: 32)
                    .contentShape(Capsule())
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.30), value: tab.address)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: session.library.siteToolbarTintEnabled)
                .buttonStyle(.plain)
                .help("Expand toolbar")
                .accessibilityLabel("Expand toolbar, \(tab.displayTitle)")
                .accessibilityValue(tab.transition.awaitingPresentation ? "Loading" : "")
                .overlay(alignment: .bottom) {
                    AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                        .padding(.horizontal, 9)
                        .padding(.bottom, 2)
                }
            }
        }
    }

    private func compactTabTitle(for tab: BrowserTab) -> String {
        if let site = tab.siteName, !site.isEmpty { return site }
        if tab.isOnStartPage { return "Start" }
        return tab.page.title.isEmpty ? "Tab" : tab.page.title
    }

    private func compactTabStrip(maxWidth: CGFloat) -> some View {
        let slots = session.tabSlots
        return ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(slots) { slot in
                        let isActiveSlot = slot.contains(session.active)
                        switch slot {
                        case .single(let tab):
                            compactTabPill(tab, isActive: isActiveSlot)
                                .id(slot.id)
                        case .split(let pair):
                            compactSplitTabPill(pair, isActiveGroup: isActiveSlot)
                                .id(slot.id)
                        }
                    }
                }
                .frame(height: 32)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                    if width > 0 { compactStripWidth = width }
                }
            }
            .scrollIndicators(.hidden)
            .frame(width: compactStripWidth > 0 ? min(compactStripWidth, maxWidth) : min(180, maxWidth))
            .onChange(of: session.active.id, initial: true) { _, _ in
                if let activeSlotID = slots.first(where: { $0.contains(session.active) })?.id {
                    animateControls { scroll.scrollTo(activeSlotID) }
                }
            }
        }
    }

    private func compactTabPill(_ tab: BrowserTab, isActive: Bool) -> some View {
        let title = compactTabTitle(for: tab)
        let siteTint = isActive ? siteBrandTint(for: tab) : nil
        return Button {
            if isActive {
                setToolbarExpanded(true)
            } else {
                animateControls { session.select(tab) }
            }
        } label: {
            HStack(spacing: 4) {
                if isActive {
                    Image(systemName: tab.isOnStartPage ? "magnifyingglass" : "globe")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(siteTint?.opacity(0.92) ?? .secondary)
                }
                Text(title)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 9)
            .frame(minWidth: 50, maxWidth: 112, minHeight: 28)
            .background {
                if let siteTint {
                    SiteLiquidGlassPillBackground(
                        tint: siteTint,
                        colorScheme: colorScheme,
                        reduceTransparency: reduceTransparency,
                        contrast: contrast
                    )
                } else {
                    Capsule().fill(isActive ? activeTabTint : .primary.opacity(contrast == .increased ? 0.12 : 0.06))
                }
            }
            .overlay {
                if contrast == .increased && siteTint == nil {
                    Capsule().strokeBorder(.primary.opacity(isActive ? 0.55 : 0.30), lineWidth: 1)
                }
            }
            .overlay(alignment: .bottom) {
                if isActive {
                    AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(tearOff?.tabID == tab.id ? (tearOff?.isDetached == true ? 0.16 : 0.36) : 1)
        .scaleEffect(tearOff?.tabID == tab.id ? 0.94 : 1)
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: tearOff?.tabID == tab.id)
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: tearOff?.isDetached)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("browserViewport")) }) { frame in
            guard !frame.isEmpty else { return }
            tabBarFrames[tab.id] = frame
        }
        .simultaneousGesture(tabTearOffGesture(for: tab))
        .help(isActive ? "Expand toolbar · Drag out to open in new window" : "\(tab.displayTitle) · Drag out to open in new window")
        .accessibilityLabel(isActive ? "Expand toolbar, \(tab.displayTitle)" : "Switch to \(tab.displayTitle)")
        .accessibilityValue(isActive && tab.transition.awaitingPresentation ? "Loading" : "")
    }

    private func compactSplitTabPill(_ pair: SplitViewPair, isActiveGroup: Bool) -> some View {
        let leftActive = session.active === pair.left
        let rightActive = session.active === pair.right
        let siteTint = isActiveGroup ? siteBrandTint(for: session.active) : nil
        return HStack(spacing: 2) {
            compactSplitPaneButton(pair.left, isActive: leftActive)
            Rectangle()
                .fill(.primary.opacity(0.20))
                .frame(width: 1, height: 12)
            compactSplitPaneButton(pair.right, isActive: rightActive)
        }
        .padding(.horizontal, 5)
        .frame(height: 28)
        .background {
            if let siteTint {
                SiteLiquidGlassPillBackground(
                    tint: siteTint,
                    colorScheme: colorScheme,
                    reduceTransparency: reduceTransparency,
                    contrast: contrast
                )
            } else {
                Capsule().fill(isActiveGroup ? activeTabTint : .primary.opacity(contrast == .increased ? 0.12 : 0.06))
            }
        }
        .overlay {
            if siteTint == nil {
                Capsule().strokeBorder(Color.accentColor.opacity(isActiveGroup ? 0.65 : 0.30), lineWidth: 1)
            }
        }
    }

    private func compactSplitPaneButton(_ tab: BrowserTab, isActive: Bool) -> some View {
        Button {
            if isActive {
                setToolbarExpanded(true)
            } else {
                animateControls { session.select(tab) }
            }
        } label: {
            Text(compactTabTitle(for: tab))
                .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 4)
                .frame(minWidth: 38, maxWidth: 84, minHeight: 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isActive ? "Expand toolbar" : tab.displayTitle)
        .accessibilityLabel(isActive ? "Expand toolbar, \(tab.displayTitle)" : "Switch to \(tab.displayTitle)")
    }

    private var navigationControls: some View {
        HStack(spacing: 1) {
            iconButton("chevron.left", "Back", disabled: session.active.page.backForwardList[-1] == nil) {
                session.active.move(-1)
            }
            iconButton("chevron.right", "Forward", disabled: session.active.page.backForwardList[1] == nil) {
                session.active.move(1)
            }
            iconButton("house", "Home") { showTabs { session.goHome() } }
        }
        .fixedSize()
    }

    private var tabStrip: some View {
        let slots = session.tabSlots
        return GeometryReader { viewport in
            let spacing: CGFloat = 4
            let widths = slotWidths(in: viewport.size.width, spacing: spacing, slots: slots)
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: spacing) {
                        ForEach(slots) { slot in
                            let isActiveSlot = slot.contains(session.active)
                            switch slot {
                            case .single(let tab):
                                let activeSiteTint = isActiveSlot ? siteBrandTint(for: tab) : nil
                                tabItem(tab, isActive: isActiveSlot)
                                    .frame(width: isActiveSlot ? widths.active : widths.inactive)
                                    .background {
                                        if let activeSiteTint {
                                            SiteLiquidGlassPillBackground(
                                                tint: activeSiteTint,
                                                colorScheme: colorScheme,
                                                reduceTransparency: reduceTransparency,
                                                contrast: contrast
                                            )
                                        } else {
                                            Capsule().fill(isActiveSlot ? activeTabTint : .primary.opacity(0.06))
                                        }
                                    }
                                    .opacity(minimizingFlight?.tabID == tab.id ? 0 : (tearOff?.tabID == tab.id ? (tearOff?.isDetached == true ? 0.16 : 0.36) : 1))
                                    .scaleEffect(tearOff?.tabID == tab.id ? 0.94 : 1)
                                    .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: tearOff?.tabID == tab.id)
                                    .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: tearOff?.isDetached)
                                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("browserViewport")) }) { frame in
                                        guard !frame.isEmpty else { return }
                                        tabBarFrames[tab.id] = frame
                                        launchMinimizeFlight(for: tab.id, to: frame)
                                    }
                                    .simultaneousGesture(tabTearOffGesture(for: tab))
                                    .id(slot.id)
                            case .split(let pair):
                                splitTabGroupItem(pair, isActiveGroup: isActiveSlot)
                                    .frame(width: isActiveSlot ? max(widths.active, 270) : max(widths.inactive, 128))
                                    .id(slot.id)
                            }
                        }
                    }
                    .padding(.horizontal, spacing)
                    .frame(height: viewport.size.height)
                }
                .scrollIndicators(.hidden)
                .onChange(of: session.active.id, initial: true) { _, _ in
                    let activeSlotID = slots.first(where: { $0.contains(session.active) })?.id
                    if let activeSlotID {
                        animateControls { scroll.scrollTo(activeSlotID) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func splitTabGroupItem(_ pair: SplitViewPair, isActiveGroup: Bool) -> some View {
        let leftActive = session.active === pair.left
        let rightActive = session.active === pair.right
        let content = HStack(spacing: 2) {
            tabItem(pair.left, isActive: leftActive)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("browserViewport")) }) { frame in
                    guard !frame.isEmpty else { return }
                    tabBarFrames[pair.left.id] = frame
                    launchMinimizeFlight(for: pair.left.id, to: frame)
                }

            Rectangle()
                .fill(.primary.opacity(0.20))
                .frame(width: 1, height: 14)

            tabItem(pair.right, isActive: rightActive)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("browserViewport")) }) { frame in
                    guard !frame.isEmpty else { return }
                    tabBarFrames[pair.right.id] = frame
                    launchMinimizeFlight(for: pair.right.id, to: frame)
                }
        }
        .frame(height: 28)

        if reduceTransparency || contrast == .increased {
            content
                .background(
                    Capsule().fill(isActiveGroup ? activeTabTint : .primary.opacity(0.08))
                )
                .overlay {
                    Capsule().strokeBorder(Color.accentColor.opacity(isActiveGroup ? 0.72 : 0.35), lineWidth: 1.2)
                }
        } else {
            content
                .glassEffect(
                    .regular.tint(Color.accentColor.opacity(isActiveGroup ? 0.22 : 0.10)).interactive(),
                    in: .capsule
                )
        }
    }

    private var activeTabTint: Color {
        .blue.opacity(contrast == .increased ? 0.26 : 0.18)
    }

    private func siteBrandTint(for tab: BrowserTab) -> Color? {
        guard session.library.siteToolbarTintEnabled, !tab.isOnStartPage else { return nil }
        return SiteBrandTintStore.shared.tintColor(for: tab.page.url, pageThemeColor: tab.page.themeColor)
    }

    private func slotWidths(in width: CGFloat, spacing: CGFloat, slots: [TabSlot]) -> (active: CGFloat, inactive: CGFloat) {
        let inactiveCount = CGFloat(max(0, slots.count - 1))
        let available = width - (inactiveCount + 2) * spacing
        guard inactiveCount > 0 else { return (max(0, available), 0) }

        let minimumInactive: CGFloat = 88
        let activeWeight: CGFloat = 1.35
        let idealActive = available * activeWeight / (inactiveCount + activeWeight)
        let active = max(210, min(idealActive, available - minimumInactive * inactiveCount))
        return (active, max(minimumInactive, (available - active) / inactiveCount))
    }

    private func addressField(for tab: BrowserTab) -> some View {
        let isInsecure = !tab.address.isEmpty && !tab.page.hasOnlySecureContent
            && (tab.page.url?.scheme?.lowercased() == "http" || !tab.page.isLoading)
        let iconSymbol = tab.address.isEmpty ? "magnifyingglass" : (isInsecure ? "exclamationmark.triangle" : "lock")
        let siteTint = (!tab.address.isEmpty && !isInsecure) ? siteBrandTint(for: tab) : nil
        let iconColor: Color = isInsecure ? .orange : (siteTint?.opacity(0.88) ?? .secondary)
        let showsSearchShortcut = tab.isOnStartPage && session.tabSlots.count <= 1 && editingTabID != tab.id
        let shortcut = Text("⌘L")
            .font(.system(size: 11, weight: .regular))
            .foregroundStyle(.secondary)
        let prompt = showsSearchShortcut ? Text("Search  \(shortcut)") : Text("Search or enter URL")
        return HStack(spacing: 4) {
            Image(systemName: iconSymbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(iconColor)
                .help(isInsecure ? "Connection is not secure" : "")
                .accessibilityLabel(isInsecure ? "Connection is not secure" : "")
                .accessibilityHidden(!isInsecure)
            if editingTabID == tab.id || tab.isOnStartPage || requestedAddressFocus?.tabID == tab.id {
                TextField("Search or enter URL", text: $address, prompt: prompt)
                    .textFieldStyle(.plain)
                    .focused($editingTabID, equals: tab.id)
                    .accessibilityLabel("Address and search, \(tab.displayTitle)")
                    .accessibilityHint(showsSearchShortcut ? "Press Command-L to focus search." : "")
                    .accessibilityValue(tab.transition.awaitingPresentation ? "Loading" : address)
                    .task(id: requestedAddressFocus) {
                        guard let request = requestedAddressFocus, request.tabID == tab.id else { return }
                        // Let SwiftUI mount the selected tab's field before focusing it.
                        if editingTabID != tab.id {
                            await Task.yield()
                            guard !Task.isCancelled, requestedAddressFocus == request else { return }
                            editingTabID = tab.id
                        }
                        if request.selectAll {
                            await Task.yield()
                            guard !Task.isCancelled, requestedAddressFocus == request, editingTabID == tab.id else { return }
                            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                        }
                        requestedAddressFocus = nil
                    }
                    .onSubmit {
                        guard let url = BrowserSession.destination(for: address) else { return }
                        animateControls {
                            editingTabID = nil
                            requestedAddressFocus = nil
                            toolbarExpanded = false
                            tab.visit(url)
                        }
                    }
                    .onExitCommand {
                        address = tab.address
                        collapseToolbar()
                    }
            } else {
                Button {
                    address = tab.address
                    requestedAddressFocus = AddressFocusRequest(tabID: tab.id, selectAll: true)
                } label: {
                    Text(tab.siteName ?? tab.displayTitle)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(tab.address)
                .accessibilityLabel("Address and search, \(tab.displayTitle)")
            }
            if !tab.isOnStartPage {
                iconButton(tab.page.isLoading ? "xmark" : "arrow.clockwise",
                           tab.page.isLoading ? "Stop Loading" : "Reload", width: 24) {
                    tab.reloadOrStop()
                }
            }
        }
        .padding(.leading, 11)
    }

    private var windowDragArea: some View {
        Color.clear
            .frame(width: 94, height: 8)
            .contentShape(.rect)
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents(true)
            .accessibilityHidden(true)
    }

    private func tabItem(_ tab: BrowserTab, isActive: Bool) -> some View {
        HStack(spacing: 1) {
            if isActive {
                addressField(for: tab)
            } else {
                Button {
                    animateControls { session.select(tab) }
                } label: {
                    Text(tab.displayTitle)
                        .lineLimit(1)
                        .font(.system(size: 12))
                        .padding(.leading, 11)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(tab.displayTitle)
            }
            iconButton("xmark", "Close \(tab.displayTitle)", width: 24) { close(tab) }
        }
        .padding(.trailing, 3)
        .frame(height: 28)
        .overlay(alignment: .bottom) {
            if isActive {
                AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                    .padding(.horizontal, 11)
                    .padding(.bottom, 1)
            }
        }
    }

    private func iconButton(_ symbol: String, _ label: String, disabled: Bool = false,
                            width: CGFloat = 32, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: width < 28 ? 9 : 13, weight: .semibold))
                .frame(width: width, height: width < 28 ? 24 : 30)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .help(label)
        .accessibilityLabel(label)
    }

    private func openTab() {
        animateControls {
            showingTabOverview = false
            session.newTab()
            requestedAddressFocus = AddressFocusRequest(tabID: session.active.id, selectAll: false)
            showsControls = true
            toolbarExpanded = true
        }
    }

    private func toggleTabOverview() {
        if showingTabOverview {
            animateControls { showingTabOverview = false }
            return
        }
        editingTabID = nil
        requestedAddressFocus = nil
        session.active.captureThumbnail()
        if let pair = session.splitPair {
            let other = pair.left === session.active ? pair.right : pair.left
            other.captureThumbnail()
        }
        animateControls {
            showsControls = true
            toolbarExpanded = true
            showingTabOverview = true
        }
    }

    private func closeSlotFromOverview(_ slot: TabSlot) {
        switch slot {
        case .single(let tab):
            close(tab)
        case .split(let pair):
            closeSplitGroup(pair)
        }
        if session.tabSlots.isEmpty {
            showingTabOverview = false
        }
    }

    private func openSplitView() {
        animateControls {
            showingTabOverview = false
            splitRatio = 0.5
            session.openSplitView()
            requestedAddressFocus = AddressFocusRequest(tabID: session.active.id, selectAll: false)
            showsControls = true
            toolbarExpanded = true
        }
    }

    private func cycleTab(forward: Bool) {
        showTabs { session.cycleTab(forward: forward) }
    }

    private func handleTabSwipe(_ event: TabSwipeEvent) {
        if showingTabOverview { showingTabOverview = false }
        let slots = session.tabSlots
        switch event {
        case .changed(let offset):
            if tabSwitcher == nil {
                if session.active.thumbnail == nil { session.active.captureThumbnail() }
                let anchor = session.activeSlotIndex
                withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.0)) {
                    tabSwitcher = TabSwitcherState(anchorIndex: anchor, offset: offset)
                }
            } else {
                tabSwitcher?.offset = offset
            }
        case .committed(let offset):
            let anchor = tabSwitcher?.anchorIndex ?? session.activeSlotIndex
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                tabSwitcher = nil
            }
            guard !slots.isEmpty else { return }
            let targetIndex = min(max(anchor + offset, 0), slots.count - 1)
            let targetSlot = slots[targetIndex]
            if !targetSlot.contains(session.active) {
                showTabs { session.selectSlot(targetSlot) }
            }
        case .cancelled:
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                tabSwitcher = nil
            }
        }
    }

    private func showTabs(_ action: () -> Void) {
        editingTabID = nil
        requestedAddressFocus = nil
        animateControls {
            action()
            showsControls = true
            toolbarExpanded = true
        }
    }

    private func focusAddress() {
        requestedAddressFocus = AddressFocusRequest(tabID: session.active.id, selectAll: true)
        if !showsControls || !tabStripVisible {
            setToolbarExpanded(true)
        }
    }

    private func toggleControls() {
        if showsControls {
            collapseToolbar()
            resetToolbarHover()
        }
        showsControls.toggle()
    }

    private func recenterToolbar() {
        animateControls {
            toolbarAnchor = FloatingToolbarLayout.bottomCenter
            showsControls = true
        }
    }

    private func toggleToolbarExpansion() {
        setToolbarExpanded(!tabStripVisible)
    }

    private func collapseToolbar() {
        setToolbarExpanded(false)
    }

    private func scrollingChanged(_ moving: Bool) {
        session.setScrolling(moving)
        guard moving, !session.active.isOnStartPage else { return }
        if tabStripVisible && !tabStripPinned { collapseToolbar() }
    }

    private func updateToolbarHover() async {
        guard !session.isScrolling, !showingTabOverview, let pointerOverToolbar else { return }
        if pointerOverToolbar {
            guard session.tabs.count > 1,
                  showsControls,
                  session.active.page.fullscreenState == .notInFullscreen else { return }
            animateControls { toolbarExpanded = true }
        } else {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled && self.pointerOverToolbar == false && !tabStripPinned else { return }
            animateControls { toolbarExpanded = false }
        }
    }

    private func resetToolbarHover() {
        pointerOverToolbar = nil
    }

    private func setToolbarExpanded(_ expanded: Bool) {
        if !expanded {
            editingTabID = nil
            requestedAddressFocus = nil
        }
        animateControls {
            toolbarExpanded = expanded
            if expanded { showsControls = true }
        }
    }

    private func close(_ tab: BrowserTab) {
        if session.tabs.count <= 1 {
            tab.close()
            dismiss()
            return
        }
        // If closing the left pane of an active split pair, ungroup without animation
        // so the right pane cleanly unbinds from the secondary WebView before moving to primary.
        if let pair = session.splitPair, pair.left === tab {
            session.close(tab)
            return
        }
        animateControls { session.close(tab) }
    }

    private func closeActiveOrSwitcherTab(_ activeTab: BrowserTab) {
        guard let switcher = tabSwitcher else {
            close(activeTab)
            return
        }
        let slots = session.tabSlots
        guard !slots.isEmpty else { return }
        let selectedIndex = min(max(switcher.anchorIndex + switcher.offset, 0), slots.count - 1)
        let targetSlot = slots[selectedIndex]
        switch targetSlot {
        case .single(let tab):
            animateControls { session.close(tab) }
        case .split(let pair):
            closeSplitGroup(pair)
        }
        let remainingSlots = session.tabSlots.count
        if remainingSlots <= 1 {
            tabSwitcher = nil
        } else if selectedIndex >= remainingSlots {
            tabSwitcher?.anchorIndex = max(0, switcher.anchorIndex - 1)
        }
    }

    private func closeSplitGroup(_ pair: SplitViewPair) {
        if session.tabs.count <= 2 {
            pair.left.close()
            pair.right.close()
            dismiss()
            return
        }
        session.closeSplitGroup(pair)
    }

    private func prewarmPinchSnapshot(for tab: BrowserTab) {
        pinchSnapshotTask?.cancel()
        pinchSnapshot = nil
        guard !reduceMotion, viewportSize.width > 0, viewportSize.height > 0 else { return }
        let size = viewportSize
        let representation = WebPage.ExportedContentConfiguration.image(
            region: .rect(CGRect(origin: .zero, size: size)),
            snapshotWidth: min(640, size.width),
            afterScreenUpdates: false
        )
        pinchSnapshotTask = Task {
            guard let data = try? await tab.page.exported(as: representation),
                  !Task.isCancelled,
                  let image = PlatformImage.fromData(data) else { return }
            pinchSnapshot = image
        }
    }

    private func minimizeActiveTab() {
        let target = session.active
        guard !target.isOnStartPage else { return }
        minimizeTask?.cancel()
        pinchSnapshotTask?.cancel()

        let snapshot = pinchSnapshot ?? target.thumbnail
        pinchSnapshot = nil

        guard !reduceMotion, viewportSize.width > 0, viewportSize.height > 0 else {
            pinchProgress = 0
            showTabs {
                session.minimizeToTabBar(target)
                requestedAddressFocus = AddressFocusRequest(tabID: session.active.id, selectAll: true)
            }
            return
        }

        let size = viewportSize
        let startScale = max(0.78, 1 - pinchProgress * 0.14)
        let startRect = CGRect(
            x: (size.width * (1 - startScale)) / 2,
            y: (size.height * (1 - startScale)) / 2,
            width: size.width * startScale,
            height: size.height * startScale
        )
        let startRadius = max(14, pinchProgress * 18)

        // Synchronous 0ms handoff: mount the flying card at the exact pinched scale
        // on the same frame we switch to Start Page and focus the URL bar.
        minimizingFlight = MinimizingTabFlight(
            tabID: target.id,
            title: target.displayTitle,
            image: snapshot,
            startRect: startRect,
            startCornerRadius: startRadius,
            tileCornerRadius: 14
        )
        pinchProgress = 0
        session.minimizeToTabBar(target)
        requestedAddressFocus = AddressFocusRequest(tabID: session.active.id, selectAll: true)
        animateControls {
            showsControls = true
            toolbarExpanded = true
        }

        minimizeTask = Task {
            await Task.yield()
            if let frame = tabBarFrames[target.id] {
                launchMinimizeFlight(for: target.id, to: frame)
            }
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

    private func bookmark(_ tab: BrowserTab) {
        guard let url = tab.page.url else { return }
        session.library.addBookmark(title: tab.displayTitle, url: url)
    }

    private func openFindBar() {
        guard !session.active.isOnStartPage else { return }
        editingTabID = nil
        animateControls { showingFindBar = true }
        Task { @MainActor in
            await Task.yield()
            findFocused = true
        }
    }

    private func toggleWebRenBird(for tab: BrowserTab) {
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
                toolbarTopY: viewportSize.height - 16 - FloatingToolbarLayout.height
            )
            webRenPerches = perches
            showingWebRenBird = true
        }
    }

    private func closeFindBar(for tab: BrowserTab) {
        tab.clearFind()
        findFocused = false
        findQuery = ""
        findCurrent = 0
        findTotal = 0
        animateControls { showingFindBar = false }
    }

    private func stepFind(in tab: BrowserTab, forward: Bool) {
        guard !findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { @MainActor in
            let result = await tab.stepFind(forward: forward)
            findCurrent = result.current
            findTotal = result.total
        }
    }

    private func findBar(for tab: BrowserTab) -> some View {
        let bar = HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField("Find in page", text: $findQuery)
                .textFieldStyle(.plain)
                .frame(width: 170)
                .focused($findFocused)
                .onSubmit { stepFind(in: tab, forward: true) }
                .onExitCommand { closeFindBar(for: tab) }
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
                Text(findTotal > 0 ? "\(findCurrent) of \(findTotal)" : "0")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            Divider().frame(height: 14)

            iconButton("chevron.up", "Previous Match", disabled: findTotal == 0, width: 22) {
                stepFind(in: tab, forward: false)
            }
            iconButton("chevron.down", "Next Match", disabled: findTotal == 0, width: 22) {
                stepFind(in: tab, forward: true)
            }
            iconButton("xmark", "Close Find", width: 22) {
                closeFindBar(for: tab)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)

        return Group {
            if reduceTransparency || contrast == .increased {
                bar
                    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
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
                    .controlSize(.small)
                Text("Downloading \(record.filename)…")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 220, alignment: .leading)
            case .completed(let url):
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.green)
                Text(record.filename)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 190, alignment: .leading)
                Button("Show") {
                    session.downloader.revealInFinder(url)
                }
                .font(.system(size: 12, weight: .semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Download failed: \(message)")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 220, alignment: .leading)
            }
            iconButton("xmark", "Dismiss", width: 20) {
                session.downloader.dismiss()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)

        return Group {
            if reduceTransparency || contrast == .increased {
                toast
                    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    .overlay { Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.78 : 0.24)) }
            } else {
                toast.glassEffect(.regular.interactive(), in: .capsule)
            }
        }
    }

    private func animateControls(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.08), action)
    }

    // MARK: - Drag Tab Out to New Window

    private func tabTearOffGesture(for tab: BrowserTab) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named("browserViewport"))
            .onChanged { value in
                guard session.tabs.count > 1, editingTabID != tab.id else { return }
                if tearOff == nil {
                    tearOffTask?.cancel()
                    if tab.thumbnail == nil && !tab.isOnStartPage {
                        tab.captureThumbnail()
                    }
                    let frame = tabBarFrames[tab.id]
                    let startCenter = frame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? value.startLocation
                    let width = max(92, min(210, frame?.width ?? 140))
                    tearOffTab = tab
                    tearOff = TabTearOffState(
                        tabID: tab.id,
                        title: tab.siteName ?? tab.displayTitle,
                        subtitle: tab.page.url?.host() ?? "Start Page",
                        startCenter: startCenter,
                        currentLocation: value.location,
                        pillWidth: width
                    )
                }
                guard var current = tearOff, current.tabID == tab.id, !current.isSettling else { return }
                let dx = value.location.x - current.startCenter.x
                let dy = value.location.y - current.startCenter.y
                let distance = hypot(dx, dy)
                let nowDetached = abs(dy) > 42 || distance > 58
                if nowDetached != current.isDetached {
                    if nowDetached {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    }
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.16)) {
                        tearOff?.isDetached = nowDetached
                        tearOff?.currentLocation = value.location
                    }
                } else {
                    current.currentLocation = value.location
                    tearOff = current
                }
            }
            .onEnded { _ in
                guard let current = tearOff, current.tabID == tab.id, !current.isSettling else { return }
                if current.isDetached {
                    let dropScreenPoint = NSEvent.mouseLocation
                    let windowSize = NSApp.keyWindow?.frame.size ?? CGSize(width: 1100, height: 760)
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.08)) {
                        tearOff?.isSettling = true
                        tearOff?.isCommitting = true
                    }
                    tearOffTask?.cancel()
                    tearOffTask = Task { @MainActor in
                        animateControls {
                            _ = session.detach(tab)
                        }
                        // Yield one runloop turn so the source window cleanly unmounts the tab's WebView
                        // before the new window attaches the live WebPage.
                        await Task.yield()
                        let placement = DetachedWindowPlacement(screenPoint: dropScreenPoint, size: windowSize)
                        let token = DetachedTabHandoff.shared.stage(tab: tab, placement: placement)
                        openWindow(id: "detached-browser", value: token)
                        try? await Task.sleep(for: .milliseconds(reduceMotion ? 10 : 220))
                        guard !Task.isCancelled else { return }
                        tearOff = nil
                        tearOffTab = nil
                    }
                } else {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.14)) {
                        tearOff?.isSettling = true
                        tearOff?.isDetached = false
                        tearOff?.currentLocation = current.startCenter
                    }
                    tearOffTask?.cancel()
                    tearOffTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(reduceMotion ? 10 : 280))
                        guard !Task.isCancelled else { return }
                        tearOff = nil
                        tearOffTab = nil
                    }
                }
            }
    }

    @ViewBuilder
    private func tabTearOffPreview(state: TabTearOffState, tab: BrowserTab) -> some View {
        let siteTint = siteBrandTint(for: tab)
        let cardWidth: CGFloat = state.isDetached ? 236 : state.pillWidth
        let cardHeight: CGFloat = state.isDetached ? 154 : 30
        let cornerRadius: CGFloat = state.isDetached ? 18 : 15

        ZStack {
            if state.isDetached {
                VStack(spacing: 0) {
                    ZStack {
                        if let thumbnail = tab.thumbnail {
                            Image(platformImage: thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: cardWidth, height: cardHeight - 36)
                                .clipped()
                        } else {
                            LinearGradient(
                                colors: [
                                    (siteTint ?? Color.accentColor).opacity(colorScheme == .dark ? 0.24 : 0.18),
                                    Color(nsColor: .windowBackgroundColor).opacity(0.65)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            VStack(spacing: 6) {
                                Image(systemName: tab.isOnStartPage ? "sparkles" : "globe")
                                    .font(.system(size: 22, weight: .light))
                                    .foregroundStyle(siteTint?.opacity(0.90) ?? .secondary)
                                Text(state.subtitle)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                        }
                    }
                    .frame(width: cardWidth, height: cardHeight - 36)
                    .clipped()

                    HStack(spacing: 6) {
                        Image(systemName: "macwindow.badge.plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(siteTint?.opacity(0.92) ?? Color.accentColor)
                        Text(state.title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text("New Window")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 36)
                }
                .transition(.opacity)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: tab.isOnStartPage ? "magnifyingglass" : "globe")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(siteTint?.opacity(0.92) ?? .secondary)
                    Text(state.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 12)
                .frame(width: cardWidth, height: cardHeight)
                .transition(.opacity)
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        .background {
            if reduceTransparency || contrast == .increased {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder((siteTint ?? .primary).opacity(0.45), lineWidth: 1)
                    }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill((siteTint ?? Color.accentColor).opacity(colorScheme == .dark ? 0.16 : 0.12))
                    .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        (siteTint ?? .white).opacity(colorScheme == .dark ? 0.42 : 0.55),
                                        .white.opacity(0.14)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.9
                            )
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(
            color: (siteTint ?? .black).opacity(state.isDetached ? 0.24 : 0.18),
            radius: state.isDetached ? 24 : 12,
            y: state.isDetached ? 12 : 5
        )
        .scaleEffect(state.isCommitting ? 1.14 : (state.isDetached ? 1.0 : 1.04))
        .opacity(state.isCommitting ? 0 : 1)
        .position(state.currentLocation)
        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.16), value: state.isDetached)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: state.isCommitting)
    }
}

private struct DraggableFloatingToolbar<Expanded: View, Compact: View>: View {
    @Binding var anchor: CGPoint
    let isExpanded: Bool
    let isPinned: Bool
    let isStartPageCompact: Bool
    let slotCount: Int
    let tabCount: Int
    let isSplitView: Bool
    let showingTabOverview: Bool
    let canBookmark: Bool
    let canUsePageTools: Bool
    let isReaderMode: Bool
    let showingWebRenBird: Bool
    let zoomPercent: Int
    let adaptiveDarkMode: Bool
    let shieldHost: String?
    let shieldPaused: Bool
    let shieldBlockedCount: Int
    let shieldAdsBlocked: Int
    let shieldTrackersBlocked: Int
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    let onPointerChange: (Bool) -> Void
    let onExitCommand: () -> Void
    let onToggleTabOverview: () -> Void
    let onNewTab: () -> Void
    let onSplitView: () -> Void
    let onExitSplitView: () -> Void
    let onToggleSiteShield: () -> Void
    let onBookmark: () -> Void
    let onToggleReader: () -> Void
    let onFind: () -> Void
    let onZoomIn: () -> Void
    let onZoomOut: () -> Void
    let onResetZoom: () -> Void
    let onToggleAdaptiveDarkMode: () -> Void
    let onToggleWebRenBird: () -> Void
    let onRecenter: () -> Void
    let onToggleExpansion: () -> Void
    @ViewBuilder let expandedContent: () -> Expanded
    @ViewBuilder let compactContent: (CGFloat) -> Compact

    @GestureState private var translation: CGSize = .zero
    @State private var showingEllipsisMenu = false
    @State private var measuredCompactWidth: CGFloat?

    private var showsExpanded: Bool {
        isExpanded || translation != .zero
    }

    private var hugsCompactTabs: Bool {
        !showsExpanded && tabCount >= 2
    }

    var body: some View {
        GeometryReader { viewport in
            let layout = FloatingToolbarLayout(
                viewport: viewport.size,
                expanded: showsExpanded,
                slotCount: slotCount,
                tabCount: tabCount,
                isStartPage: isStartPageCompact,
                measuredWidth: measuredCompactWidth
            )
            let center = layout.center(for: anchor, translation: translation)
            surface {
                HStack(spacing: 2) {
                    if showsExpanded {
                        expandedContent()
                    } else {
                        compactContent(layout.maxWidth)
                    }
                    tabOverviewButton
                    plusButton
                    grip(layout)
                }
                .padding(.horizontal, 7)
                .fixedSize(horizontal: hugsCompactTabs, vertical: false)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                    if hugsCompactTabs && width > 0 {
                        measuredCompactWidth = width
                    }
                }
                .frame(width: layout.width)
                .clipShape(Capsule())
            }
            .onExitCommand(perform: onExitCommand)
            .contentShape(Capsule())
            .background {
                ToolbarPointerTracker(onChange: onPointerChange)
                    .accessibilityHidden(true)
            }
            .position(center)
            .animation(reduceMotion || translation != .zero ? nil : .easeInOut(duration: 0.28),
                       value: layout.width)
        }
        .coordinateSpace(name: "floatingToolbar")
    }

    private var tabOverviewButton: some View {
        Button(action: onToggleTabOverview) {
            Image(systemName: "square.on.square")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(showingTabOverview ? Color.accentColor : .primary)
                .frame(width: 28, height: 30)
                .background {
                    if showingTabOverview {
                        Capsule().fill(Color.accentColor.opacity(0.16))
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(showingTabOverview ? "Hide Tab View" : "Tab View")
        .accessibilityLabel(showingTabOverview ? "Hide Tab View" : "Tab View")
    }

    private var plusButton: some View {
        Button(action: onNewTab) {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 30)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("New Tab")
        .accessibilityLabel("New Tab")
    }

    private func grip(_ layout: FloatingToolbarLayout) -> some View {
        let drag = DragGesture(minimumDistance: 5, coordinateSpace: .named("floatingToolbar"))
            .updating($translation) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                withAnimation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.12)) {
                    anchor = layout.destination(
                        from: anchor,
                        translation: value.translation,
                        predicted: value.predictedEndTranslation,
                        usesMomentum: !reduceMotion
                    )
                }
            }
        return Image(systemName: "ellipsis")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 32)
            .contentShape(.rect)
            .gesture(drag.exclusively(before: TapGesture().onEnded { showingEllipsisMenu.toggle() }))
            .popover(isPresented: $showingEllipsisMenu, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    if canUsePageTools, shieldHost != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: shieldPaused ? "shield.slash" : "shield.lefthalf.filled")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(shieldPaused ? Color.secondary : Color.green)
                                Text(shieldPaused ? "Shield Paused" : "Shield Active")
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                if !shieldPaused {
                                    Text("\(shieldBlockedCount) blocked")
                                        .font(.system(size: 11, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if !shieldPaused && (shieldAdsBlocked > 0 || shieldTrackersBlocked > 0) {
                                Text("\(shieldAdsBlocked) ads · \(shieldTrackersBlocked) trackers")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            Button(shieldPaused ? "Remove Website from Whitelist" : "Add Website to Whitelist") {
                                showingEllipsisMenu = false
                                onToggleSiteShield()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        Divider().padding(.vertical, 3)
                    }
                    menuRow("Bookmark", systemImage: "bookmark", shortcut: "⌘D", disabled: !canBookmark) {
                        showingEllipsisMenu = false
                        onBookmark()
                    }
                    menuRow(isReaderMode ? "Exit Reader" : "Reader",
                            systemImage: isReaderMode ? "doc.plaintext.fill" : "doc.plaintext",
                            shortcut: "⇧⌘R",
                            disabled: !canUsePageTools) {
                        showingEllipsisMenu = false
                        onToggleReader()
                    }
                    menuRow("Find on Page…", systemImage: "doc.text.magnifyingglass", shortcut: "⌘F", disabled: !canUsePageTools) {
                        showingEllipsisMenu = false
                        onFind()
                    }
                    if canUsePageTools {
                        HStack(spacing: 8) {
                            Image(systemName: "plus.magnifyingglass")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 16)
                            Text("Zoom")
                                .font(.system(size: 13))
                            Spacer(minLength: 8)
                            HStack(spacing: 4) {
                                Button(action: onZoomOut) {
                                    Image(systemName: "minus")
                                        .font(.system(size: 10, weight: .bold))
                                        .frame(width: 20, height: 20)
                                        .background(.primary.opacity(0.08), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .disabled(zoomPercent <= 50)

                                Button(action: onResetZoom) {
                                    Text("\(zoomPercent)%")
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                        .frame(minWidth: 36)
                                }
                                .buttonStyle(.plain)

                                Button(action: onZoomIn) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 10, weight: .bold))
                                        .frame(width: 20, height: 20)
                                        .background(.primary.opacity(0.08), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .disabled(zoomPercent >= 200)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                    menuRow("Adaptive Dark Mode",
                            systemImage: "circle.lefthalf.filled",
                            shortcut: adaptiveDarkMode ? "On" : "Off") {
                        onToggleAdaptiveDarkMode()
                    }
                    menuRow(showingWebRenBird ? "Dismiss Ren" : "Ren",
                            systemImage: "bird",
                            disabled: !canUsePageTools) {
                        showingEllipsisMenu = false
                        onToggleWebRenBird()
                    }
                    menuRow(isSplitView ? "Exit Split View" : "Split View",
                            systemImage: "rectangle.split.2x1") {
                        showingEllipsisMenu = false
                        if isSplitView {
                            onExitSplitView()
                        } else {
                            onSplitView()
                        }
                    }
                    Divider().padding(.vertical, 3)
                    if !isPinned {
                        menuRow(showsExpanded ? "Collapse Toolbar" : "Expand Toolbar",
                                systemImage: showsExpanded ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.left.and.line.vertical.and.arrow.right") {
                            showingEllipsisMenu = false
                            onToggleExpansion()
                        }
                    }
                    menuRow("Center Toolbar", systemImage: "arrow.down.to.line") {
                        showingEllipsisMenu = false
                        onRecenter()
                    }
                }
                .padding(6)
                .frame(width: 210)
            }
            .help("Click for menu. Drag or fling to move.")
            .accessibilityLabel("More options")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showingEllipsisMenu.toggle() }
    }

    private func menuRow(_ title: String, systemImage: String, shortcut: String? = nil,
                         disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13))
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    @ViewBuilder
    private func surface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content()
                .frame(height: FloatingToolbarLayout.height)
                .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.78 : 0.24)) }
        } else {
            content()
                .frame(height: FloatingToolbarLayout.height)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}

// Reads the scroll and loading state in its own invalidation scope, so a scroll
// starting or stopping re-renders only the web view host, not the window.
private struct PageWebView: View {
    let tab: BrowserTab
    let session: BrowserSession
    let collapsible: Bool
    let onCollapse: () -> Void

    var body: some View {
        // Keyboard, scrollbar and script-driven motion may have no wheel phase.
        // Observe only until the first movement closes an expanded strip.
        let watchOffset = collapsible && !session.isScrolling && !tab.page.isLoading
        WebView(tab.page)
            .background {
                WebViewTuning(
                    zoomPercent: tab.zoomPercent,
                    isStartPage: tab.isOnStartPage,
                    highRefreshRate: HighRefreshRate.pageRenderingUnlocked(
                        setting: session.library.highRefreshRateEnabled,
                        turboMode: session.library.turboModeEnabled,
                        url: tab.page.url
                    )
                )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .webViewElementFullscreenBehavior(.enabled)
            .webViewBackForwardNavigationGestures(.enabled)
            .webViewOnScrollGeometryChange(for: CGFloat?.self, of: {
                watchOffset ? $0.contentOffset.y : nil
            }) { old, new in
                if old != nil && new != nil && !session.isScrolling { onCollapse() }
            }
            .onGeometryChange(for: CGSize.self, of: \.size) {
                tab.transition.viewport = CGRect(origin: .zero, size: $0)
            }
            .onDisappear {
                tab.transition.viewport = .zero
                tab.transition.clear()
            }
    }
}

private struct ToolbarHoverTask: ViewModifier {
    let session: BrowserSession
    let pointer: Bool?
    let run: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content.task(id: session.isScrolling ? nil : pointer) { await run() }
    }
}

struct BrowserActions: Equatable {
    /// What the menus can show. Two values with the same state call the same
    /// actions, so SwiftUI can skip rebuilding the menu bar on unrelated updates.
    struct State: Equatable {
        let tabID: UUID
        let canToggleToolbar: Bool
        let canCycleTabs: Bool
        let canZoomIn: Bool
        let canZoomOut: Bool
        let canResetZoom: Bool
        let canBookmark: Bool
        let canUsePageTools: Bool
        let showingFind: Bool
    }

    let state: State
    let focusAddress: () -> Void
    let toggleControls: () -> Void
    let toggleToolbarExpansion: (() -> Void)?
    let recenterToolbar: () -> Void
    let newTab: () -> Void
    let closeTab: () -> Void
    let nextTab: (() -> Void)?
    let previousTab: (() -> Void)?
    let reload: () -> Void
    let zoomIn: (() -> Void)?
    let zoomOut: (() -> Void)?
    let resetZoom: (() -> Void)?
    let openStartPage: () -> Void
    let bookmarkPage: (() -> Void)?
    let toggleReaderMode: (() -> Void)?
    let findInPage: (() -> Void)?
    let findNext: (() -> Void)?
    let findPrevious: (() -> Void)?

    static func == (lhs: BrowserActions, rhs: BrowserActions) -> Bool { lhs.state == rhs.state }
}

extension FocusedValues {
    @Entry var browserActions: BrowserActions?
}

private struct PaneFocusTracker: NSViewRepresentable {
    let onFocus: () -> Void

    func makeNSView(context: Context) -> FocusView {
        let view = FocusView()
        view.onFocus = onFocus
        return view
    }

    func updateNSView(_ view: FocusView, context: Context) {
        view.onFocus = onFocus
    }

    final class FocusView: NSView {
        var onFocus: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let point = convert(event.locationInWindow, from: nil)
                if bounds.contains(point) {
                    onFocus?()
                }
                return event
            }
        }
    }
}

private struct DetachedWindowPositioner: NSViewRepresentable {
    let placement: DetachedWindowPlacement
    let reduceMotion: Bool
    let onPositioned: () -> Void

    func makeNSView(context: Context) -> PositionView {
        PositionView()
    }

    func updateNSView(_ view: PositionView, context: Context) {
        view.placement = placement
        view.reduceMotion = reduceMotion
        view.onPositioned = onPositioned
        view.applyIfNeeded()
    }

    final class PositionView: NSView {
        var placement: DetachedWindowPlacement?
        var reduceMotion = false
        var onPositioned: (() -> Void)?
        private var applied = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyIfNeeded()
        }

        func applyIfNeeded() {
            guard !applied, let window, let placement else { return }
            applied = true

            let screen = NSScreen.screens.first { $0.frame.contains(placement.screenPoint) }
                ?? window.screen
                ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let width = min(placement.size.width, visible.width)
            let height = min(placement.size.height, visible.height)

            var originX = placement.screenPoint.x - width / 2
            var originY = placement.screenPoint.y - height * 0.55
            originX = min(max(originX, visible.minX), visible.maxX - width)
            originY = min(max(originY, visible.minY), visible.maxY - height)
            let targetFrame = NSRect(x: originX, y: originY, width: width, height: height)

            if reduceMotion {
                window.setFrame(targetFrame, display: true)
                window.makeKeyAndOrderFront(nil)
            } else {
                window.alphaValue = 0
                window.setFrame(targetFrame, display: true)
                window.makeKeyAndOrderFront(nil)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    window.animator().alphaValue = 1
                }
            }

            let callback = onPositioned
            DispatchQueue.main.async {
                callback?()
            }
        }
    }
}
