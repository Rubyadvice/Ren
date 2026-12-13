import SwiftUI

struct IOSStartPageView: View {
    let library: BrowserLibrary
    let openBookmark: (URL) -> Void
    let openSettings: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private let columns = [GridItem(.adaptive(minimum: 152), spacing: 12)]

    var body: some View {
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
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 36)
            .padding(.bottom, 120)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .environment(\.colorScheme, .dark)
        .background {
            ZStack {
                if reduceTransparency || contrast == .increased {
                    Color(red: 0.10, green: 0.11, blue: 0.16)
                } else {
                    LinearGradient(
                        colors: [
                            Color(red: 0.11, green: 0.13, blue: 0.21),
                            Color(red: 0.06, green: 0.07, blue: 0.12)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .opacity(0.35)
                }
            }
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
            .padding(.vertical, 11)
            .background(Color(red: 0.17, green: 0.19, blue: 0.25), in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.white.opacity(contrast == .increased ? 0.65 : 0.12))
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove Bookmark", systemImage: "trash", role: .destructive) {
                library.removeBookmark(bookmark)
            }
        }
    }
}
