import AVFAudio
import Foundation
import Observation
import RealityKit
import SwiftUI
import WebKit
import simd
#if canImport(RenBird)
import RenBird
#endif

@MainActor
enum RenBirdWebPerches {
    static let world = WKContentWorld.world(name: "Ren Bird Perches")
    static let trackMessageName = "renBirdPerchTrack"

    /// Finds visible flat-topped UI elements in the current webpage viewport, tags them with
    /// `data-ren-perch-id`, and returns `[[id, x, y], ...]`.
    static let detectScript = """
        const selectors = 'header, nav, article, section, button, input, [role="search"], [role="button"], img, video, h1, h2, [class*="card" i], [data-testid*="card" i]';
        const nodes = document.querySelectorAll(selectors);
        const w = window.innerWidth, h = window.innerHeight;
        window.__renPerchSeq = (window.__renPerchSeq || 0);
        const points = [];
        for (let i = 0; i < nodes.length && points.length < 16; i++) {
            const el = nodes[i];
            const rect = el.getBoundingClientRect();
            if (rect.width < 90 || rect.height < 26) continue;
            if (rect.top < 96 || rect.top > h - 104) continue;
            if (rect.left < 24 || rect.right > w - 24) continue;
            const style = getComputedStyle(el);
            if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) < 0.2) continue;
            const px = Math.round(rect.left + rect.width * 0.5);
            const py = Math.round(rect.top);
            if (points.some(p => Math.hypot(p[1] - px, p[2] - py) < 75)) continue;
            let pid = el.getAttribute('data-ren-perch-id');
            if (!pid) {
                pid = 'p' + (++window.__renPerchSeq);
                el.setAttribute('data-ren-perch-id', pid);
            }
            points.push([pid, px, py]);
        }
        return points;
        """

    /// Attaches a passive scroll/resize rAF tracker for the currently perched DOM element.
    static let trackElementScript = """
        if (window.__renStopPerchTrack) {
            window.__renStopPerchTrack();
            window.__renStopPerchTrack = null;
        }
        if (!perchId) return;
        let rafId = 0;
        let lastX = -9999, lastY = -9999, lastVis = null;

        const report = () => {
            rafId = 0;
            const el = document.querySelector(`[data-ren-perch-id="${perchId}"]`);
            if (!el) {
                if (lastVis !== false) {
                    lastVis = false;
                    try { window.webkit?.messageHandlers?.renBirdPerchTrack?.postMessage({ perchId, visible: false }); } catch (_) {}
                }
                return;
            }
            const rect = el.getBoundingClientRect();
            const w = window.innerWidth, h = window.innerHeight;
            const visible = rect.width >= 40 && rect.height >= 12 &&
                            rect.top >= 44 && rect.top <= h - 54 &&
                            rect.left + rect.width * 0.5 >= 24 && rect.left + rect.width * 0.5 <= w - 24;
            const x = Math.round((rect.left + rect.width * 0.5) * 10) / 10;
            const y = Math.round(rect.top * 10) / 10;
            if (x !== lastX || y !== lastY || visible !== lastVis) {
                lastX = x; lastY = y; lastVis = visible;
                try {
                    window.webkit?.messageHandlers?.renBirdPerchTrack?.postMessage({ perchId, x, y, visible });
                } catch (_) {}
            }
        };

        const schedule = () => {
            if (!rafId) rafId = requestAnimationFrame(report);
        };
        // Turbo Mode: Ren hides the bird while scrolling, so report once the scroll settles
        // instead of messaging the app on every frame.
        let settleTimer = 0;
        const onScroll = turbo
            ? () => { clearTimeout(settleTimer); settleTimer = setTimeout(schedule, 160); }
            : schedule;

        window.addEventListener('scroll', onScroll, { capture: true, passive: true });
        window.addEventListener('resize', schedule, { passive: true });
        const interval = setInterval(schedule, 350);
        report();

        window.__renStopPerchTrack = () => {
            window.removeEventListener('scroll', onScroll, true);
            clearTimeout(settleTimer);
            window.removeEventListener('resize', schedule);
            clearInterval(interval);
            if (rafId) cancelAnimationFrame(rafId);
        };
        """

    static func scan(page: WebPage, viewportSize: CGSize, toolbarTopY: CGFloat) async -> [RenBirdPerchTarget] {
        var targets: [RenBirdPerchTarget] = []
        if let raw = try? await page.callJavaScript(detectScript, contentWorld: world) as? [[Any]] {
            for entry in raw where entry.count == 3 {
                guard let pid = entry[0] as? String,
                      let xNum = entry[1] as? NSNumber,
                      let yNum = entry[2] as? NSNumber else { continue }
                let x = CGFloat(xNum.doubleValue)
                let y = CGFloat(yNum.doubleValue)
                guard x >= 48, x <= viewportSize.width - 48, y >= 86, y <= toolbarTopY - 36 else { continue }
                targets.append(RenBirdPerchTarget(id: "web:\(pid)", point: CGPoint(x: x, y: y)))
            }
        }
        let midX = viewportSize.width / 2
        targets.append(RenBirdPerchTarget(id: "toolbar:center", point: CGPoint(x: midX, y: toolbarTopY)))
        targets.append(RenBirdPerchTarget(id: "toolbar:left", point: CGPoint(x: max(72, midX - 72), y: toolbarTopY)))
        targets.append(RenBirdPerchTarget(id: "toolbar:right", point: CGPoint(x: min(viewportSize.width - 72, midX + 72), y: toolbarTopY)))
        return targets
    }

    static func setTrackedElement(perchID: String?, on page: WebPage, turbo: Bool) {
        let domID: String = if let perchID, perchID.hasPrefix("web:") {
            String(perchID.dropFirst(4))
        } else {
            ""
        }
        Task {
            _ = try? await page.callJavaScript(
                trackElementScript,
                arguments: ["perchId": domID, "turbo": turbo],
                contentWorld: world
            )
        }
    }
}

final class RenBirdPerchTrackHandler: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let perchId = body["perchId"] as? String,
              let visible = body["visible"] as? Bool else { return }
        let x = (body["x"] as? NSNumber)?.doubleValue
        let y = (body["y"] as? NSNumber)?.doubleValue
        Task { @MainActor in
            let hub = RenBirdEventHub.shared
            let fullID = "web:\(perchId)"
            if visible, let x, let y {
                hub.trackedWebPerch = (id: fullID, point: CGPoint(x: x, y: y), visible: true)
            } else {
                hub.trackedWebPerch = (id: fullID, point: hub.trackedWebPerch?.point ?? .zero, visible: false)
            }
        }
    }
}

enum RenBirdBrowserEvent: Equatable {
    case downloadCompleted
    case bookmarkSaved
    case navigatingAway
    case minimizedToStartPage
}

struct RenBirdPerchTarget: Identifiable, Equatable {
    let id: String
    /// Exact screen-space point (in the Start Page viewport coordinate space) where the bird's feet rest.
    let point: CGPoint
}

/// Coordinates subtle browser-wide micro-interactions and gaze tracking for the Start Page Ren Bird.
@MainActor
@Observable
final class RenBirdEventHub {
    static let shared = RenBirdEventHub()

    private(set) var lastEvent: RenBirdBrowserEvent?
    private(set) var eventTick: Int = 0
    /// Normalized pointer/drag position relative to the Start Page viewport (`x` in -1...1, `y` in -1...1).
    var normalizedGaze: CGPoint?
    /// Live screen-space coordinates of the DOM element Ren is currently perched on while visiting a webpage.
    var trackedWebPerch: (id: String, point: CGPoint, visible: Bool)?

    func notify(_ event: RenBirdBrowserEvent) {
        lastEvent = event
        eventTick &+= 1
    }
}

/// Smooth continuous cubic Bézier flight curve with organic depth scaling and velocity tangent.
private struct BirdFlightPath {
    let p0: CGPoint
    let p1: CGPoint
    let p2: CGPoint
    let p3: CGPoint
    let startScale: CGFloat
    let midScale: CGFloat
    let endScale: CGFloat
    let startTime: TimeInterval
    let duration: TimeInterval
    let destinationPerchID: String
    let isEntrance: Bool

    func evaluate(at now: TimeInterval) -> (point: CGPoint, velocity: CGPoint, scale: CGFloat, progress: Double) {
        let rawT = min(1.0, max(0.0, (now - startTime) / max(0.01, duration)))
        // Quintic smootherstep: zero velocity & zero acceleration at takeoff and landing.
        let s = rawT * rawT * rawT * (rawT * (rawT * 6 - 15) + 10)
        let u = 1.0 - s

        let x = u * u * u * p0.x
            + 3 * u * u * s * p1.x
            + 3 * u * s * s * p2.x
            + s * s * s * p3.x
        let y = u * u * u * p0.y
            + 3 * u * u * s * p1.y
            + 3 * u * s * s * p2.y
            + s * s * s * p3.y

        // Analytical derivative of the cubic Bézier for smooth 3D heading, pitch, and bank.
        let dx = 3 * u * u * (p1.x - p0.x)
            + 6 * u * s * (p2.x - p1.x)
            + 3 * s * s * (p3.x - p2.x)
        let dy = 3 * u * u * (p1.y - p0.y)
            + 6 * u * s * (p2.y - p1.y)
            + 3 * s * s * (p3.y - p2.y)

        // Gentle depth arc (quadratic Bezier on scale so he glides naturally in Z-depth).
        let scale = u * u * startScale + 2 * u * s * midScale + s * s * endScale

        return (CGPoint(x: x, y: y), CGPoint(x: dx, y: dy), scale, rawT)
    }
}

/// Interactive 3D Ren Bird that flies gracefully into the Start Page, perches cleanly on the floating
/// toolbar or bookmark tiles with a grounded contact shadow, tracks cursor/tile gaze smoothly, and
/// takes calm, continuous 3D Bézier flights on repeated taps before settling onto a new UI perch.
struct RenBirdStageOverlay: View {
    let soundEnabled: Bool
    let usesSkyBackground: Bool
    let weatherScene: WeatherSkyScene
    let viewportSize: CGSize
    let perches: [RenBirdPerchTarget]
    let draggedTileID: String?
    var roamIntervalRange: ClosedRange<Int> = 24...38
    var preferNonToolbarInitial: Bool = false
    var onRefreshPerches: (() async -> [RenBirdPerchTarget])? = nil
    var onPerchChanged: ((String?) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var bird: BirdEntity?
    @State private var chirpPlayer: AVAudioPlayer?
    @State private var currentPerchID: String?
    @State private var screenPosition: CGPoint = CGPoint(x: -140, y: -140)
    @State private var hasFlownIn = false
    @State private var activeFlight: BirdFlightPath?
    @State private var isDragging = false
    @State private var flightScale: CGFloat = 1.0
    @State private var surface: BirdRenderSurface?
    @State private var motion = BirdMotion()
    @State private var tapCount = 0
    @State private var lastTapTime: Date = .distantPast
    @State private var idleRoamTask: Task<Void, Never>?

    /// Per-frame steering that only the 3D bird reads. A plain object rather than view state, so
    /// a perched bird moves without SwiftUI re-rendering anything.
    @MainActor
    private final class BirdMotion {
        var targetYaw: Float = 0
        var currentYaw: Float = 0
        var currentPitch: Float = 0
        var currentRoll: Float = 0
        var smoothedGaze: CGPoint = .zero
        var hasSmoothedGaze = false
        var lastFrameTime: TimeInterval = 0
    }

    private var sky: SkyEnvironment { SkyEnvironment.shared }
    private var hub: RenBirdEventHub { RenBirdEventHub.shared }

    /// Size of the bird's canvas; with camera looking at y=0.048 from y=0.068, d=0.27m, FOV=38°,
    /// the soles of both feet sit 31pt below center inside a 120×120 frame.
    private let frameSize: CGFloat = 120
    private let feetBelowCenter: CGFloat = 31

    private var isInFlight: Bool { activeFlight != nil }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion || !isInFlight)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let liveState = sampledState(at: now)

            ZStack {
                if hasFlownIn || isInFlight {
                    // Ground contact shadow anchored directly beneath his feet when perched.
                    Ellipse()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.black.opacity(colorScheme == .dark ? 0.50 : 0.30),
                                    Color.black.opacity(colorScheme == .dark ? 0.20 : 0.11),
                                    .clear
                                ],
                                center: .center,
                                startRadius: 2,
                                endRadius: 22
                            )
                        )
                        .frame(width: isInFlight ? 22 : 44, height: isInFlight ? 5 : 9)
                        .blur(radius: isInFlight ? 4 : 1.8)
                        .opacity(liveState.shadowOpacity)
                        .position(x: liveState.position.x, y: liveState.position.y + 1)
                        .allowsHitTesting(false)
                }

                birdCanvas
                    .frame(width: frameSize, height: frameSize)
                    .scaleEffect(liveState.scale)
                    .shadow(
                        color: .black.opacity(colorScheme == .dark ? 0.34 : 0.18),
                        radius: isInFlight ? 10 : 5,
                        y: isInFlight ? 12 : 3
                    )
                    .position(x: liveState.position.x, y: liveState.position.y - feetBelowCenter)
                    .opacity((hasFlownIn || isInFlight) ? 1 : 0)
                    .allowsHitTesting(!isInFlight)
            }
        }
        .onChange(of: perches) { _, newPerches in
            handlePerchesUpdated(newPerches)
        }
        .onChange(of: hub.trackedWebPerch?.point) { _, _ in
            syncTrackedWebPerch()
        }
        .onChange(of: hub.trackedWebPerch?.visible) { _, _ in
            syncTrackedWebPerch()
        }
        .onChange(of: draggedTileID) { _, dragged in
            if let dragged, currentPerchID == "tile:\(dragged)", !isInFlight {
                startFlight(toDifferentPerch: true, looping: false)
            }
        }
        .onChange(of: hub.eventTick) {
            guard !reduceMotion, !isInFlight, let event = hub.lastEvent else { return }
            switch event {
            case .downloadCompleted:
                bird?.trigger(.preenAndFluff)
            case .bookmarkSaved:
                bird?.trigger(.peckAndForage)
            case .navigatingAway:
                bird?.trigger(.fly)
            case .minimizedToStartPage:
                bird?.trigger(.hop)
            }
        }
        .onDisappear {
            idleRoamTask?.cancel()
            activeFlight = nil
            onPerchChanged?(nil)
        }
    }

    private func sampledState(at now: TimeInterval) -> (position: CGPoint, scale: CGFloat, shadowOpacity: Double) {
        if let flight = activeFlight {
            let eval = flight.evaluate(at: now)
            // Softly fade the ground shadow in during the final 18% of landing, and out on takeoff.
            let shadow: Double = if eval.progress > 0.82 {
                (eval.progress - 0.82) / 0.18
            } else if !flight.isEntrance && eval.progress < 0.12 {
                1.0 - (eval.progress / 0.12)
            } else {
                0.0
            }
            return (eval.point, eval.scale, shadow)
        }
        return (screenPosition, flightScale, hasFlownIn ? 1.0 : 0.0)
    }

    private func stepSimulation(at now: TimeInterval) {
        let dt = motion.lastFrameTime > 0 ? min(0.05, max(0.001, now - motion.lastFrameTime)) : (1.0 / 60.0)
        motion.lastFrameTime = now

        if let flight = activeFlight {
            let eval = flight.evaluate(at: now)
            screenPosition = eval.point
            flightScale = eval.scale

            // Smoothly steer 3D yaw, climb/dive pitch, and gentle roll bank from the Bézier tangent.
            let vx = Float(eval.velocity.x)
            let vy = Float(eval.velocity.y)
            if abs(vx) > 6 {
                motion.targetYaw = vx > 0 ? .pi : 0
            }
            let speed = max(1, hypot(vx, vy))
            let desiredPitch = max(-0.22, min(0.22, -vy / speed * 0.24))
            let desiredRoll = max(-0.18, min(0.18, (vx / speed) * 0.10))

            let kOrient = Float(1 - exp(-dt / 0.18))
            motion.currentYaw = lerpAngle(motion.currentYaw, motion.targetYaw, t: kOrient)
            motion.currentPitch += (desiredPitch - motion.currentPitch) * kOrient
            motion.currentRoll += (desiredRoll - motion.currentRoll) * kOrient

            if eval.progress >= 1.0 {
                // Smoothly land and settle onto the perch.
                screenPosition = flight.p3
                flightScale = 1.0
                currentPerchID = flight.destinationPerchID
                onPerchChanged?(flight.destinationPerchID)
                motion.targetYaw = flight.p3.x < viewportSize.width * 0.42 ? .pi : 0
                activeFlight = nil
                hasFlownIn = true
                bird?.trigger(.idlePerch)
                scheduleIdleRoam()
            }
        } else if hasFlownIn {
            // Calmly settle pitch/roll back to 0 and ease yaw when perched.
            let kSettle = Float(1 - exp(-dt / 0.24))
            motion.currentYaw = lerpAngle(motion.currentYaw, motion.targetYaw, t: kSettle)
            motion.currentPitch += (0 - motion.currentPitch) * kSettle
            motion.currentRoll += (0 - motion.currentRoll) * kSettle
        }

        // Smooth cursor gaze so head/eyes glide naturally instead of twitching on every mouse pixel.
        if let rawGaze = hub.normalizedGaze, !reduceMotion, !isInFlight, !isDragging {
            if !motion.hasSmoothedGaze {
                motion.smoothedGaze = rawGaze
                motion.hasSmoothedGaze = true
            } else {
                let kGaze = CGFloat(1 - exp(-dt / 0.22))
                motion.smoothedGaze.x += (rawGaze.x - motion.smoothedGaze.x) * kGaze
                motion.smoothedGaze.y += (rawGaze.y - motion.smoothedGaze.y) * kGaze
            }
        } else {
            motion.hasSmoothedGaze = false
        }

        applyBirdTransform()
    }

    private func applyBirdTransform() {
        guard let bird else { return }
        let yawQ = simd_quatf(angle: motion.currentYaw, axis: [0, 1, 0])
        let pitchQ = simd_quatf(angle: motion.currentPitch, axis: [0, 0, 1])
        let rollQ = simd_quatf(angle: motion.currentRoll, axis: [1, 0, 0])
        bird.orientation = yawQ * pitchQ * rollQ

        if !isDragging && !isInFlight {
            if motion.hasSmoothedGaze && !reduceMotion {
                let facingRight = abs(motion.currentYaw - .pi) < (.pi * 0.5)
                let xDir: Float = facingRight ? 0.16 : -0.16
                bird.eyes.target = SIMD3<Float>(
                    xDir,
                    0.055 - Float(motion.smoothedGaze.y) * 0.042,
                    Float(motion.smoothedGaze.x) * (facingRight ? -0.06 : 0.06)
                )
            } else {
                bird.eyes.target = nil
            }
        }
    }

    private func lerpAngle(_ from: Float, _ to: Float, t: Float) -> Float {
        var delta = (to - from).truncatingRemainder(dividingBy: 2 * .pi)
        if delta > .pi { delta -= 2 * .pi }
        if delta < -.pi { delta += 2 * .pi }
        return from + delta * t
    }

    private var birdCanvas: some View {
        ZStack {
            if let surface {
                BirdRenderView(surface: surface) {
                    guard !reduceMotion else { return }
                    stepSimulation(at: Date().timeIntervalSinceReferenceDate)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await loadBird() }
        .onChange(of: weatherMood, initial: true) { applyWeather() }
        .contentShape(Circle().inset(by: 12))
        .onTapGesture {
            handleTap()
        }
        .gesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    guard !reduceMotion, !isInFlight else { return }
                    if !isDragging {
                        isDragging = true
                        bird?.trigger(.fly)
                    }
                    bird?.eyes.target = [
                        -0.12,
                        -Float(value.translation.height) * 0.001,
                        Float(value.translation.width) * 0.001
                    ]
                }
                .onEnded { _ in
                    guard isDragging else { return }
                    isDragging = false
                    bird?.eyes.target = nil
                    startFlight(toDifferentPerch: true, looping: true)
                }
        )
        .accessibilityLabel("Ren Bird")
        .accessibilityHint("Tap to hop and chirp, tap repeatedly to fly around, or drag to launch")
    }

    private func loadBird() async {
        guard surface == nil else { return }
        // Gracefully stay hidden if RealityKit or the USDZ asset is unavailable.
        guard let ren = try? await BirdEntity.make(), !Task.isCancelled,
              let loaded = try? await BirdRenderSurface(bird: ren), !Task.isCancelled else { return }
        ren.perchRadius = 0
        loaded.isLively = { [weak ren] in ren.map { $0.behavior.state != .idlePerch } ?? false }
        bird = ren
        surface = loaded
        applyWeather()

        if let url = Self.chirpURL() {
            let player = try? AVAudioPlayer(contentsOf: url)
            player?.volume = 0.55
            player?.prepareToPlay()
            chirpPlayer = player
        }
        startEntranceIfReady()
    }

    /// Wind and feather fluff for the sky being shown.
    private var weatherMood: SIMD2<Float> {
        guard usesSkyBackground else { return [reduceMotion ? 0.02 : 0.14, 0] }
        let p = WeatherParams.preset(for: sky.resolvedScene(weatherScene))
        let coldOrWet = p.rainRate > 0.1 || p.snowRate > 0.1 || p.frost > 0.15
        return [reduceMotion ? 0.04 : min(1.0, max(0.08, p.windSpeed / 14.0)),
                coldOrWet ? 0.42 : (p.coverage > 0.65 ? 0.16 : 0.0)]
    }

    private func applyWeather() {
        bird?.wind = weatherMood.x
        bird?.fluff = weatherMood.y
    }

    // MARK: - Tap & Continuous Bézier Flight Choreography

    private func handleTap() {
        guard !reduceMotion, !isInFlight else { return }
        let now = Date()
        if now.timeIntervalSince(lastTapTime) < 1.6 {
            tapCount += 1
        } else {
            tapCount = 1
        }
        lastTapTime = now
        playChirp()

        if tapCount >= 2 {
            tapCount = 0
            startFlight(toDifferentPerch: true, looping: true)
        } else {
            bird?.trigger(.hop)
        }
    }

    private func handlePerchesUpdated(_ newPerches: [RenBirdPerchTarget]) {
        guard !newPerches.isEmpty else { return }
        if !hasFlownIn && !isInFlight {
            startEntranceIfReady()
            return
        }
        guard !isInFlight else { return }
        if let id = currentPerchID, let updated = newPerches.first(where: { $0.id == id }) {
            screenPosition = updated.point
        } else if let fallback = newPerches.first {
            currentPerchID = fallback.id
            screenPosition = fallback.point
        }
    }

    private func syncTrackedWebPerch() {
        guard !isInFlight, hasFlownIn,
              let currentPerchID, currentPerchID.hasPrefix("web:"),
              let tracked = hub.trackedWebPerch, tracked.id == currentPerchID else { return }
        if tracked.visible {
            // Stay glued 1:1 to the DOM element as the user scrolls!
            screenPosition = tracked.point
        } else {
            // The perched element scrolled off-screen — flutter gracefully onto a new visible element!
            Task { @MainActor in
                let fresh = await onRefreshPerches?()
                guard !isInFlight else { return }
                startFlight(toDifferentPerch: true, looping: false, overridePerches: fresh)
            }
        }
    }

    private func startEntranceIfReady() {
        guard !hasFlownIn, !isInFlight, bird != nil,
              viewportSize.width > 0, viewportSize.height > 0,
              let destination = chooseInitialPerch() else { return }

        currentPerchID = destination.id

        if reduceMotion {
            screenPosition = destination.point
            hasFlownIn = true
            bird?.trigger(.idlePerch)
            return
        }

        // Calm, graceful 2.1s descending swoop from off-screen upper-right onto the perch.
        let p0 = CGPoint(x: viewportSize.width + 80, y: max(64, destination.point.y - 220))
        let p3 = destination.point
        let p1 = CGPoint(x: viewportSize.width * 0.72, y: max(56, destination.point.y - 190))
        let p2 = CGPoint(x: p3.x + 70, y: max(84, destination.point.y - 68))

        motion.currentYaw = 0
        motion.targetYaw = 0
        screenPosition = p0
        flightScale = 0.76
        bird?.trigger(.fly)

        activeFlight = BirdFlightPath(
            p0: p0, p1: p1, p2: p2, p3: p3,
            startScale: 0.76, midScale: 1.04, endScale: 1.0,
            startTime: Date().timeIntervalSinceReferenceDate,
            duration: 2.1,
            destinationPerchID: destination.id,
            isEntrance: true
        )
    }

    private func startFlight(toDifferentPerch: Bool, looping: Bool, overridePerches: [RenBirdPerchTarget]? = nil) {
        let pool = (overridePerches?.isEmpty == false) ? overridePerches! : perches
        guard !pool.isEmpty, viewportSize.width > 0, viewportSize.height > 0 else { return }
        let candidates = toDifferentPerch ? pool.filter { $0.id != currentPerchID } : pool
        let destination = candidates.randomElement() ?? pool.first!

        if reduceMotion {
            currentPerchID = destination.id
            screenPosition = destination.point
            bird?.trigger(.idlePerch)
            return
        }

        let p0 = screenPosition
        let p3 = destination.point
        let liftHeight: CGFloat = looping ? 155 : 88
        let topY = max(68, min(p0.y, p3.y) - liftHeight)

        // Wide, smooth sweeping control points (no sharp turns or mid-air stops).
        let lateralSwing: CGFloat = looping
            ? (p0.x > viewportSize.width * 0.5 ? -160 : 160)
            : (p3.x - p0.x) * 0.25

        let p1 = CGPoint(
            x: min(viewportSize.width - 56, max(56, p0.x + lateralSwing)),
            y: topY
        )
        let p2 = CGPoint(
            x: min(viewportSize.width - 56, max(56, p3.x - lateralSwing * 0.45)),
            y: max(68, topY + (looping ? 24 : 12))
        )

        idleRoamTask?.cancel()
        onPerchChanged?(nil)
        bird?.trigger(.fly)

        activeFlight = BirdFlightPath(
            p0: p0, p1: p1, p2: p2, p3: p3,
            startScale: 1.0,
            midScale: looping ? 0.84 : 1.06,
            endScale: 1.0,
            startTime: Date().timeIntervalSinceReferenceDate,
            duration: looping ? 3.1 : 1.65,
            destinationPerchID: destination.id,
            isEntrance: false
        )
    }

    private func scheduleIdleRoam() {
        idleRoamTask?.cancel()
        guard !reduceMotion else { return }
        let range = roamIntervalRange
        idleRoamTask = Task { @MainActor in
            while !Task.isCancelled {
                let waitSeconds = Int.random(in: range)
                try? await Task.sleep(for: .seconds(waitSeconds))
                guard !Task.isCancelled, !isInFlight, !isDragging, draggedTileID == nil else {
                    continue
                }
                let freshPerches = await onRefreshPerches?()
                let available = freshPerches ?? perches
                guard available.count > 1 else { continue }
                startFlight(toDifferentPerch: true, looping: false, overridePerches: freshPerches)
                return
            }
        }
    }

    private func chooseInitialPerch() -> RenBirdPerchTarget? {
        guard !perches.isEmpty else { return nil }
        if preferNonToolbarInitial {
            let webPerches = perches.filter { !$0.id.hasPrefix("toolbar:") }
            if let picked = webPerches.randomElement() {
                return picked
            }
        }
        if Bool.random(), let toolbar = perches.first(where: { $0.id == "toolbar:center" }) {
            return toolbar
        }
        return perches.randomElement()
    }

    private func playChirp() {
        guard soundEnabled, let chirpPlayer else { return }
        chirpPlayer.currentTime = 0
        chirpPlayer.play()
    }

    private static func chirpURL() -> URL? {
        #if canImport(RenBird)
        if let url = Bundle.main.url(forResource: "Chirp", withExtension: "wav") { return url }
        for bundle in Bundle.allBundles {
            if let url = bundle.url(forResource: "Chirp", withExtension: "wav") { return url }
        }
        if let resourceURL = Bundle.main.resourceURL,
           let items = try? FileManager.default.contentsOfDirectory(at: resourceURL, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension == "bundle" {
                if let b = Bundle(url: item), let url = b.url(forResource: "Chirp", withExtension: "wav") {
                    return url
                }
            }
        }
        return nil
        #else
        return Bundle.main.url(forResource: "Chirp", withExtension: "wav")
        #endif
    }
}
