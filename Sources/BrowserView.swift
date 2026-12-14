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

struct BrowserView: View {
    @State private var session: BrowserSession
    @State private var address = ""
    @State private var showsControls = true
    @State private var toolbarExpanded = true
    @State private var pointerOverToolbar: Bool?
    @State private var toolbarAnchor = FloatingToolbarLayout.bottomCenter
    @State private var requestedAddressFocus: AddressFocusRequest?
    @State private var tabSwitcher: TabSwitcherState?
    @State private var pinchProgress: CGFloat = 0
    @State private var viewportSize: CGSize = .zero
    @State private var tabBarFrames: [UUID: CGRect] = [:]
    @State private var minimizingFlight: MinimizingTabFlight?
    @State private var minimizeTask: Task<Void, Never>?
    @State private var pinchSnapshot: PlatformImage?
    @State private var pinchSnapshotTask: Task<Void, Never>?
    @FocusState private var editingTabID: UUID?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(library: BrowserLibrary) {
        _session = State(initialValue: BrowserSession(library: library))
    }

    private var tabStripPinned: Bool {
        session.active.isOnStartPage || session.active.isShowingHomepage(session.library.homepage)
    }

    private var tabStripVisible: Bool {
        tabStripPinned || toolbarExpanded || editingTabID != nil
    }

    var body: some View {
        let tab = session.active
        let actions = commandActions(for: tab)
        let content = pageContent(for: tab)
            .id(tab.id)
            .overlay(alignment: .top) {
                if tab.page.fullscreenState == .notInFullscreen { windowDragArea }
            }
            .overlay {
                HoverWindowControls(videoFullscreen: tab.page.fullscreenState != .notInFullscreen)
                    .accessibilityHidden(true)
            }
            .overlay {
                if showsControls && tab.page.fullscreenState == .notInFullscreen { floatingToolbar }
            }
            .overlay {
                if let minimizingFlight {
                    MinimizingTabFlightView(flight: minimizingFlight, contrast: contrast)
                }
            }
            .overlay {
                if let tabSwitcher, session.tabs.count > 1, tab.page.fullscreenState == .notInFullscreen {
                    TabSwitcherOverlay(
                        tabs: session.tabs,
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
            .onAppear { session.openInitialPage() }
            .onChange(of: session.library.crispType) { session.updateCrispType() }
            .onChange(of: session.library.scrollBoostEnabled) { session.updatePerformanceSettings() }
            .onChange(of: session.library.trackerBlockingEnabled) { session.updatePerformanceSettings() }
            .onChange(of: session.library.globalPrivacyControlEnabled) { session.updatePerformanceSettings() }
            // Scroll start/stop is read inside this modifier so it never re-runs the whole window body.
            .modifier(ToolbarHoverTask(session: session, pointer: pointerOverToolbar) { await updateToolbarHover() })
            .onChange(of: tab.page.fullscreenState) {
                if tab.page.fullscreenState != .notInFullscreen {
                    resetToolbarHover()
                    tabSwitcher = nil
                }
            }
            .onChange(of: tab.id) { address = tab.address }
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
                                available: session.tabs.count > 1 && tab.page.fullscreenState == .notInFullscreen,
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

    private func pageContent(for tab: BrowserTab) -> some View {
        let collapsible = tabStripVisible && !tabStripPinned
        let cover = tab.transition.cover
        let holdingStartPage = if case .startPage = cover { true } else { false }
        let showsStartPage = tab.isOnStartPage || holdingStartPage
        let fade: Animation? = reduceMotion ? nil : .easeOut(duration: 0.24)

        return ZStack {
            if showsStartPage || pinchProgress > 0 {
                StartPageView(
                    library: session.library,
                    openBookmark: tab.visit,
                    openBookmarkInBackground: { url in
                        session.openInNewTab(url, activate: false)
                    }
                )
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
            PageWebView(tab: tab, session: session, collapsible: collapsible, onCollapse: collapseToolbar)
                .clipShape(.rect(cornerRadius: reduceMotion ? 0 : pinchProgress * 18))
                .scaleEffect(reduceMotion ? 1 : 1 - pinchProgress * 0.14)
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
        .animation(cover == nil ? fade : nil, value: cover == nil)
    }

    private func commandActions(for tab: BrowserTab) -> BrowserActions {
        let canBookmark = tab.page.url.flatMap { BrowserLibrary.webURL($0.absoluteString) } != nil
        let toggle: (() -> Void)? = tabStripPinned ? nil : { toggleToolbarExpansion() }
        let canZoomIn = !tab.isOnStartPage && tab.zoomPercent < 200
        let canZoomOut = !tab.isOnStartPage && tab.zoomPercent > 50
        let canResetZoom = !tab.isOnStartPage && tab.zoomPercent != 100
        return BrowserActions(
            state: .init(tabID: tab.id, canToggleToolbar: toggle != nil, canCycleTabs: session.tabs.count > 1,
                         canZoomIn: canZoomIn, canZoomOut: canZoomOut, canResetZoom: canResetZoom,
                         canBookmark: canBookmark),
            focusAddress: focusAddress,
            toggleControls: toggleControls,
            toggleToolbarExpansion: toggle,
            recenterToolbar: recenterToolbar,
            newTab: openTab,
            closeTab: { closeActiveOrSwitcherTab(tab) },
            nextTab: session.tabs.count > 1 ? { cycleTab(forward: true) } : nil,
            previousTab: session.tabs.count > 1 ? { cycleTab(forward: false) } : nil,
            reload: { tab.reloadOrStop() },
            zoomIn: canZoomIn ? { tab.setZoom(tab.zoomPercent + 10) } : nil,
            zoomOut: canZoomOut ? { tab.setZoom(tab.zoomPercent - 10) } : nil,
            resetZoom: canResetZoom ? { tab.setZoom(100) } : nil,
            openStartPage: { showTabs { tab.showStartPage() } },
            bookmarkPage: canBookmark ? { bookmark(tab) } : nil
        )
    }

    private var floatingToolbar: some View {
        DraggableFloatingToolbar(
            anchor: $toolbarAnchor,
            isExpanded: tabStripVisible,
            isPinned: tabStripPinned,
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            onPointerChange: { pointerOverToolbar = $0 },
            onExitCommand: collapseToolbar,
            onNewTab: openTab,
            onGripTap: tabStripPinned ? recenterToolbar : toggleToolbarExpansion
        ) {
            navigationControls
            Divider().frame(height: 16)
            tabStrip
        } compactContent: {
            compactControls
        }
    }

    private var compactControls: some View {
        let tab = session.active
        return HStack(spacing: 4) {
            iconButton("chevron.left", "Back", disabled: tab.page.backForwardList[-1] == nil) {
                tab.move(-1)
            }
            Button {
                setToolbarExpanded(true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: tab.isOnStartPage ? "magnifyingglass" : "globe")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(tab.page.url?.host() ?? "Search or enter URL")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Expand toolbar")
            .accessibilityLabel("Expand toolbar, \(tab.displayTitle)")
            .accessibilityValue(tab.transition.awaitingPresentation ? "Loading" : "")
            .overlay(alignment: .bottom) {
                AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                    .padding(.horizontal, 9)
                    .padding(.bottom, 2)
            }

            if session.tabs.count > 1 {
                Button {
                    setToolbarExpanded(true)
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
                        .frame(minHeight: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("\(session.tabs.count) open tabs")
                .accessibilityLabel("\(session.tabs.count) open tabs, expand toolbar")
            }
        }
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
        GeometryReader { viewport in
            let spacing: CGFloat = 4
            let widths = tabWidths(in: viewport.size.width, spacing: spacing)
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: spacing) {
                        ForEach(session.tabs) { tab in
                            let isActive = tab === session.active
                            tabItem(tab, isActive: isActive)
                                .frame(width: isActive ? widths.active : widths.inactive)
                                .background {
                                    Capsule().fill(isActive ? activeTabTint : .primary.opacity(0.06))
                                }
                                .opacity(minimizingFlight?.tabID == tab.id ? 0 : 1)
                                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("browserViewport")) }) { frame in
                                    guard !frame.isEmpty else { return }
                                    tabBarFrames[tab.id] = frame
                                    launchMinimizeFlight(for: tab.id, to: frame)
                                }
                                .id(tab.id)
                        }
                    }
                    .padding(.horizontal, spacing)
                    .frame(height: viewport.size.height)
                }
                .scrollIndicators(.hidden)
                .onChange(of: session.active.id, initial: true) { _, id in
                    animateControls { scroll.scrollTo(id) }
                }
            }
        }
    }

    private var activeTabTint: Color {
        .blue.opacity(contrast == .increased ? 0.26 : 0.18)
    }

    private func tabWidths(in width: CGFloat, spacing: CGFloat) -> (active: CGFloat, inactive: CGFloat) {
        let inactiveCount = CGFloat(session.tabs.count - 1)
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
        let iconColor: Color = isInsecure ? .orange : .secondary
        return HStack(spacing: 4) {
            Image(systemName: iconSymbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(iconColor)
                .help(isInsecure ? "Connection is not secure" : "")
                .accessibilityLabel(isInsecure ? "Connection is not secure" : "")
                .accessibilityHidden(!isInsecure)
            TextField("Search or enter URL", text: $address)
                .textFieldStyle(.plain)
                .focused($editingTabID, equals: tab.id)
                .accessibilityLabel("Address and search, \(tab.displayTitle)")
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
                    tab.visit(url)
                    collapseToolbar()
                }
                .onExitCommand {
                    address = tab.address
                    collapseToolbar()
                }
            iconButton(tab.page.isLoading ? "xmark" : "arrow.clockwise",
                       tab.page.isLoading ? "Stop Loading" : "Reload", width: 24) {
                tab.reloadOrStop()
            }
        }
        .padding(.leading, 11)
        .overlay(alignment: .bottom) {
            AddressLoadingGlow(waiting: tab.transition.awaitingPresentation)
                .padding(.leading, 11)
                .padding(.bottom, 1)
        }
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
            session.newTab()
            requestedAddressFocus = AddressFocusRequest(tabID: session.active.id, selectAll: false)
            showsControls = true
            toolbarExpanded = true
        }
    }

    private func cycleTab(forward: Bool) {
        showTabs { session.cycleTab(forward: forward) }
    }

    private func handleTabSwipe(_ event: TabSwipeEvent) {
        switch event {
        case .changed(let offset):
            if tabSwitcher == nil {
                if session.active.thumbnail == nil { session.active.captureThumbnail() }
                let anchor = session.tabs.firstIndex(where: { $0 === session.active }) ?? 0
                withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.0)) {
                    tabSwitcher = TabSwitcherState(anchorIndex: anchor, offset: offset)
                }
            } else {
                tabSwitcher?.offset = offset
            }
        case .committed(let offset):
            let anchor = tabSwitcher?.anchorIndex ?? (session.tabs.firstIndex(where: { $0 === session.active }) ?? 0)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                tabSwitcher = nil
            }
            guard !session.tabs.isEmpty else { return }
            let targetIndex = min(max(anchor + offset, 0), session.tabs.count - 1)
            let targetTab = session.tabs[targetIndex]
            if targetTab !== session.active {
                showTabs { session.select(targetTab) }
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
        guard !session.isScrolling, let pointerOverToolbar else { return }
        if pointerOverToolbar {
            guard showsControls, session.active.page.fullscreenState == .notInFullscreen else { return }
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
        animateControls { session.close(tab) }
    }

    private func closeActiveOrSwitcherTab(_ activeTab: BrowserTab) {
        guard let switcher = tabSwitcher else {
            close(activeTab)
            return
        }
        guard !session.tabs.isEmpty else { return }
        let selectedIndex = min(max(switcher.anchorIndex + switcher.offset, 0), session.tabs.count - 1)
        let previousCount = session.tabs.count
        let target = session.tabs[selectedIndex]
        animateControls {
            session.close(target)
            if previousCount <= 2 {
                tabSwitcher = nil
            } else if selectedIndex >= session.tabs.count {
                tabSwitcher?.anchorIndex = max(0, switcher.anchorIndex - 1)
            }
        }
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

    private func animateControls(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.08), action)
    }
}

private struct DraggableFloatingToolbar<Expanded: View, Compact: View>: View {
    @Binding var anchor: CGPoint
    let isExpanded: Bool
    let isPinned: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    let onPointerChange: (Bool) -> Void
    let onExitCommand: () -> Void
    let onNewTab: () -> Void
    let onGripTap: () -> Void
    @ViewBuilder let expandedContent: () -> Expanded
    @ViewBuilder let compactContent: () -> Compact

    @GestureState private var translation: CGSize = .zero

    private var showsExpanded: Bool {
        isExpanded || translation != .zero
    }

    var body: some View {
        GeometryReader { viewport in
            let layout = FloatingToolbarLayout(viewport: viewport.size, expanded: showsExpanded)
            let center = layout.center(for: anchor, translation: translation)
            surface {
                HStack(spacing: 2) {
                    if showsExpanded {
                        expandedContent()
                    } else {
                        compactContent()
                    }
                    Button(action: onNewTab) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 30)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("New Tab")
                    .accessibilityLabel("New Tab")
                    grip(layout)
                }
                .padding(.horizontal, 7)
                .frame(width: layout.width)
            }
            .onExitCommand(perform: onExitCommand)
            .contentShape(Capsule())
            .background {
                ToolbarPointerTracker(onChange: onPointerChange)
                    .accessibilityHidden(true)
            }
            .position(center)
        }
        .coordinateSpace(name: "floatingToolbar")
    }

    private func grip(_ layout: FloatingToolbarLayout) -> some View {
        let label = isPinned ? "Center toolbar" : (showsExpanded ? "Collapse toolbar" : "Expand toolbar")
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
            .gesture(drag.exclusively(before: TapGesture().onEnded { onGripTap() }))
            .help("Drag or fling to move. Click to \(label.lowercased()).")
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onGripTap() }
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
                WebViewTuning(zoomPercent: tab.zoomPercent, isStartPage: tab.isOnStartPage)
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

    static func == (lhs: BrowserActions, rhs: BrowserActions) -> Bool { lhs.state == rhs.state }
}

extension FocusedValues {
    @Entry var browserActions: BrowserActions?
}
