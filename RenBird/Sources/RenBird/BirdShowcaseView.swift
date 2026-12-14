import SwiftUI
import RealityKit
import AVFAudio

public struct BirdShowcaseView: View {
    @State private var bird: BirdEntity?
    @State private var wind: Float = 0.22
    @State private var fluff: Float = 0
    @State private var error: String?
    @State private var song: AVAudioPlayer?
    @State private var dragging = false
    public init() {}
    public var body: some View {
        VStack(spacing: 14) {
            RealityView { content in
                content.camera = .virtual
                do {
                    let ren = try await BirdEntity.make()
                    let camera = PerspectiveCamera()
                    camera.camera.fieldOfViewInDegrees = 42
                    camera.look(at:[0,0.062,0],from:[-0.114,0.121,0.246],relativeTo:nil)
                    content.add(camera)
                    let key = DirectionalLight()
                    key.light.intensity = 1600
                    key.look(at:.zero,from:[-1,2,1],relativeTo:nil)
                    content.add(key)
                    content.add(ren)
                    bird = ren
                    if let url = Bundle.module.url(forResource:"Chirp",withExtension:"wav") {
                        song = try? AVAudioPlayer(contentsOf:url)
                        song?.prepareToPlay()
                    }
                } catch { self.error = String(describing:error) }
            } update: { _ in
                bird?.wind = wind
                bird?.fluff = fluff
            }
            .aspectRatio(1,contentMode:.fit)
            .background(LinearGradient(colors:[Color(red:0.81,green:0.92,blue:1),Color(red:0.51,green:0.74,blue:0.96)],startPoint:.top,endPoint:.bottom))
            .clipShape(RoundedRectangle(cornerRadius:28))
            .overlay { if let error { Text(error) } else if bird == nil { ProgressView() } }
            .contentShape(Rectangle())
            .onTapGesture { trigger(.lookAround) }
            .gesture(DragGesture(minimumDistance:12).onChanged { value in
                if !dragging { trigger(.fly); dragging = true }
                bird?.eyes.target = [-0.1,-Float(value.translation.height)*0.001,Float(value.translation.width)*0.001]
            }.onEnded { _ in
                dragging = false
                bird?.eyes.target = nil
                trigger(.idlePerch)
            })
            Text("Tap to chirp · Drag to fly · Release to land").font(.caption)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:88))]) {
                ForEach(BirdBehavior.allCases,id:\.self) { action in
                    Button(title(action)) { trigger(action) }.buttonStyle(.bordered)
                }
            }
            HStack { Text("Fluff"); Slider(value:$fluff) }
            HStack { Text("Wind"); Slider(value:$wind) }
        }
        .padding()
        .frame(maxWidth:660)
    }
    private func trigger(_ action: BirdBehavior) {
        bird?.trigger(action)
        if action == .lookAround { song?.currentTime = 0; song?.play() }
    }
    private func title(_ action: BirdBehavior) -> String {
        switch action {
        case .idlePerch: "Perch"
        case .lookAround: "Look"
        case .peckAndForage: "Peck"
        case .preenAndFluff: "Preen"
        case .hop: "Hop"
        case .fly: "Fly"
        }
    }
}
