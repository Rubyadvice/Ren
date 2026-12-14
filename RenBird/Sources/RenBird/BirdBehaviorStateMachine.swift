import Foundation
import simd

public enum BirdBehavior: String, CaseIterable, Sendable {
    case idlePerch, lookAround, peckAndForage, preenAndFluff, hop, fly
    var duration: Float {
        switch self {
        case .idlePerch: .infinity
        case .lookAround: 1.8
        case .peckAndForage: 1.4
        case .preenAndFluff: 2.25
        case .hop: 0.72
        case .fly: 3.5
        }
    }
}

func clamp01(_ x: Float) -> Float { min(1, max(0, x)) }
func ramp(_ a: Float, _ b: Float, _ t: Float) -> Float {
    let u = clamp01((t-a)/(b-a))
    return u*u*(3-2*u)
}

public struct BirdBehaviorStateMachine {
    public private(set) var state = BirdBehavior.idlePerch
    public private(set) var elapsed: Float = 0
    private var pending: BirdBehavior?
    private(set) var transition: Float = 1
    public init() {}
    public mutating func trigger(_ next: BirdBehavior) {
        if state == .fly && elapsed < 2.8 {
            if next != .fly { pending = next }
            if elapsed > 0.6 { elapsed = 2.8; transition = 0 }
            return
        }
        if state == .hop && elapsed < 0.58 { pending = next; return }
        state = next
        transition = 0
        elapsed = 0
    }
    mutating func step(_ dt: Float) {
        elapsed += dt
        if state == .fly && pending != nil && elapsed >= 0.6 && elapsed < 2.8 { elapsed = 2.8 }
        transition = min(1, transition+dt*9)
        if elapsed >= state.duration {
            let next = pending ?? .idlePerch
            pending = nil
            trigger(next)
        }
    }
}
