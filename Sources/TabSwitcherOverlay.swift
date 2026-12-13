import AppKit
import SwiftUI

struct TabSwitcherOverlay: View {
    let tabs: [BrowserTab]
    let selectedIndex: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var safeIndex: Int {
        guard !tabs.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), tabs.count - 1)
    }

    var body: some View {
        let selectedTab = tabs.indices.contains(safeIndex) ? tabs[safeIndex] : nil
        return GeometryReader { viewport in
            ZStack {
                Color.black.opacity(reduceTransparency ? 0.28 : 0.16)
                    .ignoresSafeArea()

                surface {
                    VStack(spacing: 12) {
                        ScrollViewReader { scroll in
                            ScrollView(.horizontal) {
                                HStack(spacing: 10) {
                                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                                        tabCard(tab, isSelected: index == safeIndex)
                                            .id(tab.id)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                            }
                            .scrollIndicators(.hidden)
                            .fixedSize(horizontal: tabs.count <= 4, vertical: true)
                            .onChange(of: selectedTab?.id, initial: true) { _, id in
                                guard let id else { return }
                                withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.88)) {
                                    scroll.scrollTo(id, anchor: .center)
                                }
                            }
                        }

                        if let selectedTab {
                            VStack(spacing: 2) {
                                Text(selectedTab.displayTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Text(selectedTab.page.url?.host() ?? "Start Page")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 20)
                        }
                    }
                    .padding(.vertical, 14)
                    .frame(maxWidth: max(240, viewport.size.width - 72))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(selectedTab.map { "Tab switcher, \($0.displayTitle)" } ?? "Tab switcher")
    }

    private func tabCard(_ tab: BrowserTab, isSelected: Bool) -> some View {
        VStack(spacing: 7) {
            preview(for: tab)
                .frame(width: 152, height: 92)
                .clipShape(.rect(cornerRadius: 11))
                .overlay {
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(
                            isSelected ? Color.accentColor : .primary.opacity(contrast == .increased ? 0.35 : 0.12),
                            lineWidth: isSelected ? 2.5 : 1
                        )
                }

            Text(tab.displayTitle)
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

    @ViewBuilder
    private func preview(for tab: BrowserTab) -> some View {
        if tab.isOnStartPage {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.14, green: 0.16, blue: 0.23), Color(red: 0.09, green: 0.10, blue: 0.16)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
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
                .shadow(color: .black.opacity(0.24), radius: 24, y: 10)
        }
    }
}
