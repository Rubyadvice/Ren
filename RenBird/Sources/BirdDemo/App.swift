import SwiftUI
import RenBird
@main struct BirdDemo: App {
    var body: some Scene {
        WindowGroup { BirdShowcaseView() }
        #if os(macOS)
        .defaultSize(width: 580, height: 760)
        #endif
    }
}
