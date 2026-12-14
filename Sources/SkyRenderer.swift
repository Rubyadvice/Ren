import Foundation
import Metal
import QuartzCore
import simd

// MARK: - GPU-side structs (must match SkyShaderSource)

struct SkyUniforms {
    var viewport = SIMD4<Float>.zero
    var time = SIMD4<Float>.zero
    var camera = SIMD4<Float>.zero
    var sunDir = SIMD4<Float>.zero
    var moonDir = SIMD4<Float>.zero
    var night = SIMD4<Float>.zero
    var atmo = SIMD4<Float>.zero
    var fog = SIMD4<Float>.zero
    var clouds0 = SIMD4<Float>.zero
    var clouds1 = SIMD4<Float>.zero
    var clouds2 = SIMD4<Float>.zero
    var wind = SIMD4<Float>.zero
    var precip0 = SIMD4<Float>.zero
    var precipLight = SIMD4<Float>.zero
    var lightning0 = SIMD4<Float>.zero
    var lightning1 = SIMD4<Float>.zero
    var effects = SIMD4<Float>.zero
    var tier = SIMD4<Float>.zero
    var star0 = SIMD4<Float>.zero
    var star1 = SIMD4<Float>.zero
    var star2 = SIMD4<Float>.zero
    var windDisp = SIMD4<Float>.zero
    var mainLight = SIMD4<Float>.zero
    var cloudJitter = SIMD4<Float>.zero
}

private struct PrecipLayerGPU {
    var a: SIMD4<Float>
    var b: SIMD4<Float>
    var c: SIMD4<Float>
    var d = SIMD4<Float>.zero
}

/// Particle motion wraps at this period (m); must match `kWrap` in the shader.
private let particleWrap = 2048.0

private struct BoltSegmentGPU {
    var a: SIMD4<Float>
    var b: SIMD4<Float>
}

// MARK: - Shared GPU state

/// Device, compiled shaders, pipelines and baked noise volumes: built once, shared by every sky view.
final class SkyGPU: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let transmittance: MTLComputePipelineState
    let multiScatter: MTLComputePipelineState
    let skyView: MTLComputePipelineState
    let readback: MTLComputePipelineState
    let clouds: MTLRenderPipelineState
    let cloudResolve: MTLRenderPipelineState
    let composite: MTLRenderPipelineState
    let precip: MTLRenderPipelineState
    let bolt: MTLRenderPipelineState
    let post: MTLRenderPipelineState
    let baseNoise: MTLTexture
    let detailNoise: MTLTexture
    let weatherMap: MTLTexture

    static let hdrFormat = MTLPixelFormat.rgba16Float
    static let outputFormat = MTLPixelFormat.bgra8Unorm

    @MainActor private static var loading: Task<SkyGPU, Error>?

    /// The shared instance, compiled off the main thread on first use.
    @MainActor static func shared() async throws -> SkyGPU {
        if let loading { return try await loading.value }
        let task = Task.detached(priority: .userInitiated) { try SkyGPU() }
        loading = task
        do {
            return try await task.value
        } catch {
            loading = nil
            throw error
        }
    }

    enum Failure: Error { case noDevice, missingFunction(String), noQueue }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure.noDevice }
        guard let queue = device.makeCommandQueue() else { throw Failure.noQueue }
        self.device = device
        self.queue = queue
        let options = MTLCompileOptions()
        options.mathMode = .fast
        let library = try device.makeLibrary(source: SkyShaderSource.code, options: options)
        func fn(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw Failure.missingFunction(name) }
            return f
        }
        func compute(_ name: String) throws -> MTLComputePipelineState {
            try device.makeComputePipelineState(function: try fn(name))
        }
        func render(_ vertex: String, _ fragment: String, formats: [MTLPixelFormat],
                    blend: (MTLBlendFactor, MTLBlendFactor)? = nil) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = try fn(vertex)
            d.fragmentFunction = try fn(fragment)
            for (i, f) in formats.enumerated() {
                d.colorAttachments[i].pixelFormat = f
                if let blend {
                    d.colorAttachments[i].isBlendingEnabled = true
                    d.colorAttachments[i].sourceRGBBlendFactor = blend.0
                    d.colorAttachments[i].sourceAlphaBlendFactor = blend.0
                    d.colorAttachments[i].destinationRGBBlendFactor = blend.1
                    d.colorAttachments[i].destinationAlphaBlendFactor = blend.1
                }
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        transmittance = try compute("transmittanceLUT")
        multiScatter = try compute("multiScatterLUT")
        skyView = try compute("skyViewLUT")
        readback = try compute("readbackKernel")
        clouds = try render("fullscreenVertex", "cloudFragment", formats: [Self.hdrFormat, Self.hdrFormat])
        cloudResolve = try render("fullscreenVertex", "cloudResolveFragment", formats: [Self.hdrFormat, Self.hdrFormat])
        composite = try render("fullscreenVertex", "compositeFragment", formats: [Self.hdrFormat])
        precip = try render("precipVertex", "precipFragment", formats: [Self.hdrFormat], blend: (.one, .oneMinusSourceAlpha))
        bolt = try render("boltVertex", "boltFragment", formats: [Self.hdrFormat], blend: (.one, .one))
        post = try render("fullscreenVertex", "postFragment", formats: [Self.outputFormat])

        // Bake the tileable noise volumes once.
        func texture3D(_ size: Int) -> MTLTexture {
            let d = MTLTextureDescriptor()
            d.textureType = .type3D
            d.pixelFormat = .rgba8Unorm
            d.width = size; d.height = size; d.depth = size
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)!
        }
        baseNoise = texture3D(128)
        detailNoise = texture3D(32)
        let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 256, height: 256, mipmapped: false)
        wd.usage = [.shaderRead, .shaderWrite]
        wd.storageMode = .private
        weatherMap = device.makeTexture(descriptor: wd)!

        let bakeBase = try compute("bakeBaseNoise")
        let bakeDetail = try compute("bakeDetailNoise")
        let bakeWeather = try compute("bakeWeatherMap")
        guard let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { throw Failure.noQueue }
        enc.setComputePipelineState(bakeBase)
        enc.setTexture(baseNoise, index: 0)
        enc.dispatchThreads(MTLSize(width: 128, height: 128, depth: 128), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4))
        enc.setComputePipelineState(bakeDetail)
        enc.setTexture(detailNoise, index: 0)
        enc.dispatchThreads(MTLSize(width: 32, height: 32, depth: 32), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4))
        enc.setComputePipelineState(bakeWeather)
        enc.setTexture(weatherMap, index: 0)
        enc.dispatchThreads(MTLSize(width: 256, height: 256, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
    }
}

// MARK: - Per-view renderer

/// What the renderer measured, for exposure and for the UI on top.
struct SkyStats: Sendable {
    var displayColor = SIMD3<Double>(0.3, 0.45, 0.7)
    var displayLuminance = 0.4
    var fps = 0.0
    /// GPU time per frame (ms), smoothed, from Metal's own timestamps.
    var gpuMilliseconds = 0.0
    /// Current dynamic-resolution factor on the cloud buffer (1 = the tier's full size).
    var cloudResolution = 1.0
    var sunElevation = 0.0
    var phase = ""
}

private final class ReadbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var hdrAverage = SIMD3<Float>(repeating: 0)
    private var logAverage: Float = 0
    private var display = SIMD4<Float>(0.3, 0.45, 0.7, 0.4)
    private var skyLog: Float = 0
    private var fresh = false

    func store(_ a: SIMD4<Float>, _ b: SIMD4<Float>, skyLog: Float) {
        lock.lock(); defer { lock.unlock() }
        hdrAverage = SIMD3(a.x, a.y, a.z)
        logAverage = a.w
        display = b
        self.skyLog = skyLog
        fresh = true
    }

    func take() -> (hdr: SIMD3<Float>, log: Float, display: SIMD4<Float>, skyLog: Float)? {
        lock.lock(); defer { lock.unlock() }
        guard fresh else { return nil }
        fresh = false
        return (hdrAverage, logAverage, display, skyLog)
    }

    // GPU frame times, written from command-buffer completion handlers.
    private var gpuTimes: [Double] = []

    func storeGPUTime(_ ms: Double) {
        lock.lock(); defer { lock.unlock() }
        if gpuTimes.count < 64 { gpuTimes.append(ms) }
    }

    func takeGPUTimes() -> [Double] {
        lock.lock(); defer { lock.unlock() }
        defer { gpuTimes.removeAll(keepingCapacity: true) }
        return gpuTimes
    }
}

/// Lightning: a schedule of strikes, each a few flickering return strokes and maybe a bolt.
private struct Strike {
    var start: Double
    var pulses: [(offset: Double, decay: Double, gain: Float)]
    var position: SIMD3<Float>     // planet-centred, km
    var ndc: SIMD2<Float>
    var bolt: [BoltSegmentGPU]

    func intensity(at t: Double) -> Float {
        var sum: Float = 0
        for p in pulses where t >= start + p.offset {
            sum += p.gain * Float(exp(-(t - start - p.offset) / p.decay))
        }
        return sum
    }

    func finished(at t: Double) -> Bool { t - start > 1.6 }
}

@MainActor
final class SkyRenderer {
    let gpu: SkyGPU

    // Inputs
    var scene: WeatherSkyScene = .clear
    var tier: SkyQualityTier = .automatic
    var lensEffects = true
    var date = Date()
    var latitude = 40.0
    var longitude = 0.0
    /// Reduce Motion: render one converged frame, then hold it.
    var staticMode = false

    // Live state
    private(set) var params = WeatherParams.preset(for: .clear)
    private var hasParams = false
    private var time: Double = 0
    private var frame: UInt32 = 0
    private var lastTimestamp: CFTimeInterval?
    private var cloudAdvection: Double = 0
    /// Seconds since the sky last came into view; drives the fast-then-settle cloud intro.
    private var introElapsed: Double = 0
    /// Cloud speed at the very start of the intro, as a multiple of the real wind.
    static let introSpeedup = 25.0
    static let introDuration = 5.0
    private var evolution: Double = 0
    private var windDisplacement = SIMD2<Double>(0, 0)
    private var exposure: Double = 1
    /// Where exposure is heading; the current value eases toward it every frame (no stepping).
    private var exposureTarget: Double = 1
    private var exposureSeeded = false
    /// Fall distance per particle layer (keyed by layer seed), integrated so speed changes never jump.
    private var fallDistance: [Float: Double] = [:]
    /// Dynamic resolution: index into `cloudLevels`, stepped by measured GPU time.
    private static let cloudLevels: [Double] = [1, 0.85, 0.72, 0.6]
    private var cloudLevel = 0
    private var framesSinceLevelChange = 0
    private var gpuAverage = 0.0
    /// Frame budget (s) the dynamic resolution aims for, from the view's target frame rate.
    var frameBudget = 1.0 / 60
    /// Atmosphere tables are only rebuilt when their inputs move.
    private var lutKeyAtmosphere: [Float] = []
    private var lutKeySky: [Float] = []
    private var pendingUniforms: SkyUniforms?
    private var precipLight = SIMD3<Float>(0.1, 0.12, 0.15)
    private var strikes: [Strike] = []
    private var nextStrike: Double = 2
    private var rng = SystemRandomNumberGenerator()
    private var celestial: SkyCelestial.Snapshot?
    private var celestialDate = Date.distantPast
    private var frameTimes: [Double] = []
    private(set) var stats = SkyStats()
    private(set) var renderedFrames = 0

    // Resources
    private var transLUT: MTLTexture
    private var msLUT: MTLTexture
    private var skyLUT: MTLTexture
    /// This frame's jittered raymarch (low resolution).
    private var cloudFrame: [MTLTexture] = []
    /// Accumulated, finer cloud buffers (light, aux), ping-ponged as history.
    private var cloudLight: [MTLTexture] = []
    private var cloudAux: [MTLTexture] = []
    private var hdr: MTLTexture?
    private var readbackBuffers: [MTLBuffer]
    private var boltBuffers: [MTLBuffer]
    private let readbackBox = ReadbackBox()
    private var historyValid = false
    private var pingPong = 0

    init(gpu: SkyGPU) {
        self.gpu = gpu
        func tex(_ w: Int, _ h: Int) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return gpu.device.makeTexture(descriptor: d)!
        }
        transLUT = tex(256, 64)
        msLUT = tex(32, 32)
        skyLUT = tex(192, 108)
        readbackBuffers = (0..<3).map { _ in gpu.device.makeBuffer(length: 48, options: .storageModeShared)! }
        // One per frame in flight (the view allows three), so the CPU never rewrites one the GPU is reading.
        boltBuffers = (0..<3).map { _ in gpu.device.makeBuffer(length: MemoryLayout<BoltSegmentGPU>.stride * 512, options: .storageModeShared)! }
    }

    /// Replays the fast-then-settle cloud intro (when the sky comes back into view).
    func playIntro() {
        introElapsed = 0
    }

    /// 25× real speed at first, cubic ease-out to 1× over five seconds; flat 1× in Reduce Motion.
    var cloudSpeedMultiplier: Double {
        guard !staticMode else { return 1 }
        let k = max(0, 1 - introElapsed / Self.introDuration)
        return 1 + (Self.introSpeedup - 1) * k * k * k
    }

    /// Every scene runs at a steady 60: even slow cloud drift and the intro look stepped at 30.
    var preferredFramesPerSecond: Int { 60 }

    // MARK: Frame

    /// Time step for the next frame: measured, then snapped to whole display frames so motion
    /// advances in even steps (raw timestamps jitter by a millisecond or two, which reads as judder).
    func nextTimeStep(frameInterval: Double) -> Double {
        let now = CACurrentMediaTime()
        defer { lastTimestamp = now }
        guard let last = lastTimestamp else { return frameInterval }
        let raw = now - last
        if raw > 0.25 { return frameInterval }  // resumed after a pause: don't jump
        let frames = max(1, (raw / frameInterval).rounded())
        return min(frames * frameInterval, 0.1)
    }

    /// Forgets the last timestamp, so the first frame after a pause steps by one frame.
    func resetClock() { lastTimestamp = nil }

    /// Encodes one whole frame into `output` (offscreen use and tests).
    func encode(into commandBuffer: MTLCommandBuffer, output: MTLTexture, pointSize: CGSize, dt: Double) {
        encodeScene(into: commandBuffer, size: (output.width, output.height), pointSize: pointSize, dt: dt)
        encodePost(into: commandBuffer, output: output)
    }

    /// Everything except the final pass. The view calls this before it asks for a drawable,
    /// so the main thread never sits waiting on one while there is still work to encode.
    func encodeScene(into commandBuffer: MTLCommandBuffer, size: (Int, Int), pointSize: CGSize, dt: Double) {
        let (width, height) = size
        pendingUniforms = nil
        guard width > 0, height > 0 else { return }
        frameTimes.append(dt)
        if frameTimes.count > 60 { frameTimes.removeFirst() }
        time += dt
        frame &+= 1
        renderedFrames += 1

        // Ease the weather toward the target scene.
        let target = WeatherParams.preset(for: scene)
        if !hasParams {
            params = target
            hasParams = true
        } else {
            params.ease(toward: target, dt: dt)
        }
        if !lensEffects {
            params.lensDroplets = 0
            params.frost = 0
        }

        // Clouds drift at the real wind speed, but sweep in fast when the sky appears and
        // decelerate to it (ease-out), the way the macOS live wallpapers settle.
        let cloudSpeed = cloudSpeedMultiplier
        introElapsed += dt
        cloudAdvection += Double(params.windSpeed) * 0.001 * cloudSpeed * dt
        evolution += dt * cloudSpeed * (0.15 + Double(params.windSpeed) * 0.02)
        let windDir = Double(params.windDirection)
        let windVec = SIMD2<Double>(cos(windDir), sin(windDir)) * Double(params.windSpeed)
        windDisplacement += windVec * dt
        // Kept small and wrapped (the shader adds a per-particle phase), for float precision.
        windDisplacement.x = windDisplacement.x.truncatingRemainder(dividingBy: particleWrap)
        windDisplacement.y = windDisplacement.y.truncatingRemainder(dividingBy: particleWrap)
        if windDisplacement.x < 0 { windDisplacement.x += particleWrap }
        if windDisplacement.y < 0 { windDisplacement.y += particleWrap }
        adaptResolution()

        if date.timeIntervalSince(celestialDate) > 1 || abs(date.timeIntervalSince(celestialDate)) > 60 || celestial == nil {
            celestial = SkyCelestial.snapshot(at: date, latitude: latitude, longitude: longitude)
            celestialDate = date
        }
        let sky = celestial!

        // Resize per-view targets.
        ensureTargets(width: width, height: height, pointSize: pointSize)

        var u = makeUniforms(width: width, height: height, sky: sky, dt: dt)
        updateLightning(&u, now: time)
        let readIndex = Int(frame % 3)
        if let r = readbackBox.take() { applyReadback(r, sky: sky) }
        // Ease exposure every frame (time constant ~1.2 s, quicker while warming up).
        let tau = renderedFrames < 30 ? 0.12 : 1.2
        exposure = exp(log(exposure) + (log(exposureTarget) - log(exposure)) * (1 - exp(-dt / tau)))
        u.time.w = Float(exposure)
        u.precipLight = SIMD4(precipLight, u.precipLight.w)

        // 1–3: atmosphere LUTs, rebuilt only when their inputs move (the sun creeps ~0.004°/s).
        let keyAtmosphere = [u.atmo.x, u.atmo.y, u.atmo.z, u.fog.x, u.fog.y, u.fog.z, u.camera.w]
        let keySky = keyAtmosphere + [u.sunDir.x, u.sunDir.y, u.sunDir.z, u.sunDir.w, u.moonDir.x, u.moonDir.y, u.moonDir.z,
                                      u.moonDir.w, u.atmo.w, u.clouds0.z, u.clouds0.w, u.clouds2.w]
        func moved(_ a: [Float], _ b: [Float]) -> Bool {
            a.count != b.count || zip(a, b).contains { abs($0 - $1) > max(1e-4, abs($1) * 1e-4) }
        }
        let rebuildAtmosphere = moved(keyAtmosphere, lutKeyAtmosphere)
        let rebuildSky = rebuildAtmosphere || moved(keySky, lutKeySky)
        if rebuildAtmosphere { lutKeyAtmosphere = keyAtmosphere }
        if rebuildSky { lutKeySky = keySky }
        if rebuildSky, let enc = commandBuffer.makeComputeCommandEncoder() {
            func dispatch(_ p: MTLComputePipelineState, _ t: MTLTexture) {
                enc.setComputePipelineState(p)
                enc.dispatchThreads(MTLSize(width: t.width, height: t.height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            }
            enc.setBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 0)
            if rebuildAtmosphere {
                enc.setTexture(transLUT, index: 0)
                dispatch(gpu.transmittance, transLUT)
                enc.setTexture(msLUT, index: 0)
                enc.setTexture(transLUT, index: 1)
                dispatch(gpu.multiScatter, msLUT)
            }
            enc.setTexture(skyLUT, index: 0)
            enc.setTexture(transLUT, index: 1)
            enc.setTexture(msLUT, index: 2)
            dispatch(gpu.skyView, skyLUT)
            enc.endEncoding()
        }

        // 4: clouds, raymarched at low resolution with a sub-pixel jitter, then accumulated into a
        // finer buffer (temporal super-resolution).
        let cur = pingPong, prev = 1 - pingPong
        pingPong = prev
        do {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = cloudFrame[0]
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            rp.colorAttachments[1].texture = cloudFrame[1]
            rp.colorAttachments[1].loadAction = .dontCare
            rp.colorAttachments[1].storeAction = .store
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) {
                enc.setRenderPipelineState(gpu.clouds)
                enc.setFragmentBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 0)
                enc.setFragmentTexture(gpu.baseNoise, index: 0)
                enc.setFragmentTexture(gpu.detailNoise, index: 1)
                enc.setFragmentTexture(gpu.weatherMap, index: 2)
                enc.setFragmentTexture(transLUT, index: 3)
                enc.setFragmentTexture(skyLUT, index: 4)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }
        do {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = cloudLight[cur]
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            rp.colorAttachments[1].texture = cloudAux[cur]
            rp.colorAttachments[1].loadAction = .dontCare
            rp.colorAttachments[1].storeAction = .store
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) {
                enc.setRenderPipelineState(gpu.cloudResolve)
                enc.setFragmentBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 0)
                enc.setFragmentTexture(cloudFrame[0], index: 0)
                enc.setFragmentTexture(cloudFrame[1], index: 1)
                enc.setFragmentTexture(cloudLight[prev], index: 2)
                enc.setFragmentTexture(cloudAux[prev], index: 3)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }
        historyValid = true

        // 5–7: full-resolution HDR: sky and clouds, particles, bolts.
        guard let hdr else { return }
        do {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = hdr
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) {
                enc.setRenderPipelineState(gpu.composite)
                enc.setFragmentBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 0)
                enc.setFragmentTexture(skyLUT, index: 0)
                enc.setFragmentTexture(transLUT, index: 1)
                enc.setFragmentTexture(cloudLight[cur], index: 2)
                enc.setFragmentTexture(cloudAux[cur], index: 3)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

                enc.setRenderPipelineState(gpu.precip)
                enc.setVertexBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 0)
                enc.setFragmentBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 0)
                for var layer in precipLayers(dt: dt) {
                    let count = Int(layer.a.y)
                    guard count > 0 else { continue }
                    enc.setVertexBytes(&layer, length: MemoryLayout<PrecipLayerGPU>.stride, index: 1)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
                }

                let segments = activeBoltSegments(now: time)
                if !segments.isEmpty {
                    let n = min(segments.count, 512)
                    let boltBuffer = boltBuffers[Int(frame % 3)]
                    segments.withUnsafeBytes { raw in
                        boltBuffer.contents().copyMemory(from: raw.baseAddress!, byteCount: MemoryLayout<BoltSegmentGPU>.stride * n)
                    }
                    enc.setRenderPipelineState(gpu.bolt)
                    enc.setVertexBuffer(boltBuffer, offset: 0, index: 1)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
                }
                enc.endEncoding()
            }
        }

        // Average the frame for exposure and for the UI on top (often while warming up, then rarely).
        // Frames lit by lightning are skipped, or every flash would make the exposure pump.
        let flashing = u.lightning0.w > 0.01
        if !flashing, renderedFrames < 30 || frame % 8 == 0, let enc = commandBuffer.makeComputeCommandEncoder() {
            let buffer = readbackBuffers[readIndex]
            enc.setComputePipelineState(gpu.readback)
            enc.setTexture(hdr, index: 0)
            enc.setTexture(skyLUT, index: 1)
            enc.setBuffer(buffer, offset: 0, index: 0)
            enc.setBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 1)
            enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            enc.endEncoding()
            let box = readbackBox
            nonisolated(unsafe) let shared = buffer  // CPU-visible; read only after the GPU finishes
            commandBuffer.addCompletedHandler { _ in
                let p = shared.contents().bindMemory(to: SIMD4<Float>.self, capacity: 3)
                box.store(p[0], p[1], skyLog: p[2].w)
            }
        }

        // GPU time for this frame, to drive the dynamic resolution and the HUD.
        let box = readbackBox
        commandBuffer.addCompletedHandler { cb in
            let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            if ms > 0 && ms < 1000 { box.storeGPUTime(ms) }
        }

        let avg = frameTimes.reduce(0, +) / Double(max(frameTimes.count, 1))
        stats.fps = avg > 0 ? 1 / avg : 0
        stats.sunElevation = sky.sun.elevation * 180 / .pi
        stats.phase = sky.phase
        pendingUniforms = u
    }

    /// The final pass, into the drawable.
    func encodePost(into commandBuffer: MTLCommandBuffer, output: MTLTexture) {
        guard var u = pendingUniforms, let hdr else { return }
        pendingUniforms = nil
        do {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = output
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) {
                enc.setRenderPipelineState(gpu.post)
                enc.setFragmentBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 0)
                enc.setFragmentTexture(hdr, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }
    }

    // MARK: Dynamic resolution

    /// Steps the cloud buffer down when the GPU nears the frame budget, and back up when it
    /// has plenty of headroom; hysteresis and dwell times keep it from flapping.
    private func adaptResolution() {
        framesSinceLevelChange += 1
        let times = readbackBox.takeGPUTimes()
        guard !times.isEmpty else { return }
        for t in times { gpuAverage = gpuAverage == 0 ? t : gpuAverage * 0.92 + t * 0.08 }
        stats.gpuMilliseconds = gpuAverage
        guard !staticMode else { return }
        let budget = frameBudget * 1000
        if gpuAverage > budget * 0.72, cloudLevel < Self.cloudLevels.count - 1, framesSinceLevelChange > 30 {
            cloudLevel += 1
            framesSinceLevelChange = 0
        } else if gpuAverage < budget * 0.38, cloudLevel > 0, framesSinceLevelChange > 180 {
            cloudLevel -= 1
            framesSinceLevelChange = 0
        }
        stats.cloudResolution = Self.cloudLevels[cloudLevel]
    }

    // MARK: Uniforms

    private func makeUniforms(width: Int, height: Int, sky: SkyCelestial.Snapshot, dt: Double) -> SkyUniforms {
        var u = SkyUniforms()
        let p = params
        let cloudW = cloudFrame.first?.width ?? 1, cloudH = cloudFrame.first?.height ?? 1
        u.viewport = SIMD4(Float(width), Float(height), Float(cloudW), Float(cloudH))
        // Wrapped at six hours: shimmer, twinkle and flutter reset once in that time, and float
        // precision stays at ~2 ms.
        u.time = SIMD4(Float(time.truncatingRemainder(dividingBy: 21600)), Float(frame % 4096), Float(dt), Float(exposure))

        // Camera: portrait screens get a 78° vertical view, landscape an 88° horizontal one,
        // tilted up so the bottom edge sits just above the horizon.
        let aspect = Double(width) / Double(height)
        let tanY: Double, tanX: Double
        if aspect < 1 {
            tanY = tan(39 * Double.pi / 180)
            tanX = tanY * aspect
        } else {
            tanX = tan(44 * Double.pi / 180)
            tanY = max(tanX / aspect, tan(22 * Double.pi / 180))
        }
        let pitch = atan(tanY) + 1.5 * Double.pi / 180
        u.camera = SIMD4(Float(tanX), Float(tanY), Float(pitch), 0.01)

        // Rainbow scenes look away from the sun only while a bow can form (sun below ~42°);
        // with a high sun they face it instead, for the bright gaps and light shafts.
        var azOffset = Double(p.viewAzimuthOffset)
        if p.rainbow > 0.01 {
            let low = smoothstep(40, 28, sky.sun.elevation * 180 / .pi)
            azOffset = 0.35 + (azOffset - 0.35) * low
        }
        let viewAz = sky.sun.azimuth + azOffset
        let sunDir = SkyCelestial.engineDirection(sky.sun, viewAzimuth: viewAz)
        let moonDir = SkyCelestial.engineDirection(sky.moon.position, viewAzimuth: viewAz)
        let sunIrradiance: Float = 20
        // The moon is boosted far above its real 2.5e-6 of the sun so moonlit clouds stay readable.
        let moonIrradiance = Float(20 * 2.5e-6 * 600 * sky.moon.illumination) * Float(smoothstep(-0.05, 0.05, sky.moon.position.elevation))
        u.sunDir = SIMD4(sunDir, sunIrradiance)
        u.moonDir = SIMD4(moonDir, moonIrradiance)
        let sunDeg = sky.sun.elevation * 180 / .pi
        let night = smoothstep(-4, -14, sunDeg)
        u.night = SIMD4(Float(sky.moon.illumination), sky.moon.waxing ? 1 : -1, Float(night), Float(smoothstep(-2, -12, sunDeg)))

        // The clouds are lit by the sun, or by the moon once the sun has set.
        let sunWeight = smoothstep(-6, -2, sunDeg)
        if sunWeight > 0.01 {
            u.mainLight = SIMD4(sunDir, sunIrradiance * Float(sunWeight))
        } else {
            u.mainLight = SIMD4(moonDir, moonIrradiance)
        }

        u.atmo = SIMD4(p.mieDensity, p.mieHeight, p.mieAbsorption, p.mieAnisotropy)
        u.fog = SIMD4(p.fogDensity, p.fogHeight, p.smoke, 0)
        u.clouds0 = SIMD4(p.coverage, p.cloudType, p.cloudBase, p.cloudThickness)
        u.clouds1 = SIMD4(p.cloudDensity, p.cloudStretch, Float(cloudAdvection.truncatingRemainder(dividingBy: 26 * 50)), 0)
        // How much of the direct light an overcast deck lets through, for the fog under it.
        let opticalBulk = Double(p.coverage) * Double(p.cloudDensity) * min(Double(p.cloudThickness), 3) / 1.5
        let shade = 1 - 0.88 * min(1, pow(Double(p.coverage), 1.5) * min(1, opticalBulk))
        u.clouds2 = SIMD4(Float(evolution.truncatingRemainder(dividingBy: 5000)), cos(p.windDirection), sin(p.windDirection), Float(shade))
        let wd = Double(p.windDirection)
        u.wind = SIMD4(Float(cos(wd)) * p.windSpeed, Float(sin(wd)) * p.windSpeed, p.windSpeed, 0)
        u.windDisp = SIMD4(Float(windDisplacement.x), Float(windDisplacement.y), 0, 0)
        u.precip0 = SIMD4(p.rainRate, p.snowRate, p.iceRate, p.motesRate)
        u.effects = SIMD4(p.godRays, p.rainbow, p.lensDroplets, p.frost)
        // History blend: more of the new frame when clouds move fast (the 25× intro, gales),
        // so moving clouds don't leave trails.
        let temporal: Float = (!historyValid || staticMode) ? 1
            : min(1, 0.07 + p.windSpeed * 0.01 * Float(cloudSpeedMultiplier))
        // Halton (2, 3) sub-pixel offsets, eight per cycle, centred on the pixel.
        func halton(_ i: Int, _ b: Int) -> Float {
            var f: Float = 1, r: Float = 0, i = i
            while i > 0 { f /= Float(b); r += f * Float(i % b); i /= b }
            return r
        }
        let hi = Int(frame % 8) + 1
        let resolved = cloudLight.first
        u.cloudJitter = SIMD4(staticMode ? 0 : halton(hi, 2) - 0.5, staticMode ? 0 : halton(hi, 3) - 0.5,
                              Float(resolved?.width ?? 1), Float(resolved?.height ?? 1))
        u.tier = SIMD4(Float(staticMode ? max(tier.cloudSteps, 72) : tier.cloudSteps), Float(tier.lightSteps),
                       Float(tier.godRaySteps), temporal)
        let stars = SkyCelestial.starRotation(viewAzimuth: viewAz, latitude: sky.latitude, siderealAngle: sky.siderealAngle)
        let rows = stars.transpose
        u.star0 = SIMD4(rows.columns.0, 0)
        u.star1 = SIMD4(rows.columns.1, 0)
        u.star2 = SIMD4(rows.columns.2, 0)
        return u
    }

    private func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = max(0, min(1, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }

    // MARK: Exposure

    private func applyReadback(_ r: (hdr: SIMD3<Float>, log: Float, display: SIMD4<Float>, skyLog: Float), sky: SkyCelestial.Snapshot) {
        // Meter half on the frame and half on the cloud-free sky, so a bright cloud doesn't crush the blue.
        let logAvg = exp((log(max(Double(r.log), 1e-7)) + log(max(Double(r.skyLog), 1e-7))) / 2)
        let sunDeg = sky.sun.elevation * 180 / .pi
        let day = smoothstep(-8, 4, sunDeg)
        // Darker key at night and under heavy storm decks, so storms read as dark, not grey.
        let storm = max(0, min(1, (Double(params.coverage * params.cloudDensity * params.cloudThickness) - 1.5) / 12))
        // Smoke reads as a dim, sepia day rather than a bright haze.
        let smoke = Double(min(params.smoke, 2)) / 2
        let key = (0.05 + 0.19 * day) * (1 - 0.5 * storm) * (1 - 0.45 * smoke)
        let target = min(max(key / logAvg, 0.02), 4000)
        exposureTarget = target
        if !exposureSeeded {
            exposure = target
            exposureSeeded = true
        }
        precipLight = r.hdr * 1.1
        stats.displayColor = SIMD3(Double(r.display.x), Double(r.display.y), Double(r.display.z))
        stats.displayLuminance = Double(r.display.w)
    }

    // MARK: Lightning

    private func updateLightning(_ u: inout SkyUniforms, now: Double) {
        strikes.removeAll { $0.finished(at: now) }
        let rate = Double(params.lightningRate) / 60
        if rate > 0.001, now >= nextStrike, !staticMode {
            strikes.append(makeStrike(at: now, u: u))
            nextStrike = now + max(0.4, -log(Double.random(in: 0.0001...1, using: &rng)) / rate)
        } else if rate <= 0.001 {
            nextStrike = now + 2
        }
        var best: Strike?
        var bestI: Float = 0
        var total: Float = 0
        for s in strikes {
            let i = s.intensity(at: now)
            total += i
            if i > bestI { bestI = i; best = s }
        }
        if let best, total > 0.002 {
            u.lightning0 = SIMD4(best.position, total * 6)
            u.lightning1 = SIMD4(best.ndc.x, best.ndc.y, 0, 0)
            u.precipLight.w = total * 0.6
        }
    }

    private func makeStrike(at now: Double, u: SkyUniforms) -> Strike {
        let p = params
        let tanX = Double(u.camera.x)
        let az = Double.random(in: -atan(tanX) * 0.85...atan(tanX) * 0.85, using: &rng)
        let dist = Double.random(in: 3...13, using: &rng)
        let alt = Double(p.cloudBase) + Double(p.cloudThickness) * Double.random(in: 0.2...0.55, using: &rng)
        let pos = SIMD3<Float>(Float(sin(az) * dist), Float(6360 + alt), Float(cos(az) * dist))
        let ndc = project(SIMD3(sin(az) * dist, alt, cos(az) * dist), u: u)
        let baseNDC = project(SIMD3(sin(az) * dist, Double(p.cloudBase), cos(az) * dist), u: u)
        var pulses: [(Double, Double, Float)] = []
        var offset = 0.0
        for k in 0..<Int.random(in: 1...4, using: &rng) {
            pulses.append((offset, Double.random(in: 0.05...0.12, using: &rng), k == 0 ? 1 : Float.random(in: 0.4...0.9, using: &rng)))
            offset += Double.random(in: 0.06...0.25, using: &rng)
        }
        var bolt: [BoltSegmentGPU] = []
        if Double.random(in: 0...1, using: &rng) < Double(p.boltChance) {
            bolt = makeBolt(from: baseNDC, aspect: Double(u.viewport.x / max(u.viewport.y, 1)))
        }
        return Strike(start: now, pulses: pulses, position: pos, ndc: ndc, bolt: bolt)
    }

    private func project(_ p: SIMD3<Double>, u: SkyUniforms) -> SIMD2<Float> {
        let pitch = Double(u.camera.z)
        let cy = p.y * cos(pitch) - p.z * sin(pitch)
        let cz = p.y * sin(pitch) + p.z * cos(pitch)
        guard cz > 0.01 else { return SIMD2(0, -2) }
        return SIMD2(Float(p.x / (cz * Double(u.camera.x))), Float(cy / (cz * Double(u.camera.y))))
    }

    /// Midpoint-displaced branching bolt from the cloud base to below the screen.
    private func makeBolt(from start: SIMD2<Float>, aspect: Double) -> [BoltSegmentGPU] {
        var segments: [BoltSegmentGPU] = []
        func branch(_ a: SIMD2<Double>, _ b: SIMD2<Double>, depth: Int, width: Float, intensity: Float) {
            var points = [a, b]
            for _ in 0..<depth {
                var next: [SIMD2<Double>] = [points[0]]
                for i in 1..<points.count {
                    let p0 = points[i - 1], p1 = points[i]
                    let d = p1 - p0
                    let len = simd_length(SIMD2(d.x * aspect, d.y))
                    let normal = SIMD2(-d.y, d.x * aspect * aspect) / max(simd_length(SIMD2(-d.y, d.x * aspect * aspect)), 1e-6)
                    let mid = (p0 + p1) / 2 + normal * len * Double.random(in: -0.22...0.22, using: &rng) / aspect
                    next.append(mid)
                    next.append(p1)
                }
                points = next
            }
            for i in 1..<points.count {
                segments.append(BoltSegmentGPU(
                    a: SIMD4(Float(points[i - 1].x), Float(points[i - 1].y), Float(points[i].x), Float(points[i].y)),
                    b: SIMD4(width, intensity, 0, 0)))
            }
            if depth >= 4 {
                for _ in 0..<Int.random(in: 1...3, using: &rng) {
                    let idx = Int.random(in: 1..<(points.count - 1), using: &rng)
                    let from = points[idx]
                    let to = from + SIMD2(Double.random(in: -0.35...0.35, using: &rng), -Double.random(in: 0.2...0.5, using: &rng))
                    branch(from, to, depth: depth - 2, width: width * 0.55, intensity: intensity * 0.5)
                }
            }
        }
        let a = SIMD2(Double(start.x), Double(start.y))
        let b = SIMD2(a.x + Double.random(in: -0.25...0.25, using: &rng), -1.15)
        branch(a, b, depth: 6, width: 1.6, intensity: 1)
        return segments
    }

    private func activeBoltSegments(now: Double) -> [BoltSegmentGPU] {
        var out: [BoltSegmentGPU] = []
        for s in strikes where !s.bolt.isEmpty && now - s.start < 0.45 {
            let env = s.intensity(at: now)
            for var seg in s.bolt {
                seg.b.y *= env
                out.append(seg)
            }
        }
        return out
    }

    // MARK: Particles

    private func precipLayers(dt: Double) -> [PrecipLayerGPU] {
        var layers = precipLayerShapes()
        for i in layers.indices {
            let seed = layers[i].c.y
            var f = (fallDistance[seed] ?? 0) + Double(layers[i].a.w) * dt
            f = f.truncatingRemainder(dividingBy: particleWrap)
            fallDistance[seed] = f
            layers[i].d = SIMD4(Float(f), 0, 0, 0)
        }
        return layers
    }

    private func precipLayerShapes() -> [PrecipLayerGPU] {
        let p = params
        let scale = tier.particleScale * (staticMode ? 0.6 : 1)
        func count(_ rate: Float, _ maxCount: Double) -> Float { Float((Double(rate) * maxCount * scale).rounded()) }
        var layers: [PrecipLayerGPU] = []
        if p.rainRate > 0.01 {
            // Terminal velocity grows with drop size: drizzle ~2 m/s, heavy rain ~9 m/s.
            let terminal = 2 + 7 * min(p.dropSize, 1.4)
            layers.append(PrecipLayerGPU(
                a: SIMD4(0, count(p.rainRate, 12000), 0.0012 * p.dropSize, terminal),
                b: SIMD4(0.018 + 0.012 * p.dropSize, 1, 0, 22),
                c: SIMD4(0.22 + 0.12 * p.rainRate, 11, 0, 0)))
        }
        if p.snowRate > 0.01 {
            layers.append(PrecipLayerGPU(
                a: SIMD4(1, count(min(p.snowRate, 1), 9000), 0.012, 1.1),
                b: SIMD4(0, 1, 0.35, 18),
                c: SIMD4(0.75, 23, 1, 0)))
        }
        if p.snowRate > 1.01 {
            // Blizzards add a dense veil of fine, faster flakes behind the big ones.
            layers.append(PrecipLayerGPU(
                a: SIMD4(1, count(p.snowRate - 1, 16000), 0.005, 1.8),
                b: SIMD4(0, 1, 0.15, 14),
                c: SIMD4(0.85, 29, 0, 0)))
        }
        if p.iceRate > 0.01 {
            let terminal = 6 + p.iceSize * 1600
            layers.append(PrecipLayerGPU(
                a: SIMD4(2, count(p.iceRate, p.iceSize > 0.006 ? 2500 : 5000), p.iceSize * 0.6, terminal),
                b: SIMD4(0.005, 1, 0, 16),
                c: SIMD4(0.85, 37, 0, 0)))
        }
        if p.motesRate > 0.01 {
            layers.append(PrecipLayerGPU(
                a: SIMD4(3, count(p.motesRate, 1400), 0.0009, 0.15),
                b: SIMD4(0.03, 1, 0.6, 14),
                c: SIMD4(0.35, 53, 0, 0)))
        }
        return layers
    }

    // MARK: Targets

    private func ensureTargets(width: Int, height: Int, pointSize: CGSize) {
        if hdr?.width != width || hdr?.height != height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: SkyGPU.hdrFormat, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            hdr = gpu.device.makeTexture(descriptor: d)
        }
        let scale = tier.cloudScale * (staticMode ? 1.6 : Self.cloudLevels[cloudLevel])
        // Rounded to 8 px so a live window resize reallocates (and drops history) rarely.
        func q(_ v: Double) -> Int { max(16, Int((v * scale / 8).rounded()) * 8) }
        let cw = q(Double(pointSize.width)), ch = q(Double(pointSize.height))
        func tex(_ w: Int, _ h: Int) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: SkyGPU.hdrFormat, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return gpu.device.makeTexture(descriptor: d)!
        }
        // Changing the raymarch size (dynamic resolution) keeps the accumulated history.
        if cloudFrame.first?.width != cw || cloudFrame.first?.height != ch {
            cloudFrame = [tex(cw, ch), tex(cw, ch)]
        }
        let resolve = max(tier.cloudResolveScale, scale)
        let rw = max(16, Int((Double(pointSize.width) * resolve / 8).rounded()) * 8)
        let rh = max(16, Int((Double(pointSize.height) * resolve / 8).rounded()) * 8)
        if cloudLight.first?.width != rw || cloudLight.first?.height != rh {
            cloudLight = [tex(rw, rh), tex(rw, rh)]
            cloudAux = [tex(rw, rh), tex(rw, rh)]
            historyValid = false
        }
    }
}
