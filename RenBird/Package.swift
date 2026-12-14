// swift-tools-version: 6.0
import PackageDescription
import Foundation

let resources = ["RenBird.usdz", "Chirp.wav", "macosx.metallib", "iphoneos.metallib", "iphonesimulator.metallib"]
let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Sources/RenBird/Resources")
let extras = (try? FileManager.default.contentsOfDirectory(atPath:folder.path))?.filter { !resources.contains($0) }.map { "Resources/"+$0 } ?? []
let package = Package(
    name: "RenBird", platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name:"RenBird",targets:["RenBird"]),.executable(name:"BirdDemo",targets:["BirdDemo"])],
    targets: [
        .target(name:"RenBird",exclude:extras, resources:resources.map { .process("Resources/"+$0) } + [.process("FeatherShader.metal")]),
        .executableTarget(name:"BirdDemo",dependencies:["RenBird"]),
        .testTarget(name:"RenBirdTests",dependencies:["RenBird"])
    ])
