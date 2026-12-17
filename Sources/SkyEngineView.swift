import MetalKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Shared state

/// Settings and live readings for the sky engine, shared by every start page.
/// `skyLuminance` and `dominantTint` describe what is on screen, so UI on top can stay readable.
@MainActor
@Observable
final class SkyEnvironment {
    static let shared = SkyEnvironment()

    // Debug HUD overrides (not persisted).
    var overrideScene: WeatherSkyScene?
    /// Local hour 0–24 to show instead of now.
    var overrideHour: Double?

    // Persisted settings.
    var tier: SkyQualityTier {
        didSet { UserDefaults.standard.set(tier.rawValue, forKey: "skyQualityTier") }
    }
    var lensEffects: Bool {
        didSet { UserDefaults.standard.set(lensEffects, forKey: "skyLensEffects") }
    }
    var hudVisible: Bool {
        didSet { UserDefaults.standard.set(hudVisible, forKey: "skyDebugHUD") }
    }

    // Readings.
    private(set) var skyLuminance: Double = 0.35
    private(set) var dominantTint: Color = Color(red: 0.3, green: 0.45, blue: 0.7)
    /// True while the sky is dark enough that light (white) content reads best. Has hysteresis.
    private(set) var prefersLightContent = true
    private(set) var fps: Double = 0
    private(set) var gpuMilliseconds: Double = 0
    private(set) var cloudResolution: Double = 1
    private(set) var gpuName = "—"
    private(set) var sunElevation: Double = 0
    private(set) var phase = ""
    private(set) var engineFailed = false

    private init() {
        let d = UserDefaults.standard
        tier = d.string(forKey: "skyQualityTier").flatMap(SkyQualityTier.init(rawValue:)) ?? .automatic
        lensEffects = d.object(forKey: "skyLensEffects") as? Bool ?? true
        hudVisible = d.bool(forKey: "skyDebugHUD")
    }

    /// The scene actually shown for a chosen setting.
    func resolvedScene(_ chosen: WeatherSkyScene) -> WeatherSkyScene {
        if let overrideScene { return overrideScene }
        return chosen == .automatic ? (LiveWeather.shared.scene ?? .clear) : chosen
    }

    /// The moment to light the sky for: now, or the HUD's hour today.
    func date(now: Date = Date()) -> Date {
        guard let hour = overrideHour else { return now }
        let start = Calendar.current.startOfDay(for: now)
        return start.addingTimeInterval(hour * 3600)
    }

    /// Where the sun and moon are computed for: the last weather location, else a guess from the time zone.
    var coordinate: (latitude: Double, longitude: Double) {
        if let c = LiveWeather.shared.coordinate { return c }
        let lon = Double(TimeZone.current.secondsFromGMT()) / 3600 * 15
        return (40, max(-180, min(180, lon)))
    }

    fileprivate func publish(_ stats: SkyStats, gpu: String) {
        let lum = stats.displayLuminance
        if abs(lum - skyLuminance) > 0.01 { skyLuminance = lum }
        let c = stats.displayColor
        dominantTint = Color(red: c.x, green: c.y, blue: c.z)
        if prefersLightContent, lum > 0.62 { prefersLightContent = false }
        if !prefersLightContent, lum < 0.52 { prefersLightContent = true }
        if abs(stats.fps - fps) > 0.5 { fps = stats.fps }
        if abs(stats.gpuMilliseconds - gpuMilliseconds) > 0.05 { gpuMilliseconds = stats.gpuMilliseconds }
        if cloudResolution != stats.cloudResolution { cloudResolution = stats.cloudResolution }
        if gpuName != gpu { gpuName = gpu }
        sunElevation = stats.sunElevation
        if phase != stats.phase { phase = stats.phase }
    }

    fileprivate func markFailed() { engineFailed = true }
}

// MARK: - SwiftUI entry point

/// The start page sky: the Metal engine, with the 2D renderer shown while it warms up
/// (or permanently, if Metal is unavailable).
struct SkyBackgroundView: View {
    var scene: WeatherSkyScene
    var isActive: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var gpu: SkyGPU?
    @State private var ready = false
    private var env: SkyEnvironment { SkyEnvironment.shared }

    var body: some View {
        let shown = env.resolvedScene(scene)
        ZStack {
            if !ready {
                WeatherSkyBackgroundView(scene: shown, isNight: isNightNow)
                    .transition(.opacity)
            }
            if let gpu {
                SkyMetalRepresentable(gpu: gpu, scene: shown, tier: env.tier, lensEffects: env.lensEffects,
                                      reduceMotion: reduceMotion, isActive: isActive, onReady: {
                                          withAnimation(.easeInOut(duration: 0.6)) { ready = true }
                                      })
                    .opacity(ready ? 1 : 0)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            guard gpu == nil, !env.engineFailed else { return }
            do { gpu = try await SkyGPU.shared() } catch { env.markFailed() }
        }
        .task(id: scene == .automatic) {
            guard scene == .automatic else { return }
            while !Task.isCancelled {
                LiveWeather.shared.refresh()
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }

    private var isNightNow: Bool {
        let c = env.coordinate
        return SkyCelestial.snapshot(at: env.date(), latitude: c.latitude, longitude: c.longitude).sun.elevation < -4 * .pi / 180
    }
}

// MARK: - Metal view

@MainActor
final class SkyMetalView: MTKView {
    private let renderer: SkyRenderer
    private let gpuName: String
    var onReady: (() -> Void)?
    private var announcedReady = false
    private var lastPublish: CFTimeInterval = 0

    // Lifecycle
    private var visible = true
    private var externallyActive = true
    private var hasFocus = true
    private var appActive = true
    var reduceMotion = false { didSet { if reduceMotion != oldValue { updatePacing(); burst() } } }
    private var burstFrames = 0
    private var wasShowing = false
    private var hasPlayedInitialIntro = false
    private var burstTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    /// At most three frames queued on the GPU. When all three are busy the frame is skipped
    /// instead of blocking the main thread (and with it scrolling and typing).
    private let inFlight = DispatchSemaphore(value: 3)

    /// Steady 60 while the sky has focus; 30 while another window or app is in front.
    /// Also 30 under Turbo Mode when the device is hot or in Low Power Mode.
    private var targetFramesPerSecond: Int {
        hasFocus && !TurboPower.shared.reduceEffects ? renderer.preferredFramesPerSecond : 30
    }

    init(gpu: SkyGPU) {
        renderer = SkyRenderer(gpu: gpu)
        gpuName = gpu.device.name
        super.init(frame: .zero, device: gpu.device)
        colorPixelFormat = SkyGPU.outputFormat
        framebufferOnly = true
        autoResizeDrawable = false
        enableSetNeedsDisplay = false
        #if os(macOS)
        layer?.isOpaque = true
        #else
        isOpaque = true
        isUserInteractionEnabled = false
        #endif
        observeApp()
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // TurboPower refreshes on the same notification; read it on the next turn.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.updatePacing() } }
            })
        }
        updatePacing()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        burstTimer?.invalidate()
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    func configure(scene: WeatherSkyScene, tier: SkyQualityTier, lensEffects: Bool) {
        let changed = renderer.scene != scene || renderer.tier != tier || renderer.lensEffects != lensEffects
        renderer.scene = scene
        renderer.tier = tier
        renderer.lensEffects = lensEffects
        if changed {
            updateDrawableSize()
            updatePacing()
            burst()
        }
    }

    func setExternallyActive(_ active: Bool) {
        guard externallyActive != active else { return }
        externallyActive = active
        updatePacing()
        if active { burst() }
    }

    // MARK: Pacing

    /// Pauses when nothing can see the sky, idles when unfocused, and in Reduce Motion
    /// draws a short burst (to converge the clouds) every few minutes instead of animating.
    private func updatePacing() {
        let canShow = visible && externallyActive && appActive && window != nil
        // Play the cloud intro once on first appearance; subsequent reveals resume seamlessly.
        if canShow && !wasShowing {
            if !hasPlayedInitialIntro {
                hasPlayedInitialIntro = true
                renderer.playIntro()
            }
            renderer.resetClock()
        }
        wasShowing = canShow
        if reduceMotion {
            isPaused = !(canShow && burstFrames > 0)
            if burstTimer == nil {
                burstTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.burst() }
                }
            }
        } else {
            burstTimer?.invalidate()
            burstTimer = nil
            isPaused = !canShow
        }
        if preferredFramesPerSecond != targetFramesPerSecond { preferredFramesPerSecond = targetFramesPerSecond }
        renderer.frameBudget = 1 / Double(targetFramesPerSecond)
        renderer.staticMode = reduceMotion
    }

    private func burst() {
        guard reduceMotion else { return }
        burstFrames = 12
        updatePacing()
    }

    private func observeApp() {
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (SkyMetalView) -> Void) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            })
        }
        #if os(macOS)
        on(NSApplication.didHideNotification) { $0.appActive = false; $0.updatePacing() }
        on(NSApplication.didUnhideNotification) { $0.appActive = true; $0.updatePacing() }
        #else
        on(UIApplication.didEnterBackgroundNotification) { $0.appActive = false; $0.updatePacing() }
        on(UIApplication.willEnterForegroundNotification) { $0.appActive = true; $0.updatePacing() }
        on(UIApplication.willResignActiveNotification) { $0.hasFocus = false; $0.updatePacing() }
        on(UIApplication.didBecomeActiveNotification) { $0.hasFocus = true; $0.updatePacing() }
        #endif
    }

    #if os(macOS)
    private var windowObservers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for o in windowObservers { NotificationCenter.default.removeObserver(o) }
        windowObservers = []
        if let window {
            let nc = NotificationCenter.default
            func on(_ name: Notification.Name, _ body: @escaping @MainActor (SkyMetalView) -> Void) {
                windowObservers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { body(self) } }
                })
            }
            on(NSWindow.didChangeOcclusionStateNotification) { v in
                v.visible = v.window?.occlusionState.contains(.visible) ?? false
                v.updatePacing()
            }
            on(NSWindow.didBecomeKeyNotification) { $0.hasFocus = true; $0.updatePacing() }
            on(NSWindow.didResignKeyNotification) { $0.hasFocus = false; $0.updatePacing() }
            visible = window.occlusionState.contains(.visible)
            hasFocus = window.isKeyWindow
        }
        updateDrawableSize()
        updatePacing()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
        burst()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var backingScale: Double { Double(window?.backingScaleFactor ?? 2) }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDrawableSize()
        updatePacing()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateDrawableSize()
        burst()
    }

    private var backingScale: Double { Double(window?.screen.scale ?? 3) }
    #endif

    private func updateDrawableSize() {
        let scale = min(backingScale, renderer.tier.maxPixelScale)
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        if drawableSize != size { drawableSize = size }
    }

    // MARK: Drawing

    #if os(macOS)
    override func draw(_ dirtyRect: NSRect) { renderFrame() }
    #else
    override func draw(_ rect: CGRect) { renderFrame() }
    #endif

    private func renderFrame() {
        let env = SkyEnvironment.shared
        let c = env.coordinate
        renderer.date = env.date()
        renderer.latitude = c.latitude
        renderer.longitude = c.longitude
        guard bounds.width > 1, bounds.height > 1 else { return }
        guard inFlight.wait(timeout: .now()) == .success else { return }
        guard let cb = renderer.gpu.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        let semaphore = inFlight
        cb.addCompletedHandler { _ in semaphore.signal() }
        let interval = 1 / Double(targetFramesPerSecond)
        let dt = renderer.nextTimeStep(frameInterval: interval)
        // Encode all the offscreen work first; only then take a drawable, as late as possible.
        renderer.encodeScene(into: cb, size: (Int(drawableSize.width), Int(drawableSize.height)),
                             pointSize: bounds.size, dt: dt)
        if let drawable = currentDrawable {
            renderer.encodePost(into: cb, output: drawable.texture)
            // A minimum on-screen time gives an even cadence (no 8/25 ms alternation on 120 Hz panels).
            #if targetEnvironment(simulator)
            cb.present(drawable)  // the Simulator SDK lacks minimum-duration presents
            #else
            cb.present(drawable, afterMinimumDuration: interval)
            #endif
        }
        cb.commit()

        if !announcedReady, renderer.renderedFrames >= 20 || (reduceMotion && renderer.renderedFrames >= 8) {
            announcedReady = true
            onReady?()
        }
        let now = CACurrentMediaTime()
        if now - lastPublish > 0.5 {
            lastPublish = now
            env.publish(renderer.stats, gpu: gpuName)
        }
        if burstFrames > 0 {
            burstFrames -= 1
            if burstFrames == 0 { updatePacing() }
        }
    }
}

#if os(macOS)
private struct SkyMetalRepresentable: NSViewRepresentable {
    let gpu: SkyGPU
    let scene: WeatherSkyScene
    let tier: SkyQualityTier
    let lensEffects: Bool
    let reduceMotion: Bool
    let isActive: Bool
    let onReady: () -> Void

    func makeNSView(context: Context) -> SkyMetalView {
        let v = SkyMetalView(gpu: gpu)
        v.onReady = onReady
        update(v)
        return v
    }

    func updateNSView(_ v: SkyMetalView, context: Context) { update(v) }

    private func update(_ v: SkyMetalView) {
        v.configure(scene: scene, tier: tier, lensEffects: lensEffects)
        v.reduceMotion = reduceMotion
        v.setExternallyActive(isActive)
    }
}
#else
private struct SkyMetalRepresentable: UIViewRepresentable {
    let gpu: SkyGPU
    let scene: WeatherSkyScene
    let tier: SkyQualityTier
    let lensEffects: Bool
    let reduceMotion: Bool
    let isActive: Bool
    let onReady: () -> Void

    func makeUIView(context: Context) -> SkyMetalView {
        let v = SkyMetalView(gpu: gpu)
        v.onReady = onReady
        update(v)
        return v
    }

    func updateUIView(_ v: SkyMetalView, context: Context) { update(v) }

    private func update(_ v: SkyMetalView) {
        v.configure(scene: scene, tier: tier, lensEffects: lensEffects)
        v.reduceMotion = reduceMotion
        v.setExternallyActive(isActive)
    }
}
#endif
