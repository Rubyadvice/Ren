import AppKit
import SwiftUI

struct TabSwitcherOverlay: View {
    let tabs: [BrowserTab]
    let selectedIndex: Int
    let homepageThumbnail: PlatformImage?
    let bookmarks: [Bookmark]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var safeIndex: Int {
        min(max(selectedIndex, 0), tabs.count)
    }

    var body: some View {
        let selectedTab = tabs.indices.contains(safeIndex) ? tabs[safeIndex] : nil
        let selectedTitle = selectedTab?.displayTitle ?? "New Tab"
        let cardWidth: CGFloat = 166
        let gap: CGFloat = 10
        let padding: CGFloat = 16
        let openTabsWidth = CGFloat(tabs.count) * cardWidth + CGFloat(max(0, tabs.count - 1)) * gap + 6
        return GeometryReader { viewport in
            let maxWidth = max(cardWidth + padding * 2, viewport.size.width - 72)
            let scrollWidth = min(openTabsWidth, max(0, maxWidth - padding * 2 - cardWidth - gap))
            ZStack {
                Color.black.opacity(reduceTransparency ? 0.28 : 0.16)
                    .ignoresSafeArea()

                surface {
                    VStack(spacing: 12) {
                        HStack(spacing: gap) {
                            ScrollViewReader { scroll in
                                ScrollView(.horizontal) {
                                    HStack(spacing: gap) {
                                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                                            tabCard(tab.displayTitle, isSelected: index == safeIndex) { preview(for: tab) }
                                                .id(tab.id)
                                        }
                                    }
                                    .padding(.horizontal, 3)
                                }
                                .scrollIndicators(.hidden)
                                .scrollClipDisabled()
                                .padding(.vertical, 6)
                                .frame(width: scrollWidth)
                                .onChange(of: selectedTab?.id ?? tabs.last?.id, initial: true) { _, id in
                                    guard let id else { return }
                                    withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.88)) {
                                        scroll.scrollTo(id, anchor: .center)
                                    }
                                }
                                .clipped()
                            }
                            tabCard("New Tab", isSelected: selectedTab == nil) {
                                newTabPreview
                            }
                        }
                        .padding(.horizontal, padding)

                        VStack(spacing: 2) {
                            Text(selectedTitle)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text(selectedTab == nil ? "Release to open" : selectedTab?.page.url?.host() ?? "Start Page")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 20)
                        .frame(maxWidth: scrollWidth + cardWidth)
                    }
                    .padding(.vertical, 14)
                    .frame(width: scrollWidth + cardWidth + gap + padding * 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tab switcher, \(selectedTitle)")
    }

    private func tabCard<Preview: View>(_ title: String, isSelected: Bool,
                                       @ViewBuilder preview: () -> Preview) -> some View {
        VStack(spacing: 7) {
            preview()
                .frame(width: 152, height: 92)
                .clipShape(.rect(cornerRadius: 11))
                .overlay {
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(
                            isSelected ? Color.accentColor : .primary.opacity(contrast == .increased ? 0.35 : 0.12),
                            lineWidth: isSelected ? 2.5 : 1
                        )
                }

            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: 148)
        }
        .padding(7)
        .background {
            RoundedRectangle(cornerRadius: 15)
                .fill(isSelected ? Color.accentColor.opacity(contrast == .increased ? 0.26 : 0.16) : .clear)
        }
        .scaleEffect(isSelected && !reduceMotion ? 1.03 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.85), value: isSelected)
    }

    private var newTabPreview: some View {
        ZStack {
            if let homepageThumbnail {
                Image(platformImage: homepageThumbnail)
                    .resizable()
                    .scaledToFill()
                    .overlay { Color.black.opacity(0.22) }
            } else {
                startPageGradient
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bookmarks").font(.system(size: 8, weight: .semibold))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                        ForEach(Array(bookmarks.prefix(6))) { bookmark in
                            Label(bookmark.title, systemImage: "globe")
                                .font(.system(size: 5, weight: .medium))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(3)
                                .background(.white.opacity(0.11), in: .rect(cornerRadius: 3))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .foregroundStyle(.white.opacity(0.65))
            }
            if reduceTransparency || contrast == .increased {
                plusMark.background(.black.opacity(0.86), in: Circle())
            } else {
                plusMark.glassEffect(.regular.tint(.black.opacity(0.28)), in: .circle)
            }
        }
    }

    private var plusMark: some View {
        Image(systemName: "plus")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
    }

    private var startPageGradient: some View {
        LinearGradient(
            colors: [Color(red: 0.14, green: 0.16, blue: 0.23), Color(red: 0.09, green: 0.10, blue: 0.16)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    @ViewBuilder
    private func preview(for tab: BrowserTab) -> some View {
        if tab.isOnStartPage {
            ZStack {
                startPageGradient
                VStack(spacing: 5) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color(red: 0.67, green: 0.82, blue: 1))
                    Text("Start Page")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
        } else if let thumbnail = tab.thumbnail {
            Image(platformImage: thumbnail)
                .resizable()
                .scaledToFill()
                .background(Color(nsColor: .windowBackgroundColor))
        } else {
            ZStack {
                Color(nsColor: .controlBackgroundColor).opacity(0.85)
                VStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let host = tab.page.url?.host() {
                        Text(host)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func surface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content()
                .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 24))
                .overlay {
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(.primary.opacity(contrast == .increased ? 0.78 : 0.24))
                }
                .shadow(color: .black.opacity(0.28), radius: 24, y: 10)
        } else {
            content()
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
        }
    }
}
