import Foundation
import simd

public struct AvianEyeController {
    /// Bird-local metres. Forward is -X and up is +Y.
    public var target: SIMD3<Float>?
    public var divergence: Float = 0
    private(set) var gaze = SIMD2<Float>.zero
    private(set) var dart: Float = 0
    private(set) var blink: Float = 0
    private(set) var third: Float = 0
    private var nextBlink: Float = 1.5
    private var nextDart: Float = 0.38
    private var snap: Float = 0
    public init() {}
    mutating func step(_ dt: Float, time: Float, curious: Bool, squint: Float) {
        nextDart -= dt
        nextBlink -= dt
        if nextDart <= 0 {
            snap = .random(in: -1...1)
            nextDart = curious ? .random(in: 0.18...0.4) : .random(in: 0.65...1.6)
        }
        var goal = SIMD2<Float>(snap*(curious ? 0.86 : 0.16), 0.09*sin(2*time))
        if let target {
            let d = target-SIMD3<Float>(-0.018,0.072,0)
            goal = SIMD2(atan2(d.z,-d.x),atan2(d.y,max(0.001,hypot(d.x,d.z))))
            goal = simd_clamp(goal, SIMD2(-1.17,-0.65), SIMD2(1.17,0.65))
        }
        gaze += (goal-gaze)*(1-exp(-dt*22))
        dart += (snap*0.105-dart)*(1-exp(-dt*70))
        if nextBlink < -0.18 { nextBlink = .random(in: 1.9...5.1) }
        let t = -nextBlink
        third = ramp(0,0.039,t)*(1-ramp(0.046,0.105,t))
        blink = max(squint, ramp(0.026,0.077,t)*(1-ramp(0.087,0.166,t)))
    }
}
