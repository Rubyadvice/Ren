import SwiftUI

@main
struct RenIOSApp: App {
    @State private var library = BrowserLibrary()

    var body: some Scene {
        WindowGroup {
            IOSBrowserView(library: library)
                .preferredColorScheme(library.appearance.colorScheme)
        }
    }
}
