import Foundation
import RealityKit
import simd

struct BirdMarker: Component {}
struct Spring {
    var x: Float = 0, v: Float = 0
    mutating func step(_ dt: Float, _ target: Float, _ frequency: Float) {
        let count = max(1,Int(ceil(dt*120)))
        let h = dt/Float(count)
        for _ in 0..<count {
            v += h*(frequency*frequency*(target-x)-1.28*frequency*v)
            x += v*h
        }
    }
}
struct Motion {
    var tail = Spring(), down = Spring(), heave = Spring()
    var time: Float = 0, beat: Float = 0, lastLift: Float = 0
    var previous = [Transform]()
}
public struct AvianPhysicsSystem: System {
    static let query = EntityQuery(where:.has(BirdMarker.self))
    public init(scene: Scene) {}
    public func update(context: SceneUpdateContext) {
        for entity in context.entities(matching:Self.query,updatingSystemWhen:.rendering) {
            (entity as? BirdEntity)?.advance(min(0.05,Float(context.deltaTime)))
        }
    }
}
private func rotation(_ x: Float, _ y: Float, _ z: Float) -> simd_quatf {
    simd_quatf(angle:x,axis:[1,0,0]) * simd_quatf(angle:y,axis:[0,1,0]) * simd_quatf(angle:z,axis:[0,0,1])
}
/// Sagittal IK with a forward knee. Solve in centimetres for the two segment lengths.
func solveLeg(dx: Float, drop: Float) -> SIMD2<Float> {
    let a: Float = hypot(0.92,0.98), b: Float = hypot(0.88,0.92)
    let r = min(a+b-0.0001,max(abs(a-b)+0.0001,hypot(dx,drop)))
    let line = atan2(dx,drop)
    return [line-acos((a*a+r*r-b*b)/(2*a*r)),line+acos((b*b+r*r-a*a)/(2*b*r))]
}
extension BirdEntity {
    func advance(_ dt: Float) {
        guard let rig else { return }
        let triggered = behavior.transition == 0
        behavior.step(dt)
        // Timed returns to idle can start inside step. Blend from the last
        // displayed pose rather than replaying the pose from the previous trigger.
        if triggered || behavior.transition == 0 { motion.previous = rig.jointTransforms }
        motion.time += dt
        let t = behavior.elapsed, now = motion.time, state = behavior.state
        let fly = state == .fly, hop = state == .hop
        let air: Float = fly ? ramp(0.12,0.57,t)*(1-ramp(2.76,3.29,t)) : 0
        let flare: Float = fly ? ramp(2.68,3.02,t)*(1-ramp(3.07,3.4,t)) : 0
        let glide: Float = fly ? ramp(1.3,1.68,t)*(1-ramp(2.3,2.66,t)) : 0
        let jump = clamp01((t-0.14)/0.37)
        let arc: Float = hop ? 4*jump*(1-jump) : 0
        let land: Float = hop ? 0.51 : 3.29
        let squat: Float = hop || fly ? max(0,1-abs(t-0.09)/0.09)+max(0,1-abs(t-land-0.045)/0.1) : 0
        // Feed a bounded aerodynamic correction into the authored takeoff path.
        // Net vertical force uses relative wing speed and bank angle.
        let turn = air*sin(1.81*t)
        let previousPhase = motion.beat
        let power = max(0,-cos(previousPhase))
        let speed = (5.6 + 3.2*power + 0.6*wind)
        let liftCoefficient: Float = 0.46 + 0.97*power
        let force = 0.5 * Float(1.225) * speed*speed * 0.0058 * liftCoefficient * cos(0.28*turn)
        let correction = (force/0.016-9.81)/1000
        motion.heave.step(dt,air*(1-glide)*max(-0.004,min(0.004,correction)),28)
        let lift = (0.028+motion.heave.x)*air+0.016*arc
        let velocity = (lift-motion.lastLift)/max(dt,0.001)
        motion.lastLift = lift
        let breath = sin(3.7*now)
        let preen: Float = state == .preenAndFluff ? pow(sin(.pi*t/2.25),2) : 0
        let peck: Float = state == .peckAndForage ? pow(abs(sin(.pi*t/0.7)),10) : 0
        let chirp: Float = state == .lookAround ? max(0,sin(24*t))*(1-ramp(0.5,0.8,t)) : 0
        let shake = preen*sin(49*now)
        motion.beat = (motion.beat+dt*2*Float.pi*(2.45+0.44*abs(turn)+0.25*clamp01(wind))).truncatingRemainder(dividingBy:2*Float.pi)
        let phase = motion.beat, recovery = max(0,cos(phase))
        let spread: Float = fly ? ramp(0.04,0.43,t)*(1-ramp(3.09,3.47,t)) : 0
        let flap = air*(1-glide)*(1-0.75*flare)
        motion.tail.step(dt,-velocity*2+0.37*squat+0.42*flare-0.12*air,19)
        motion.down.step(dt,clamp01(fluff)+preen+0.28*squat-velocity,24)
        eyes.step(dt,time:now,curious:state == .lookAround,squint:preen*0.62)
        var pose = rest
        func joint(_ name: String, _ x: Float = 0, _ y: Float = 0, _ z: Float = 0) {
            if let i = joints[name] { pose[i].rotation = rotation(x,y,z) }
        }
        let pitch = 0.78*peck+0.39*air-0.41*flare
        let bob = 0.034*breath-0.49*squat-0.22*peck
        let shift = 0.09*sin(2*now)
        pose[joints["root"]!].translation = [-0.027*turn-0.009*arc,lift,0.012*air*sin(t*3)]
        pose[joints["pelvis"]!].translation += [shift*0.01,bob*0.01,0]
        joint("pelvis",0,0.44*air,pitch)
        joint("spine_01",0.19*turn+0.065*shake,0,0.032*breath)
        joint("spine_02",0,0,0.05*peck)
        let yaw = 0.61*tanh(eyes.gaze.x)+0.49*preen
        let nod = -0.46*eyes.gaze.y+0.4*peck+0.27*preen-0.29*air
        for i in 1...3 { joint("neck_0\(i)",-0.075*turn,yaw*0.21,nod*0.25-0.009*breath) }
        joint("head",0.083*sin(now*2.3),yaw*0.37,nod*0.25-0.005*breath)
        joint("beak_lower",0,0,0.22*chirp+0.1*peck)
        joint("beak_upper",0,0,-0.06*chirp)
        joint("tail_base",0,-0.23*turn,motion.tail.x)
        joint("tail_mid",0,0,0.045*sin(5*now)-0.24*flare)
        for k in 0..<7 { joint("rectrix\(k)",0,Float(k-3)*(0.17*flare+0.094*air),0) }
        let neutral = solveLeg(dx:-0.04,drop:1.9)
        let leg = solveLeg(dx:-0.04-shift,drop:1.9+bob)
        for side in ["L","R"] {
            let s: Float = side == "L" ? 1 : -1
            joint("eye_"+side,0,eyes.dart+s*eyes.divergence,eyes.gaze.y*0.16)
            // The shoulder sweeps out first. Drive the power stroke from its buried
            // pivot, then let the wrist lag and flex on the return stroke.
            let stroke = flap*(sin(phase)+0.11*sin(2*phase))
            let elevation = 0.96*stroke+0.09*spread+0.26*flare
            let sweep = 1.045*spread+0.09*flap*sin(2*phase)+0.21*preen
            joint("clavicle_"+side,-s*elevation,0,0)
            // Offset the common parent in torso space so the mantle and all
            // feather rows track chest expansion without changing their order.
            if let clavicle = joints["clavicle_"+side] {
                let puff = min(1.6, max(-0.1, motion.down.x))
                pose[clavicle].translation.z += s*(0.0013*puff + 0.00045*breath)
            }
            if let shoulder = joints["shoulder_"+side] {
                pose[shoulder].rotation = rotation(0,-s*sweep,0.08*shake) * rotation(-s*1.42*spread,0,0)
            }
            let curl = recovery*flap
            joint("elbow_"+side,0,s*0.11*curl,0.14*spread)
            let gust = clamp01(wind)*(0.013*sin(8*now+s)+0.005*sin(17*now))
            joint("wrist_"+side,0,-s*(0.29*flap*cos(phase)+gust),0.35*curl)
            joint("wingtip_"+side,0,-s*0.11*flap*cos(phase-0.42),-0.16*curl)
            for (jointName, reach) in [("elbow_",0.009),("wrist_",0.011),("wingtip_",0.008)] {
                if let idx = joints[jointName+side] {
                    pose[idx].translation.x += Float(reach)*(spread-0.64*curl)
                }
            }
            for k in 0..<12 {
                let f = Float(k)/11
                joint("fan\(k)_"+side,0,0,(f-0.5)*(0.44*spread+0.19*curl))
            }
            let a = leg.x-neutral.x+1.81*air
            let b = leg.y-neutral.y+1.32*air
            joint("hip_"+side,0,0,a-pitch)
            joint("knee_"+side,0,0,b-a)
            joint("ankle_"+side,0,0,-b+2.51*air)
            joint("foot_"+side,0,0,0.15*air)
            let grip: Float = perchRadius > 0 ? atan2(0.005,perchRadius) : 0
            for toe in ["inner","middle","outer","hallux"] {
                joint(toe+"_"+side,0,0,(toe=="hallux" ? -1 : 1)*(grip*(1-air)+0.28*air+0.32*arc))
            }
        }
        if behavior.transition < 1 && motion.previous.count == pose.count {
            let amount = ramp(0,1,behavior.transition)
            for i in pose.indices {
                let old = motion.previous[i]
                pose[i].rotation = simd_slerp(old.rotation,pose[i].rotation,amount)
                pose[i].translation = simd_mix(old.translation,pose[i].translation,SIMD3(repeating:amount))
            }
        }
        rig.jointTransforms = pose
        if var shapes = morphs {
            for var entry in shapes.weightSet {
                for (i,key) in entry.weightNames.enumerated() {
                    entry.weights[i] = key == "Chirp" ? chirp : (key.hasPrefix("Third") ? eyes.third : eyes.blink)
                }
                shapes.weightSet.set(entry)
            }
            morphs = shapes
        }
        if var model = rig.model {
            for i in featherSlots {
                guard var m = model.materials[i] as? CustomMaterial else { continue }
                m.custom.value = [motion.down.x,clamp01(wind),m.custom.value.z,breath]
                model.materials[i] = m
            }
            rig.model = model
        }
    }
}
