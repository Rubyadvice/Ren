import AppKit
import SwiftUI

// Browser shortcuts should work even when WebKit, rather than a SwiftUI
// control, has focus. Leave other windows and modified shortcuts alone.
struct BrowserShortcutMonitor: NSViewRepresentable {
    let actions: BrowserActions

    func makeNSView(context: Context) -> ShortcutView { ShortcutView() }

    func updateNSView(_ view: ShortcutView, context: Context) {
        view.actions = actions
    }

    final class ShortcutView: NSView {
        var actions: BrowserActions?
        private var monitor: Any?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      performBrowserShortcut(event) else { return event }
                return nil
            }
        }

        private func performBrowserShortcut(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard let actions, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
            let action: (() -> Void)?
            if modifiers == [.command, .shift] {
                switch key {
                case "+": action = actions.zoomIn
                case "e": action = actions.previousTab
                case "g": action = actions.findPrevious
                default: action = nil
                }
            } else if modifiers == .command {
                switch key {
                case "w": action = actions.closeTab
                case "e": action = actions.nextTab
                case "f": action = actions.findInPage
                case "g": action = actions.findNext
                case "h": action = actions.openStartPage
                case "=", "+": action = actions.zoomIn
                case "-": action = actions.zoomOut
                case "0": action = actions.resetZoom
                default: action = nil
                }
            } else {
                return false
            }
            guard let action else { return false }
            action()
            return true
        }
    }
}
