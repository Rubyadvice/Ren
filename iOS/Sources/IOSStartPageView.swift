import SwiftUI
import UniformTypeIdentifiers

struct IOSStartPageView: View {
    let library: BrowserLibrary
    let openBookmark: (URL) -> Void
    let openSettings: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var draggedBookmarkID: String?

    private let columns = [GridItem(.adaptive(minimum: 152), spacing: 12)]

    private var canvasBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.118, green: 0.118, blue: 0.118) // #1E1E1E (Notes dark)
            : .white                                       // #FFFFFF (Notes light)
    }

    private var tileBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.165, green: 0.165, blue: 0.173)
            : Color(red: 0.945, green: 0.945, blue: 0.955)
    }

    private var tileBorder: Color {
        if contrast == .increased {
            return .primary.opacity(0.45)
        }
        return colorScheme == .dark ? .white.opacity(0.09) : .black.opacity(0.07)
    }

    private var iconTint: Color {
        colorScheme == .dark
            ? Color(red: 0.67, green: 0.82, blue: 1)
            : .accentColor
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Bookmarks")
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)

                    if library.bookmarks.isEmpty {
                        Text("Bookmark pages from the toolbar menu or import bookmarks in Settings.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Open Settings", action: openSettings)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                    } else {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(library.bookmarks) { bookmark in
                                bookmarkTile(bookmark)
                            }
                        }
                    }
                }
                .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: library.bookmarks.map(\.id))
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 36)
                .padding(.bottom, 78)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .bottom)
            }
            .defaultScrollAnchor(.bottom)
            .onDrop(of: [.text], isTargeted: nil) { _ in
                guard draggedBookmarkID != nil else { return false }
                draggedBookmarkID = nil
                library.persistBookmarks()
                return true
            }
        }
        .background {
            canvasBackground
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func bookmarkTile(_ bookmark: Bookmark) -> some View {
        Button {
            openBookmark(bookmark.url)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "globe")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(iconTint)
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
            .padding(.vertical, 11)
            .background(tileBackground, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(tileBorder)
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(draggedBookmarkID == bookmark.id ? 0.35 : 1)
        .scaleEffect(draggedBookmarkID == bookmark.id ? 0.96 : 1)
        .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0), value: draggedBookmarkID == bookmark.id)
        .onDrag {
            draggedBookmarkID = bookmark.id
            return NSItemProvider(object: bookmark.id as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: IOSBookmarkDropDelegate(
                targetID: bookmark.id,
                draggedID: $draggedBookmarkID,
                library: library,
                reduceMotion: reduceMotion
            )
        )
        .contextMenu {
            Button("Remove Bookmark", systemImage: "trash", role: .destructive) {
                library.removeBookmark(bookmark)
            }
        }
    }
}

private struct IOSBookmarkDropDelegate: DropDelegate {
    let targetID: String
    @Binding var draggedID: String?
    let library: BrowserLibrary
    let reduceMotion: Bool

    func dropEntered(info: DropInfo) {
        guard let sourceID = draggedID, sourceID != targetID else { return }
        withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12)) {
            library.moveBookmark(fromID: sourceID, toID: targetID, persist: false)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        library.persistBookmarks()
        return true
    }
}
