import AppKit
import SwiftUI

@main
struct RenApp: App {
    @State private var library = BrowserLibrary()
    @State private var emptyWindowSwipeMonitor = AppEmptyWindowSwipeMonitor()
    @FocusedValue(\.browserActions) private var actions
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("Ren", id: "browser") {
            BrowserView(library: library)
                .preferredColorScheme(library.appearance.colorScheme)
                .onAppear {
                    NSApp?.appearance = library.appearance.nsAppearance
                    emptyWindowSwipeMonitor.configure(
                        settings: { library.tabSwipe },
                        onOpenNewWindow: {
                            openWindow(id: "browser")
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    )
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 760)
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Tab") {
                    if let actions {
                        actions.newTab()
                    } else {
                        openWindow(id: "browser")
                    }
                }
                .keyboardShortcut("t")
                Button("New NightVision Window") {
                    openWindow(id: "nightvision")
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button(actions == nil ? "Close Window" : "Close Tab") {
                    if let actions {
                        actions.closeTab()
                    } else {
                        NSApp.keyWindow?.performClose(nil)
                    }
                }
                .keyboardShortcut("w")
                .disabled(NSApp.keyWindow == nil && actions == nil)
                if actions != nil {
                    Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                }
            }
            CommandGroup(after: .toolbar) {
                Button("Toggle Browser Controls") { actions?.toggleControls() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(actions == nil)
                Button("Expand or Collapse Toolbar") { actions?.toggleToolbarExpansion?() }
                    .disabled(actions?.toggleToolbarExpansion == nil)
                Button("Center Floating Toolbar") { actions?.recenterToolbar() }
                    .disabled(actions == nil)
                Divider()
                Button("Zoom In") { actions?.zoomIn?() }
                    .keyboardShortcut("+")
                    .disabled(actions?.zoomIn == nil)
                Button("Zoom Out") { actions?.zoomOut?() }
                    .keyboardShortcut("-")
                    .disabled(actions?.zoomOut == nil)
                Button("Actual Size") { actions?.resetZoom?() }
                    .keyboardShortcut("0")
                    .disabled(actions?.resetZoom == nil)
            }
            CommandMenu("Navigate") {
                Button("Focus Address Bar") { actions?.focusAddress() }
                    .keyboardShortcut("l")
                    .disabled(actions == nil)
                Button("Reload or Stop") { actions?.reload() }
                    .keyboardShortcut("r")
                    .disabled(actions == nil)
                Button("Find…") { actions?.findInPage?() }
                    .keyboardShortcut("f")
                    .disabled(actions?.findInPage == nil)
                Button("Toggle Reader") { actions?.toggleReaderMode?() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(actions?.toggleReaderMode == nil)
                Button("Open Start Page") { actions?.openStartPage() }
                    .keyboardShortcut("h")
                    .disabled(actions == nil)
                Divider()
                Button("Next Tab") { actions?.nextTab?() }
                    .keyboardShortcut("e")
                    .disabled(actions?.nextTab == nil)
                Button("Previous Tab") { actions?.previousTab?() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(actions?.previousTab == nil)
            }
            CommandMenu("Bookmarks") {
                Button("Bookmark This Page") { actions?.bookmarkPage?() }
                    .keyboardShortcut("d")
                    .disabled(actions?.bookmarkPage == nil)
            }
        }
        WindowGroup("Ren", id: "detached-browser", for: UUID.self) { $token in
            BrowserView(library: library, detachedToken: token)
                .preferredColorScheme(library.appearance.colorScheme)
                .onAppear { NSApp?.appearance = library.appearance.nsAppearance }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 760)
        WindowGroup("NightVision", id: "nightvision") {
            NightVisionView(library: library)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
        .restorationBehavior(.disabled)
        Settings {
            BrowserSettingsView(library: library)
                .preferredColorScheme(library.appearance.colorScheme)
        }
    }
}
