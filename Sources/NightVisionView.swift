import AppKit
import SwiftUI
import WebKit

struct NightVisionView: View {
    let library: BrowserLibrary
    @State private var session = NightVisionSession()
    @State private var addressInput = ""
    @State private var showingMenu = false
    @State private var showingAssistant = false
    @State private var showingProxy = false
    @FocusState private var addressFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var activeTab: NightVisionTab? { session.activeTab }
    private let proxy = NightVisionProxySettings.shared
    private let options = NightVisionOptions.shared

    private static let nightAccent = Color(red: 0.32, green: 0.84, blue: 0.68)
    private static let smokedTint = Color(red: 0.02, green: 0.03, blue: 0.06)

    var body: some View {
        HStack(spacing: 0) {
            browser
            if showingAssistant, let tab = activeTab {
                NightVisionAssistantPanel(tab: tab, accent: Self.nightAccent) { showingAssistant = false }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 660, minHeight: 420)
        .preferredColorScheme(.dark)
        .navigationTitle(activeTab.map { "NightVision — \($0.displayTitle)" } ?? "NightVision")
        .focusedSceneValue(\.browserActions, activeTab.map(commandActions))
        .sheet(isPresented: $showingProxy) { NightVisionProxyPanel() }
        .onAppear {
            addressInput = activeTab?.address ?? ""
            addressFocused = activeTab?.isOnStartPage == true
        }
        .onDisappear { session.shutdown() }
        .onChange(of: session.activeTabID) { addressInput = activeTab?.address ?? "" }
        .onChange(of: activeTab?.address ?? "") { _, newAddress in
            if !addressFocused { addressInput = newAddress }
        }
        .task(id: session.downloadNotice) {
            guard session.downloadNotice != nil else { return }
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled { session.downloadNotice = nil }
        }
    }

    private var browser: some View {
        ZStack {
            nightBackdrop
            if let tab = activeTab {
                if tab.isOnStartPage { startPage(for: tab) } else { webViewport(for: tab) }
            }
        }
        .overlay(alignment: .top) {
            Color.clear
                .frame(width: 94, height: 8)
                .contentShape(.rect)
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
                .accessibilityHidden(true)
        }
        .overlay {
            HoverWindowControls(videoFullscreen: false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .topTrailing) {
            if let notice = session.downloadNotice {
                Text(verbatim: notice)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background { darkLiquidGlass(cornerRadius: 14) }
                    .padding(18)
            }
        }
        .overlay(alignment: .bottom) {
            if let tab = activeTab {
                floatingToolbar(for: tab)
                    .padding(.bottom, 16)
                    .padding(.horizontal, 18)
            }
        }
    }

    // MARK: - Actions

    private func openTab() {
        session.newTab()
        addressInput = ""
        addressFocused = true
    }

    private func close(_ tab: NightVisionTab) {
        if session.close(tab) { dismiss() }
    }

    private func burn(_ tab: NightVisionTab) {
        session.burn(tab)
        addressInput = ""
        addressFocused = true
    }

    private func openInRen(_ url: URL) {
        let tab = BrowserTab(library: library)
        tab.visit(url)
        openWindow(id: "detached-browser", value: DetachedTabHandoff.shared.stage(tab: tab, placement: nil))
    }

    /// Lets the menu bar's tab and page commands work in this window.
    private func commandActions(for tab: NightVisionTab) -> BrowserActions {
        let onPage = !tab.isOnStartPage
        let several = session.tabs.count > 1
        return BrowserActions(
            state: .init(tabID: tab.id, canToggleToolbar: false, canCycleTabs: several,
                         canZoomIn: onPage, canZoomOut: onPage, canResetZoom: onPage,
                         canBookmark: false, canUsePageTools: false, showingFind: false),
            focusAddress: { addressFocused = true },
            toggleControls: {},
            toggleToolbarExpansion: nil,
            recenterToolbar: {},
            newTab: openTab,
            closeTab: { close(tab) },
            nextTab: several ? { session.selectNext(1) } : nil,
            previousTab: several ? { session.selectNext(-1) } : nil,
            reload: { tab.reloadOrStop() },
            zoomIn: onPage ? { tab.zoom(by: 0.1) } : nil,
            zoomOut: onPage ? { tab.zoom(by: -0.1) } : nil,
            resetZoom: onPage ? { tab.zoom(by: nil) } : nil,
            openStartPage: { tab.goHome() },
            bookmarkPage: nil,
            toggleReaderMode: nil,
            findInPage: nil,
            findNext: nil,
            findPrevious: nil
        )
    }

    // MARK: - Backdrop & Start Page

    private var nightBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.025, green: 0.032, blue: 0.055),
                    Color(red: 0.04, green: 0.052, blue: 0.082),
                    Color(red: 0.018, green: 0.024, blue: 0.04)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [
                    Self.nightAccent.opacity(0.09),
                    Color(red: 0.14, green: 0.22, blue: 0.42).opacity(0.06),
                    .clear
                ],
                center: .top,
                startRadius: 20,
                endRadius: 560
            )
        }
        .ignoresSafeArea()
    }

    private func startPage(for tab: NightVisionTab) -> some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 56)

                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Self.smokedTint.opacity(0.8))
                            .frame(width: 64, height: 64)
                            .overlay {
                                Circle()
                                    .strokeBorder(Self.nightAccent.opacity(0.35), lineWidth: 1)
                            }
                            .shadow(color: Self.nightAccent.opacity(0.22), radius: 18)
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Self.nightAccent)
                    }

                    Text("NightVision")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.95))

                    Text("Each tab keeps its own cookies and forgets them when you close or burn it")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))

                    proxyBadge
                        .padding(.top, 2)
                }

                // What the window does, in darker Liquid Glass
                HStack(spacing: 10) {
                    featurePill(icon: "square.on.square.dashed", text: "Isolated Tabs")
                    featurePill(icon: "hand.raised.fill", text: "Strict Blocking")
                    featurePill(icon: "flame.fill", text: "Burn Anytime")
                }

                // Read-only quick-launch bookmarks from library
                if !library.bookmarks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Quick Launch")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                            .padding(.leading, 4)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 180), spacing: 10)], spacing: 10) {
                            ForEach(library.bookmarks.prefix(12)) { bookmark in
                                Button {
                                    // The address bar only follows the page while it isn't focused.
                                    addressFocused = false
                                    tab.visit(bookmark.url)
                                    addressInput = tab.address
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "globe")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(Self.nightAccent.opacity(0.85))
                                        Text(bookmark.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.88))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 38)
                                    .background {
                                        darkLiquidGlass(cornerRadius: 13)
                                    }
                                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxWidth: 680)
                    .padding(.top, 6)
                }

                Spacer(minLength: 100)
            }
            .padding(.horizontal, 36)
            .frame(maxWidth: .infinity)
        }
    }

    private var proxyBadge: some View {
        Button { showingProxy = true } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(proxy.active == nil || proxy.needsPassword ? Color.orange : Self.nightAccent)
                    .frame(width: 6, height: 6)
                Text(proxyStatus)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background { darkLiquidGlass(cornerRadius: 999) }
        }
        .buttonStyle(.plain)
    }

    private var proxyStatus: String {
        guard let active = proxy.active else { return "Sites can see your IP address · Set up a proxy" }
        return proxy.needsPassword ? "Proxy password needed" : "Using proxy \(active.host)"
    }

    private func featurePill(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Self.nightAccent.opacity(0.9))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.76))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background { darkLiquidGlass(cornerRadius: 999) }
    }

    // MARK: - Web page

    private func webViewport(for tab: NightVisionTab) -> some View {
        ZStack {
            if let webView = tab.webView {
                NightVisionWebHost(webView: webView)
            }
            if let error = tab.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.orange)
                    Text("Couldn’t load page")
                        .font(.system(size: 15, weight: .semibold))
                    Text(error)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    HStack {
                        if tab.insecureAddress != nil {
                            Button("Load Without Encryption") { tab.loadWithoutHTTPS() }
                                .help("This site may only support HTTP. Others on the network could see or change the page.")
                        }
                        if proxy.active != nil { Button("Proxy Settings…") { showingProxy = true } }
                        Button("Try Again") { tab.reloadOrStop() }
                            .buttonStyle(.borderedProminent)
                            .tint(Self.nightAccent)
                    }
                }
                .padding(24)
                .background { darkLiquidGlass(cornerRadius: 18) }
            }
        }
    }

    // MARK: - Darker Liquid Glass Floating Toolbar

    private func floatingToolbar(for tab: NightVisionTab) -> some View {
        HStack(spacing: 4) {
            // Navigation controls
            HStack(spacing: 1) {
                toolbarIcon("chevron.left", "Back", disabled: !tab.canGoBack) { tab.goBack() }
                toolbarIcon("chevron.right", "Forward", disabled: !tab.canGoForward) { tab.goForward() }
                toolbarIcon("house", "Start Page") {
                    tab.goHome()
                    addressInput = ""
                    addressFocused = true
                }
            }

            // Tab pills + active address bar
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(session.tabs) { candidate in
                        let isActive = candidate.id == tab.id
                        if isActive {
                            activeTabPill(candidate)
                        } else {
                            inactiveTabPill(candidate)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: 560)

            toolbarIcon("plus", "New Tab", action: openTab)
            toolbarIcon("sparkles", "Assistant") { showingAssistant.toggle() }
            toolbarIcon("flame", "Burn This Tab and Its Data") { burn(tab) }

            Button {
                showingMenu.toggle()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showingMenu, arrowEdge: .top) {
                nightVisionMenu(for: tab)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background {
            darkLiquidGlass(cornerRadius: 22, interactive: true)
        }
        .shadow(color: .black.opacity(0.55), radius: 26, y: 10)
    }

    private func activeTabPill(_ tab: NightVisionTab) -> some View {
        HStack(spacing: 6) {
            Image(systemName: tab.isOnStartPage ? "eye.slash.fill" : tab.isSecure ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tab.isOnStartPage || tab.isSecure ? Self.nightAccent : .orange)

            TextField("Search or enter URL privately…", text: $addressInput)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.94))
                .focused($addressFocused)
                .onSubmit {
                    guard let destination = BrowserSession.destination(for: addressInput, searchPage: .duckDuckGo) else { return }
                    addressFocused = false
                    tab.visit(destination)
                    // The field still counts as focused here, so it wouldn't pick up the new address.
                    addressInput = tab.address
                }
                .onExitCommand {
                    addressInput = tab.address
                    addressFocused = false
                }

            if tab.isLoading {
                Button { tab.reloadOrStop() } label: {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Stop")
            } else if !tab.isOnStartPage {
                Button { tab.reloadOrStop() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Reload")
            }

            Button {
                close(tab)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("Close Tab")
        }
        .padding(.horizontal, 11)
        .frame(minWidth: 230, maxWidth: 340, minHeight: 30, maxHeight: 30)
        .background {
            Capsule()
                .fill(Color.white.opacity(0.08))
                .overlay {
                    Capsule()
                        .strokeBorder(Self.nightAccent.opacity(0.32), lineWidth: 0.8)
                }
        }
    }

    private func inactiveTabPill(_ tab: NightVisionTab) -> some View {
        HStack(spacing: 4) {
            Button {
                session.select(tab)
            } label: {
                Text(tab.displayTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 10)
                    .frame(minWidth: 68, maxWidth: 130, minHeight: 28, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                close(tab)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 4)
        }
        .frame(height: 28)
        .background {
            Capsule()
                .fill(Color.white.opacity(0.05))
        }
    }

    private func toolbarIcon(_ symbol: String, _ label: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(disabled ? 0.25 : 0.85))
                .frame(width: 28, height: 30)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private func nightVisionMenu(for tab: NightVisionTab) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "eye.slash.fill")
                    .foregroundStyle(Self.nightAccent)
                Text("NightVision")
                    .font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)

            Divider()

            menuButton(proxy.active == nil ? "Set Up Proxy…" : "Proxy Settings…", icon: "network") {
                showingMenu = false
                showingProxy = true
            }
            menuButton(options.maximumProtection ? "Turn Off Maximum Protection" : "Turn On Maximum Protection",
                       icon: "shield.lefthalf.filled") {
                showingMenu = false
                options.maximumProtection.toggle()
            }
            .help("Hides graphics hardware from sites. Maps, games and 3D pages may not work.")
            if proxy.active == nil {
                menuButton(options.allowsVideoCalls ? "Block Video Calls" : "Allow Video Calls", icon: "video") {
                    showingMenu = false
                    options.allowsVideoCalls.toggle()
                }
                .help("Video calls use WebRTC, which can show sites your IP address.")
            }
            menuButton(session.preferDarkPages ? "Request Light Pages" : "Request Dark Pages",
                       icon: session.preferDarkPages ? "sun.max" : "moon.fill") {
                showingMenu = false
                session.preferDarkPages.toggle()
            }

            if let url = tab.url {
                menuButton("Copy Page Text", icon: "doc.on.doc") {
                    showingMenu = false
                    Task {
                        let text = await tab.pageText()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
                menuButton("Open in Regular Ren Window", icon: "macwindow") {
                    showingMenu = false
                    openInRen(url)
                }
            }

            Divider()

            menuButton("Burn All Tabs", icon: "flame") {
                showingMenu = false
                session.burnAll()
                addressInput = ""
            }
        }
        .padding(8)
        .frame(width: 270)
    }

    private func menuButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Darker Liquid Glass Surface

    @ViewBuilder
    private func darkLiquidGlass(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            shape
                .fill(Color(red: 0.05, green: 0.06, blue: 0.09))
                .overlay {
                    shape.strokeBorder(Self.nightAccent.opacity(0.28), lineWidth: 1)
                }
        } else {
            let glass = interactive
                ? Glass.regular.tint(Self.smokedTint.opacity(0.76)).interactive()
                : Glass.regular.tint(Self.smokedTint.opacity(0.72))
            shape
                .fill(Self.smokedTint.opacity(0.58))
                .glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Self.nightAccent.opacity(0.32),
                                Color.white.opacity(0.10),
                                Color.white.opacity(0.04)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                }
        }
    }
}

/// Shows the active tab's web view. Each tab keeps its own, so switching tabs
/// doesn't reload the page.
private struct NightVisionWebHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ host: NSView, context: Context) {
        // WebKit moves the view to its own window while a video is full screen.
        guard webView.superview !== host, webView.fullscreenState == .notInFullscreen else { return }
        for view in host.subviews { view.removeFromSuperview() }
        webView.frame = host.bounds
        webView.autoresizingMask = [.width, .height]
        host.addSubview(webView)
    }
}
