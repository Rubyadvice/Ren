import AppKit
import SwiftUI

struct StartPageView: View {
    let library: BrowserLibrary
    let openBookmark: (URL) -> Void
    let openBookmarkInBackground: (URL) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private let columns = [GridItem(.adaptive(minimum: 176), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Bookmarks")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                if library.bookmarks.isEmpty {
                    Text("Save a page with ⌘D or import bookmarks in Settings.")
                        .foregroundStyle(.secondary)
                    SettingsLink {
                        Text("Open Settings")
                    }
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(library.bookmarks) { bookmark in
                            bookmarkTile(bookmark)
                        }
                    }
                }
            }
            .frame(maxWidth: 780, alignment: .leading)
            .padding(.horizontal, 36)
            .padding(.top, 104)
            .padding(.bottom, 76)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .environment(\.colorScheme, .dark)
        .background {
            ZStack {
                if reduceTransparency || contrast == .increased {
                    Color(red: 0.12, green: 0.13, blue: 0.18)
                } else {
                    DesktopMaterial()
                    Color(red: 0.08, green: 0.09, blue: 0.15).opacity(0.12)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func bookmarkTile(_ bookmark: Bookmark) -> some View {
        Button {
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                openBookmarkInBackground(bookmark.url)
            } else {
                openBookmark(bookmark.url)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "globe")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(red: 0.67, green: 0.82, blue: 1))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(bookmark.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(bookmark.url.host() ?? bookmark.url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(red: 0.17, green: 0.19, blue: 0.25), in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.white.opacity(contrast == .increased ? 0.65 : 0.10))
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(bookmark.url.absoluteString)
        .contextMenu {
            Button("Remove Bookmark", role: .destructive) { library.removeBookmark(bookmark) }
        }
    }
}

private struct DesktopMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> BackdropView { BackdropView() }

    func updateNSView(_ view: BackdropView, context: Context) {}

    final class BackdropView: NSView {
        @MainActor
        private final class WindowState {
            let originalBackground: NSColor
            let originalOpacity: Bool
            var count = 0

            init(window: NSWindow) {
                originalBackground = window.backgroundColor ?? .windowBackgroundColor
                originalOpacity = window.isOpaque
            }
        }

        private static let states = NSMapTable<NSWindow, WindowState>.weakToStrongObjects()

        private let effectView = NSVisualEffectView()
        private weak var trackedWindow: NSWindow?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            effectView.material = .underWindowBackground
            effectView.blendingMode = .behindWindow
            effectView.state = .active
            effectView.appearance = NSAppearance(named: .darkAqua)
            effectView.autoresizingMask = [.width, .height]
            effectView.frame = bounds
            addSubview(effectView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== trackedWindow {
                detach(from: trackedWindow)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window !== trackedWindow else { return }
            trackedWindow = window
            let state = Self.states.object(forKey: window) ?? {
                let created = WindowState(window: window)
                Self.states.setObject(created, forKey: window)
                return created
            }()
            if state.count == 0 {
                window.backgroundColor = .clear
                window.isOpaque = false
            }
            state.count += 1
        }

        private func detach(from window: NSWindow?) {
            guard let window else { return }
            trackedWindow = nil
            guard let state = Self.states.object(forKey: window) else { return }
            state.count -= 1
            if state.count <= 0 {
                window.backgroundColor = state.originalBackground
                window.isOpaque = state.originalOpacity
                Self.states.removeObject(forKey: window)
            }
        }
    }
}
