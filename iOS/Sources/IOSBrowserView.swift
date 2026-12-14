import SwiftUI
import WebKit

private struct IOSTabSwitcherState: Equatable {
    let anchorIndex: Int
    var offset: Int
}

private enum ToolbarGestureMode {
    case undecided
    case tabSwipe
    case verticalDrag
}

struct IOSBrowserView: View {
    @State private var session: BrowserSession
    @State private var address = ""
    @State private var toolbarExpanded = true
    @State private var toolbarHidden = false
    @State private var toolbarAtTop = false
    @State private var tabSwitcher: IOSTabSwitcherState?
    @State private var showingTabGrid = false
    @State private var showingSettings = false
    @State private var showingFindBar = false
    @State private var showingWebRenBird = false
    @State private var webRenPerches: [RenBirdPerchTarget] = []
    @State private var findQuery = ""
    @State private var findCurrent = 0
    @State private var findTotal = 0
    @State private var viewportSize: CGSize = .zero
    @State private var tabsButtonFrame: CGRect = .zero
    @State private var minimizingFlight: MinimizingTabFlight?
    @State private var minimizeTask: Task<Void, Never>?
    @State private var tabGridHapticTick = 0
    @State private var closeTabHapticTick = 0
    @FocusState private var editingAddress: Bool
    @FocusState private var findFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(library: BrowserLibrary) {
        _session = State(initialValue: BrowserSession(library: library))
    }

    private var clampedSwitcherIndex: Int? {
        guard let tabSwitcher, !session.tabs.isEmpty else { return nil }
        return min(max(tabSwitcher.anchorIndex + tabSwitcher.offset, 0), session.tabs.count - 1)
    }

    private var tabStripPinned: Bool {
        session.active.isOnStartPage || session.active.isShowingHomepage(session.library.homepage)
    }

    private var toolbarVisibleExpanded: Bool {
        tabStripPinned || toolbarExpanded || editingAddress
    }

    var body: some View {
        let tab = session.active
        let base = pageContent(for: tab)
            .id(tab.id)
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
            .overlay {
                if let tabSwitcher, session.tabs.count > 1, tab.page.fullscreenState == .notInFullscreen {
                    IOSTabSwitcherOverlay(
                        tabs: session.tabs,
                        selectedIndex: tabSwitcher.anchorIndex + tabSwitcher.offset
                    )
                    .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.96)))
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
            .coordinateSpace(name: "browserViewport")
            .onGeometryChange(for: CGSize.self, of: \.size) { viewportSize = $0 }
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.08), value: session.downloader.latest)
            .sensoryFeedback(.selection, trigger: clampedSwitcherIndex) { previous, current in
                previous != nil && current != nil && previous != current
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: tabGridHapticTick)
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

        return observed
            .onChange(of: tab.id) {
                address = tab.address
                editingAddress = false
                if showingFindBar { closeIOSFindBar(for: tab) }
                if toolbarHidden { animateControls { toolbarHidden = false } }
            }
            .onChange(of: tab.address, initial: true) {
                if !editingAddress { address = tab.address }
            }
            .onChange(of: tab.page.isLoading) { wasLoading, isLoading in
                if wasLoading && !isLoading && tab.transition.awaitingPresentation {
                    tab.transition.clear()
                }
            }
            .onChange(of: tab.page.fullscreenState) {
                if tab.page.fullscreenState != .notInFullscreen {
                    tabSwitcher = nil
                    editingAddress = false
                }
            }
            .onChange(of: editingAddress) { _, editing in
                if editing {
                    animateControls { toolbarExpanded = true }
                } else {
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

    private func pageContent(for tab: BrowserTab) -> some View {
        let cover = tab.transition.cover
        let holdingStartPage = if case .startPage = cover { true } else { false }
        let showsStartPage = tab.isOnStartPage || holdingStartPage
        let fade: Animation? = reduceMotion ? nil : .easeOut(duration: 0.24)

        return ZStack {
            if showsStartPage {
                IOSStartPageView(
                    library: session.library,
                    openBookmark: tab.visit,
                    openSettings: { showingSettings = true }
                )
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
            WebView(tab.page)
                .background {
                    WebViewTuning(
                        zoomPercent: tab.zoomPercent,
                        isStartPage: tab.isOnStartPage,
                        highRefreshRate: session.library.highRefreshRateEnabled,
                        bottomObscuredInset: (toolbarHidden || toolbarAtTop || tab.page.fullscreenState != .notInFullscreen) ? 0 : 64
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .webViewElementFullscreenBehavior(.enabled)
                .webViewBackForwardNavigationGestures(.enabled)
                .webViewOnScrollGeometryChange(for: Int.self, of: {
                    max(0, Int((($0.contentOffset.y + $0.contentInsets.top) / 12).rounded()))
                }) { previous, current in
                    // Cheap state first; tabStripPinned parses URLs.
                    guard !editingAddress, !tab.page.isLoading else { return }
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
                .opacity(showsStartPage ? 0 : 1)
                .allowsHitTesting(!showsStartPage && cover == nil)
                .accessibilityHidden(showsStartPage || cover != nil)
                .zIndex(1)
            if case .webpage(let image) = cover {
                Image(platformImage: image)
                    .resizable()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(2)
            }
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onEnded { value in
                    guard !tab.isOnStartPage,
                          tab.page.fullscreenState == .notInFullscreen,
                          tabSwitcher == nil,
                          value.magnification < 0.65 else { return }
                    minimizeActiveTab()
                }
        )
        .animation(cover == nil ? fade : nil, value: cover == nil)
    }

    private func floatingToolbarOverlay(for tab: BrowserTab) -> some View {
        ZStack(alignment: .bottom) {
            IOSDraggableToolbar(
                dockAtTop: toolbarAtTop && !editingAddress,
                isExpanded: toolbarVisibleExpanded,
                useCompactWidth: !toolbarVisibleExpanded || (tab.isOnStartPage && !editingAddress),
                isHidden: toolbarHidden && !editingAddress && !tabStripPinned,
                canSwipeTabs: !editingAddress && session.tabs.count > 1,
                canDragVertically: !editingAddress,
                canLongPress: !editingAddress,
                reduceMotion: reduceMotion,
                reduceTransparency: reduceTransparency,
                contrast: contrast,
                onTabSwipeStart: {
                    if session.active.thumbnail == nil { session.active.captureThumbnail() }
                    let anchor = session.tabs.firstIndex(where: { $0 === session.active }) ?? 0
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.0)) {
                        tabSwitcher = IOSTabSwitcherState(anchorIndex: anchor, offset: 0)
                    }
                },
                onTabSwipeStep: { step in
                    if tabSwitcher?.offset != step {
                        tabSwitcher?.offset = step
                    }
                },
                onTabSwipeEnd: {
                    let anchor = tabSwitcher?.anchorIndex ?? (session.tabs.firstIndex(where: { $0 === session.active }) ?? 0)
                    let offset = tabSwitcher?.offset ?? 0
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                        tabSwitcher = nil
                    }
                    guard !session.tabs.isEmpty else { return }
                    let targetIndex = min(max(anchor + offset, 0), session.tabs.count - 1)
                    let targetTab = session.tabs[targetIndex]
                    if targetTab !== session.active {
                        animateControls {
                            session.select(targetTab)
                            toolbarHidden = false
                            toolbarExpanded = true
                        }
                    }
                },
                onFlickUpCloseTab: {
                    closeTabHapticTick += 1
                    animateControls {
                        session.close(session.active)
                        toolbarHidden = false
                        toolbarExpanded = true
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
                    if toolbarVisibleExpanded {
                        expandedControls(for: tab)
                            .transition(.opacity)
                    } else {
                        compactControls(for: tab)
                            .transition(.opacity)
                    }
                }
            }

            if toolbarHidden && !editingAddress && !tabStripPinned {
                Color.clear
                    .frame(height: 24)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 8)
                            .onEnded { value in
                                if value.translation.height < -10 {
                                    animateControls { toolbarHidden = false }
                                }
                            }
                    )
                    .onTapGesture {
                        animateControls { toolbarHidden = false }
                    }
                    .accessibilityLabel("Show browser toolbar")
            }
        }
    }

    private func expandedControls(for tab: BrowserTab) -> some View {
        let isInsecure = !tab.address.isEmpty && !tab.page.hasOnlySecureContent
            && (tab.page.url?.scheme?.lowercased() == "http" || !tab.page.isLoading)
        let iconSymbol = tab.address.isEmpty ? "magnifyingglass" : (isInsecure ? "exclamationmark.triangle" : "lock")
        let iconColor: Color = isInsecure ? .orange : .secondary

        return HStack(spacing: 4) {
            if !editingAddress && !tab.isOnStartPage {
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
                Image(systemName: iconSymbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .accessibilityLabel(isInsecure ? "Connection is not secure" : "")
                    .accessibilityHidden(!isInsecure)

                if editingAddress || tab.isOnStartPage {
                    TextField(tab.isOnStartPage && !editingAddress ? "Search" : "Search or enter URL", text: $address)
                        .font(.system(size: 15))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.webSearch)
                        .submitLabel(.go)
                        .focused($editingAddress)
                        .accessibilityLabel("Address and search, \(tab.displayTitle)")
                        .onSubmit {
                            guard let url = BrowserSession.destination(for: address) else { return }
                            editingAddress = false
                            tab.visit(url)
                        }
                } else {
                    Button {
                        address = tab.address
                        editingAddress = true
                    } label: {
                        Text(tab.siteName ?? tab.displayTitle)
                            .font(.system(size: 15, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Address and search, \(tab.displayTitle)")
                }

                if editingAddress {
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
                        editingAddress = false
                        address = tab.address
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
            .background(.primary.opacity(0.07), in: Capsule())
            .overlay(alignment: .bottom) {
                AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 1)
            }

            if !editingAddress {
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

    private func compactControls(for tab: BrowserTab) -> some View {
        HStack(spacing: 4) {
            if !tab.isOnStartPage {
                iconButton("chevron.left", "Back", disabled: tab.page.backForwardList[-1] == nil) {
                    tab.move(-1)
                }
                if !tab.isShowingHomepage(session.library.homepage) {
                    iconButton("house", "Home", width: 28) {
                        animateControls {
                            session.goHome()
                            toolbarExpanded = true
                        }
                    }
                }
            }
            Button {
                animateControls { toolbarExpanded = true }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: tab.isOnStartPage ? "magnifyingglass" : "globe")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(tab.siteName ?? "Search")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, minHeight: 34)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Expand toolbar, \(tab.displayTitle)")
            .accessibilityValue(tab.transition.awaitingPresentation ? "Loading" : "")
            .overlay(alignment: .bottom) {
                AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)
            }

            if session.tabs.count > 1 {
                Button {
                    session.active.captureThumbnail()
                    showingTabGrid = true
                } label: {
                    Text("\(session.tabs.count)")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(.primary.opacity(contrast == .increased ? 0.16 : 0.10), in: Capsule())
                        .overlay {
                            if contrast == .increased {
                                Capsule().strokeBorder(.primary.opacity(0.45), lineWidth: 1)
                            }
                        }
                        .frame(minHeight: 34)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("browserViewport")) }) { frame in
                    if !frame.isEmpty { tabsButtonFrame = frame }
                }
                .accessibilityLabel("\(session.tabs.count) open tabs")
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
    let isHidden: Bool
    let canSwipeTabs: Bool
    let canDragVertically: Bool
    let canLongPress: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    let onTabSwipeStart: () -> Void
    let onTabSwipeStep: (Int) -> Void
    let onTabSwipeEnd: () -> Void
    let onFlickUpCloseTab: () -> Void
    let onSwipeDownHideToolbar: () -> Void
    let onLongPressTabGrid: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var verticalDragOffset: CGFloat = 0
    @State private var gestureMode: ToolbarGestureMode = .undecided
    @State private var longPressTriggered = false

    private var flickProgress: CGFloat {
        min(1, max(0, -verticalDragOffset / 60))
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
            .frame(maxWidth: useCompactWidth ? 250 : 540)
            .contentShape(Capsule())
            .highPriorityGesture(drag)
            .highPriorityGesture(longPress)
            .padding(.horizontal, 14)
            .padding(.top, dockAtTop ? 8 : 0)
            .padding(.bottom, dockAtTop ? 0 : 10)
            .scaleEffect(1 - flickProgress * 0.04)
            .opacity(isHidden ? 0 : (1 - flickProgress * 0.28 - hideDragProgress * 0.4))
            .offset(y: isHidden ? (dockAtTop ? -100 : 110) : verticalDragOffset)
            .allowsHitTesting(!isHidden)
            if dockAtTop { Spacer(minLength: 0) }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14), value: useCompactWidth)
        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14), value: isExpanded)
        .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.08), value: isHidden)
        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.12), value: dockAtTop)
    }

    @ViewBuilder
    private func surface<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        if reduceTransparency || contrast == .increased {
            inner()
                .frame(height: 50)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.78 : 0.24))
                }
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        } else {
            inner()
                .frame(height: 50)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        let dx = value.translation.width
        let dy = value.translation.height

        if gestureMode == .undecided {
            if canSwipeTabs && abs(dx) >= 14 && abs(dx) > abs(dy) * 1.4 {
                gestureMode = .tabSwipe
                onTabSwipeStart()
            } else if canDragVertically && abs(dy) >= 14 && abs(dy) > abs(dx) * 1.4 {
                gestureMode = .verticalDrag
            }
        }

        switch gestureMode {
        case .tabSwipe:
            onTabSwipeStep(Int((dx / 64).rounded()))
        case .verticalDrag:
            // Upward flick closes the current tab; downward swipe hides the toolbar fullscreen.
            verticalDragOffset = max(-84, min(90, dy * 0.65))
        case .undecided:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        let mode = gestureMode
        gestureMode = .undecided

        switch mode {
        case .tabSwipe:
            onTabSwipeEnd()
        case .verticalDrag:
            let shouldClose = value.translation.height < -56 || value.predictedEndTranslation.height < -110
            let shouldHide = value.translation.height > 40 || value.predictedEndTranslation.height > 85
            withAnimation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.12)) {
                verticalDragOffset = 0
            }
            if shouldClose {
                onFlickUpCloseTab()
            } else if shouldHide {
                onSwipeDownHideToolbar()
            }
        case .undecided:
            verticalDragOffset = 0
        }
    }
}
