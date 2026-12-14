import Foundation
import RealityKit
import Metal

public enum BirdError: Error { case missingAsset, missingRig, missingMetal, missingFeathers }

@MainActor public final class BirdEntity: Entity {
    public private(set) var rig: ModelEntity?
    public private(set) var joints: [String:Int] = [:]
    public var morphs: BlendShapeWeightsComponent? {
        get { rig?.components[BlendShapeWeightsComponent.self] }
        set { if let newValue { rig?.components.set(newValue) } }
    }
    public var wind: Float = 0.22
    public var fluff: Float = 0
    public var perchRadius: Float = 0
    public var eyes = AvianEyeController()
    public internal(set) var behavior = BirdBehaviorStateMachine()
    var rest = [Transform]()
    var motion = Motion()
    var featherSlots = [Int]()
    public required init() { super.init() }
    public func trigger(_ next: BirdBehavior) { behavior.trigger(next) }

    private static let register: Void = {
        BirdMarker.registerComponent()
        AvianPhysicsSystem.registerSystem()
    }()
    public static func make() async throws -> BirdEntity {
        _ = register
        guard let url = Bundle.module.url(forResource:"RenBird",withExtension:"usdz") else { throw BirdError.missingAsset }
        let bird = BirdEntity()
        let asset = try await Entity(contentsOf:url)
        guard let rig = asset.findEntity(named:"Ren") as? ModelEntity,
              var model = rig.model, rig.jointNames.count == 71 else { throw BirdError.missingRig }
        bird.addChild(asset)
        bird.rig = rig
        bird.rest = rig.jointTransforms
        for (index, path) in rig.jointNames.enumerated() {
            bird.joints[String(path.split(separator:"/").last!)] = index
        }
        bird.morphs = BlendShapeWeightsComponent(weightsMapping:.init(meshResource:model.mesh))
        guard let device = MTLCreateSystemDefaultDevice() else { throw BirdError.missingMetal }
        let library: any MTLLibrary
        if let url = Bundle.module.url(forResource:"default",withExtension:"metallib") {
            library = try device.makeLibrary(URL:url)
        } else {
            #if os(macOS)
            let platform = "macosx"
            #elseif targetEnvironment(simulator)
            let platform = "iphonesimulator"
            #else
            let platform = "iphoneos"
            #endif
            guard let url = Bundle.module.url(forResource:platform,withExtension:"metallib") else { throw BirdError.missingMetal }
            library = try device.makeLibrary(URL:url)
        }
        let surface = CustomMaterial.SurfaceShader(named:"renVanes",in:library)
        let geometry = CustomMaterial.GeometryModifier(named:"renGroom",in:library)
        for (index,material) in model.materials.enumerated() {
            guard let kind = ["Body","Down","Plumage"].firstIndex(of:material.name ?? "") else { continue }
            var shader = try CustomMaterial(from:material,surfaceShader:surface,geometryModifier:kind == 2 ? nil : geometry)
            shader.custom.value = [0,0,Float(kind),0]
            shader.faceCulling = .none
            model.materials[index] = shader
            bird.featherSlots.append(index)
        }
        guard bird.featherSlots.count == 3 else { throw BirdError.missingFeathers }
        rig.model = model
        bird.components.set(BirdMarker())
        return bird
    }
}
