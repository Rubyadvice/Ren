import AppKit
import SwiftUI

@MainActor
@Observable
final class TabTearOffPreviewModel {
    var title: String = ""
    var subtitle: String = ""
    var thumbnail: PlatformImage?
    var siteTint: Color?
    var isStartPage: Bool = false
    var pillWidth: CGFloat = 140
    var isDetached: Bool = false
    var isCommitting: Bool = false
    var colorScheme: ColorScheme = .dark
    var reduceMotion: Bool = false
    var reduceTransparency: Bool = false
    var highContrast: Bool = false
}

/// Manages a screen-level floating preview panel and AppKit mouse tracking for
/// tearing a tab out of the toolbar into its own window.
///
/// Using an independent borderless `NSPanel` instead of an in-window SwiftUI
/// `.overlay` lets the dragged tab preview move freely outside the source
/// window and across displays without clipping. Tracking `.leftMouseDragged`
/// and `.leftMouseUp` through AppKit event monitors guarantees release is
/// always delivered even if SwiftUI's `DragGesture` is interrupted or the
/// pointer leaves the source window.
@MainActor
final class TabTearOffController {
    static let shared = TabTearOffController()

    static let detachedCardSize = CGSize(width: 236, height: 154)
    private static let panelSize = CGSize(width: 340, height: 260)

    private(set) var activeTabID: UUID?
    private(set) var isDetached: Bool = false

    private let model = TabTearOffPreviewModel()
    private var panel: NSPanel?
    private var startScreenPoint: CGPoint = .zero
    private var sourceWindowFrame: CGRect = .zero
    private var sourceWindowSize: CGSize = CGSize(width: 1100, height: 760)
    private var isSettling: Bool = false
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var settleTask: Task<Void, Never>?

    private var onStateChange: ((UUID?, Bool) -> Void)?
    private var onCommit: ((CGPoint, CGSize) -> Void)?

    private init() {}

    func begin(
        tab: BrowserTab,
        siteTint: Color?,
        pillWidth: CGFloat,
        startScreenPoint: CGPoint,
        sourceWindow: NSWindow?,
        colorScheme: ColorScheme,
        reduceMotion: Bool,
        reduceTransparency: Bool,
        highContrast: Bool,
        onStateChange: @escaping (UUID?, Bool) -> Void,
        onCommit: @escaping (CGPoint, CGSize) -> Void
    ) {
        if activeTabID != nil {
            cleanupImmediately()
        }
        settleTask?.cancel()
        settleTask = nil

        if tab.thumbnail == nil && !tab.isOnStartPage {
            tab.captureThumbnail()
        }

        self.activeTabID = tab.id
        self.isDetached = false
        self.isSettling = false
        self.startScreenPoint = startScreenPoint
        self.sourceWindowFrame = sourceWindow?.frame ?? .zero
        self.sourceWindowSize = sourceWindow?.frame.size ?? CGSize(width: 1100, height: 760)
        self.onStateChange = onStateChange
        self.onCommit = onCommit

        model.title = tab.siteName ?? tab.displayTitle
        model.subtitle = tab.page.url?.host() ?? "Start Page"
        model.thumbnail = tab.thumbnail
        model.siteTint = siteTint
        model.isStartPage = tab.isOnStartPage
        model.pillWidth = pillWidth
        model.isDetached = false
        model.isCommitting = false
        model.colorScheme = colorScheme
        model.reduceMotion = reduceMotion
        model.reduceTransparency = reduceTransparency
        model.highContrast = highContrast

        let mouse = NSEvent.mouseLocation
        let floatingPanel = ensurePanel()
        floatingPanel.appearance = sourceWindow?.effectiveAppearance ?? NSApp.effectiveAppearance
        floatingPanel.alphaValue = 1
        positionPanel(floatingPanel, centeredAt: mouse)
        floatingPanel.orderFrontRegardless()

        installEventMonitors()
        onStateChange(tab.id, false)
        updateLocation(mouse, tab: tab)
    }

    func updateFromGesture(tab: BrowserTab) {
        guard activeTabID == tab.id, !isSettling else { return }
        updateLocation(NSEvent.mouseLocation, tab: tab)
    }

    func endFromGesture(tabID: UUID) {
        guard activeTabID == tabID, !isSettling else { return }
        finish(commit: isDetached, dropScreenPoint: NSEvent.mouseLocation)
    }

    func cancelIfActive(tabID: UUID? = nil) {
        guard let activeTabID else { return }
        if let tabID, tabID != activeTabID { return }
        guard !isSettling else { return }
        finish(commit: false, dropScreenPoint: NSEvent.mouseLocation)
    }

    // MARK: - Tracking

    private func updateLocation(_ screenPoint: CGPoint, tab: BrowserTab? = nil) {
        guard activeTabID != nil, !isSettling else { return }

        if let tab, model.thumbnail == nil, let thumb = tab.thumbnail {
            model.thumbnail = thumb
        }

        if let panel {
            positionPanel(panel, centeredAt: screenPoint)
        }

        let dx = screenPoint.x - startScreenPoint.x
        let dy = screenPoint.y - startScreenPoint.y
        let distance = hypot(dx, dy)
        let outsideSourceWindow = !sourceWindowFrame.isEmpty && !sourceWindowFrame.contains(screenPoint)
        let nowDetached = outsideSourceWindow || abs(dy) > 42 || distance > 58

        if nowDetached != isDetached {
            isDetached = nowDetached
            if nowDetached {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            }
            withAnimation(model.reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.16)) {
                model.isDetached = nowDetached
            }
            onStateChange?(activeTabID, nowDetached)
        }
    }

    private func finish(commit: Bool, dropScreenPoint: CGPoint) {
        guard activeTabID != nil, !isSettling else { return }
        isSettling = true
        removeEventMonitors()

        let commitHandler = onCommit
        let stateHandler = onStateChange
        let windowSize = sourceWindowSize
        let reduceMotion = model.reduceMotion

        if commit {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.08)) {
                model.isCommitting = true
            }
            commitHandler?(dropScreenPoint, windowSize)

            settleTask?.cancel()
            settleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 10 : 210))
                guard let self, !Task.isCancelled else { return }
                self.panel?.orderOut(nil)
                self.activeTabID = nil
                self.isDetached = false
                self.isSettling = false
                self.onCommit = nil
                self.onStateChange = nil
                stateHandler?(nil, false)
            }
        } else {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.12)) {
                model.isDetached = false
            }
            if let panel {
                let targetOrigin = panelOrigin(centeredAt: startScreenPoint)
                if reduceMotion {
                    panel.setFrameOrigin(targetOrigin)
                    panel.orderOut(nil)
                } else {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.22
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panel.animator().setFrameOrigin(targetOrigin)
                        panel.animator().alphaValue = 0
                    }
                }
            }

            settleTask?.cancel()
            settleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 10 : 230))
                guard let self, !Task.isCancelled else { return }
                self.panel?.orderOut(nil)
                self.panel?.alphaValue = 1
                self.activeTabID = nil
                self.isDetached = false
                self.isSettling = false
                self.onCommit = nil
                self.onStateChange = nil
                stateHandler?(nil, false)
            }
        }
    }

    private func cleanupImmediately() {
        removeEventMonitors()
        settleTask?.cancel()
        settleTask = nil
        panel?.orderOut(nil)
        panel?.alphaValue = 1
        let stateHandler = onStateChange
        activeTabID = nil
        isDetached = false
        isSettling = false
        onCommit = nil
        onStateChange = nil
        stateHandler?(nil, false)
    }

    // MARK: - Event Monitors

    private func installEventMonitors() {
        removeEventMonitors()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            guard let self, self.activeTabID != nil, !self.isSettling else { return event }
            switch event.type {
            case .leftMouseDragged:
                self.updateLocation(NSEvent.mouseLocation)
            case .leftMouseUp:
                self.finish(commit: self.isDetached, dropScreenPoint: NSEvent.mouseLocation)
            case .keyDown where event.keyCode == 53: // Escape
                self.finish(commit: false, dropScreenPoint: NSEvent.mouseLocation)
                return nil
            default:
                break
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.activeTabID != nil, !self.isSettling else { return }
                switch event.type {
                case .leftMouseDragged:
                    self.updateLocation(NSEvent.mouseLocation)
                case .leftMouseUp:
                    self.finish(commit: self.isDetached, dropScreenPoint: NSEvent.mouseLocation)
                default:
                    break
                }
            }
        }
    }

    private func removeEventMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    // MARK: - Panel Construction

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let frame = NSRect(origin: .zero, size: Self.panelSize)
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let hosting = NSHostingView(rootView: TabTearOffPreviewView(model: model))
        hosting.frame = NSRect(origin: .zero, size: Self.panelSize)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        return panel
    }

    private func panelOrigin(centeredAt screenPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: screenPoint.x - Self.panelSize.width / 2,
            y: screenPoint.y - Self.panelSize.height / 2
        )
    }

    private func positionPanel(_ panel: NSPanel, centeredAt screenPoint: CGPoint) {
        panel.setFrameOrigin(panelOrigin(centeredAt: screenPoint))
    }
}

private struct TabTearOffPreviewView: View {
    let model: TabTearOffPreviewModel

    var body: some View {
        let siteTint = model.siteTint
        let cardWidth: CGFloat = model.isDetached ? TabTearOffController.detachedCardSize.width : model.pillWidth
        let cardHeight: CGFloat = model.isDetached ? TabTearOffController.detachedCardSize.height : 30
        let cornerRadius: CGFloat = model.isDetached ? 18 : 15

        ZStack {
            if model.isDetached {
                VStack(spacing: 0) {
                    ZStack {
                        if let thumbnail = model.thumbnail {
                            Image(platformImage: thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: cardWidth, height: cardHeight - 36)
                                .clipped()
                        } else {
                            LinearGradient(
                                colors: [
                                    (siteTint ?? Color.accentColor).opacity(model.colorScheme == .dark ? 0.24 : 0.18),
                                    Color(nsColor: .windowBackgroundColor).opacity(0.65)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            VStack(spacing: 6) {
                                Image(systemName: model.isStartPage ? "sparkles" : "globe")
                                    .font(.system(size: 22, weight: .light))
                                    .foregroundStyle(siteTint?.opacity(0.90) ?? .secondary)
                                Text(model.subtitle)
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
                        Text(model.title)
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
                    Image(systemName: model.isStartPage ? "magnifyingglass" : "globe")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(siteTint?.opacity(0.92) ?? .secondary)
                    Text(model.title)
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
            if model.reduceTransparency || model.highContrast {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder((siteTint ?? .primary).opacity(0.45), lineWidth: 1)
                    }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill((siteTint ?? Color.accentColor).opacity(model.colorScheme == .dark ? 0.16 : 0.12))
                    .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        (siteTint ?? .white).opacity(model.colorScheme == .dark ? 0.42 : 0.55),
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
            color: (siteTint ?? .black).opacity(model.isDetached ? 0.24 : 0.18),
            radius: model.isDetached ? 24 : 12,
            y: model.isDetached ? 12 : 5
        )
        .scaleEffect(model.isCommitting ? 1.16 : (model.isDetached ? 1.0 : 1.04))
        .opacity(model.isCommitting ? 0 : 1)
        .animation(model.reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.16), value: model.isDetached)
        .animation(model.reduceMotion ? nil : .easeOut(duration: 0.20), value: model.isCommitting)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(model.colorScheme)
    }
}
