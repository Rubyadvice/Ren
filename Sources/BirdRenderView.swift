import QuartzCore
import RealityKit
import SwiftUI
#if canImport(RenBird)
import RenBird
#endif
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Draws the bird with RealityKit's manually driven renderer.
///
/// `RealityView` renders on every display refresh and blocks the main thread on GPU frame pacing,
/// which kept it busy more than half the time whenever the start page was open. Here Ren picks
/// the frame rate, and a frame is skipped when the GPU still has work instead of waiting for it.
@MainActor
final class BirdRenderSurface {
    let layer = CAMetalLayer()
    var onFrame: (() -> Void)?
    /// True while the bird flies, hops or preens. A perched bird only breathes and looks around.
    var isLively: () -> Bool = { false }

    private let renderer: RealityRenderer
    private let bird: BirdEntity
    private let framesInFlight = DispatchSemaphore(value: 2)
    private var lastFrame: CFTimeInterval = 0

    init(bird: BirdEntity) async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw BirdError.missingMetal }
        self.bird = bird
        renderer = try RealityRenderer()

        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = 38
        camera.look(at: [0, 0.048, 0], from: [-0.105, 0.068, 0.250], relativeTo: nil)

        let key = DirectionalLight()
        key.light.intensity = 1750
        key.look(at: .zero, from: [-1.0, 2.0, 1.2], relativeTo: nil)

        let rim = DirectionalLight()
        rim.light.intensity = 650
        rim.look(at: .zero, from: [1.2, 0.8, -1.0], relativeTo: nil)

        renderer.entities.append(contentsOf: [camera, key, rim, bird])
        renderer.activeCamera = camera
        renderer.cameraSettings.colorBackground = .color(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0))
        renderer.cameraSettings.antialiasing = .multisample4X

        renderer.lighting.resource = try await Self.ambientLight()
        renderer.lighting.intensityExponent = 0.5

        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
    }

    private static var cachedAmbientLight: EnvironmentResource?

    /// Soft light from above, matched to the default environment `RealityView` adds by itself.
    private static func ambientLight() async throws -> EnvironmentResource {
        if let cachedAmbientLight { return cachedAmbientLight }
        let width = 256, height = 128
        let colors = [0.55, 0.8, 1].map { CGColor(srgbRed: $0, green: $0, blue: $0, alpha: 1) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.5, 1])
        else { throw BirdError.missingMetal }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        guard let image = context.makeImage() else { throw BirdError.missingMetal }
        let light = try await EnvironmentResource(equirectangular: image)
        cachedAmbientLight = light
        return light
    }

    func resize(to size: CGSize, scale: CGFloat) {
        layer.contentsScale = scale
        let pixels = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
    }

    /// Called on every display refresh.
    func tick(at now: CFTimeInterval) {
        // Half a refresh of slack, so 60 fps stays even on 60 and 120 Hz displays.
        let interval = isLively() ? 1.0 / 60 : 1.0 / 30
        guard now - lastFrame >= interval - 0.004 else { return }
        guard layer.drawableSize.width > 1, framesInFlight.wait(timeout: .now()) == .success else { return }
        let elapsed = lastFrame > 0 ? min(0.05, now - lastFrame) : interval
        lastFrame = now
        onFrame?()

        let semaphore = framesInFlight
        guard let drawable = layer.nextDrawable() else {
            semaphore.signal()
            return
        }
        let presented = PendingDrawable(drawable)
        do {
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: drawable.texture))
            try renderer.updateAndRender(deltaTime: elapsed, cameraOutput: output, onComplete: { _ in
                presented.drawable.present()
                semaphore.signal()
            })
        } catch {
            semaphore.signal()
        }
    }

    /// Hands a drawable to RealityKit's completion callback, its only user after rendering.
    private struct PendingDrawable: @unchecked Sendable {
        let drawable: any CAMetalDrawable
        init(_ drawable: any CAMetalDrawable) { self.drawable = drawable }
    }
}

#if canImport(AppKit)
struct BirdRenderView: NSViewRepresentable {
    let surface: BirdRenderSurface
    let onFrame: () -> Void

    func makeNSView(context: Context) -> BirdView { BirdView(surface: surface) }
    func updateNSView(_ view: BirdView, context: Context) { surface.onFrame = onFrame }
    static func dismantleNSView(_ view: BirdView, coordinator: ()) { view.stop() }

    final class BirdView: NSView {
        private let surface: BirdRenderSurface
        private var link: CADisplayLink?

        init(surface: BirdRenderSurface) {
            self.surface = surface
            super.init(frame: .zero)
            layer = surface.layer
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            fit()
            // A view's display link pauses by itself while its window is hidden.
            let link = displayLink(target: self, selector: #selector(refresh(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            fit()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            fit()
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        private func fit() { surface.resize(to: bounds.size, scale: window?.backingScaleFactor ?? 2) }

        @objc private func refresh(_ link: CADisplayLink) {
            guard window?.occlusionState.contains(.visible) == true else { return }
            surface.tick(at: link.timestamp)
        }
    }
}
#else
struct BirdRenderView: UIViewRepresentable {
    let surface: BirdRenderSurface
    let onFrame: () -> Void

    func makeUIView(context: Context) -> BirdView { BirdView(surface: surface) }
    func updateUIView(_ view: BirdView, context: Context) { surface.onFrame = onFrame }
    static func dismantleUIView(_ view: BirdView, coordinator: ()) { view.stop() }

    final class BirdView: UIView {
        private let surface: BirdRenderSurface
        private var link: CADisplayLink?

        init(surface: BirdRenderSurface) {
            self.surface = surface
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            layer.addSublayer(surface.layer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard window != nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(refresh(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.layer.frame = bounds
            CATransaction.commit()
            surface.resize(to: bounds.size, scale: window?.screen.scale ?? 3)
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func refresh(_ link: CADisplayLink) { surface.tick(at: link.timestamp) }
    }
}
#endif
