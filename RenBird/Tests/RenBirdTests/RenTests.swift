import Testing
import RealityKit
@testable import RenBird

@Test @MainActor func loadAndAnimate() async throws {
    let bird = try await BirdEntity.make()
    let rig = try #require(bird.rig)
    #expect(rig.availableAnimations.count == 6)
    #expect(bird.morphs?.weightSet.count == 3)
    #expect(bird.featherSlots.count == 3)
    for state in BirdBehavior.allCases {
        bird.trigger(state)
        for _ in 0..<240 {
            bird.advance(1/60)
            #expect(rig.jointTransforms.allSatisfy { $0.rotation.real.isFinite && $0.translation.y.isFinite })
        }
        #expect(bird.behavior.state == .idlePerch)
    }
}

@Test @MainActor func peckReachesGround() async throws {
    let bird = try await BirdEntity.make()
    let rig = try #require(bird.rig)
    let index = try #require(bird.joints["beak_upper"])
    func height() -> Float {
        var p = SIMD4<Float>(-0.0204,0.0032,0,1)
        let pose = rig.jointTransforms
        for name in rig.jointNames[index].split(separator:"/").reversed() {
            p = pose[bird.joints[String(name)]!].matrix * p
        }
        return p.y
    }
    #expect(height() > 0.07)
    bird.trigger(.peckAndForage)
    for _ in 0..<42 { bird.advance(1/120) }
    let low = height()
    #expect(low < 0.007)
    #expect(low > -0.002)
}

@Test func plantedAnkle() {
    for drop: Float in [1.33,1.7,1.93] {
        let q = solveLeg(dx:-0.13,drop:drop)
        let a: Float = hypot(0.92,0.98), b: Float = hypot(0.88,0.92)
        #expect(abs(a*cos(q.x)+b*cos(q.y)-drop) < 0.0001)
        #expect(abs(a*sin(q.x)+b*sin(q.y)+0.13) < 0.0001)
    }
}

import Foundation

@Test @MainActor func flightAndNeckPoses() async throws {
    let bird = try await BirdEntity.make()
    let rig = try #require(bird.rig)
    var samples = [[String:[Float]]]()
    for state in [BirdBehavior.fly,.lookAround,.preenAndFluff] {
        bird.trigger(state)
        var levels = [Float]()
        for frame in 1...216 {
            bird.advance(1/60)
            let pose = rig.jointTransforms
            if state == .fly && (35...74).contains(frame) {
                var tip = SIMD4<Float>(0.021,-0.008,-0.01,1)
                for part in rig.jointNames[bird.joints["wingtip_L"]!].split(separator:"/").reversed() {
                    tip = pose[bird.joints[String(part)]!].matrix * tip
                }
                levels.append(tip.y)
            }
            let marks = state == .fly ? [16,38,44,50,56,112,181] : [61]
            if marks.contains(frame) {
                var snapshot = [String:[Float]]()
                for (name,i) in bird.joints {
                    let q = pose[i].rotation.vector, p = pose[i].translation - bird.rest[i].translation
                    snapshot[name] = [q.w,q.x,-q.z,q.y,p.x*100,-p.z*100,p.y*100]
                }
                samples.append(snapshot)
            }
        }
        if state == .fly { #expect(levels.max()! - levels.min()! > 0.11) }
    }
    if let path = ProcessInfo.processInfo.environment["REN_POSE_FILE"] {
        try JSONEncoder().encode(samples).write(to:URL(fileURLWithPath:path))
    }
}

@Test @MainActor func fullFluffPreenKeepsWingLayersTogether() async throws {
    let bird = try await BirdEntity.make()
    let rig = try #require(bird.rig)
    bird.fluff = 1
    bird.wind = 1
    bird.trigger(.preenAndFluff)
    for frame in 1...150 {
        bird.advance(1/60)
        if frame < 30 { continue }
        let pose = rig.jointTransforms
        for side in ["L","R"] {
            let parent = try #require(bird.joints["clavicle_"+side])
            let sign: Float = side == "L" ? 1 : -1
            let expansion = sign*(pose[parent].translation.z-bird.rest[parent].translation.z)
            #expect(expansion > 0 && expansion <= 0.00254)
            for name in ["shoulder_", "elbow_", "wrist_", "wingtip_", "fan0_", "fan11_"] {
                let i = try #require(bird.joints[name+side])
                #expect(pose[i].translation == bird.rest[i].translation)
            }
        }
    }
}
