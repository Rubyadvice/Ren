import AppKit
import SwiftUI

struct TabSwitcherOverlay: View {
    let slots: [TabSlot]
    let selectedIndex: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var safeIndex: Int {
        guard !slots.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), slots.count - 1)
    }

    var body: some View {
        let selectedSlot = slots.indices.contains(safeIndex) ? slots[safeIndex] : nil
        let selectedTitle = selectedSlot?.displayTitle ?? "Tab"
        let cardWidth: CGFloat = 166
        let gap: CGFloat = 10
        let padding: CGFloat = 16
        let openTabsWidth = CGFloat(slots.count) * cardWidth + CGFloat(max(0, slots.count - 1)) * gap + 6
        return GeometryReader { viewport in
            let maxWidth = max(cardWidth + padding * 2, viewport.size.width - 72)
            let scrollWidth = min(openTabsWidth, max(0, maxWidth - padding * 2))
            ZStack {
                Color.black.opacity(reduceTransparency ? 0.28 : 0.16)
                    .ignoresSafeArea()

                surface {
                    VStack(spacing: 12) {
                        ScrollViewReader { scroll in
                            ScrollView(.horizontal) {
                                HStack(spacing: gap) {
                                    ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                                        switch slot {
                                        case .single(let tab):
                                            tabCard(tab.displayTitle, isSelected: index == safeIndex, isSplitGroup: false) {
                                                preview(for: tab)
                                            }
                                            .id(slot.id)
                                        case .split(let pair):
                                            tabCard(slot.displayTitle, isSelected: index == safeIndex, isSplitGroup: true) {
                                                splitPreview(for: pair)
                                            }
                                            .id(slot.id)
                                        }
                                    }
                                }
                                .padding(.horizontal, 3)
                            }
                            .scrollIndicators(.hidden)
                            .scrollClipDisabled()
                            .padding(.vertical, 6)
                            .frame(width: scrollWidth)
                            .onChange(of: selectedSlot?.id, initial: true) { _, id in
                                guard let id else { return }
                                withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.88)) {
                                    scroll.scrollTo(id, anchor: .center)
                                }
                            }
                            .clipped()
                        }
                        .padding(.horizontal, padding)

                        if let selectedSlot {
                            VStack(spacing: 2) {
                                Text(selectedSlot.displayTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Text(selectedSlot.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 20)
                            .frame(maxWidth: scrollWidth)
                        }
                    }
                    .padding(.vertical, 14)
                    .frame(width: scrollWidth + padding * 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tab switcher, \(selectedTitle)")
    }

    private func splitPreview(for pair: SplitViewPair) -> some View {
        HStack(spacing: 2) {
            preview(for: pair.left)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            preview(for: pair.right)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        .overlay(alignment: .topTrailing) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(5)
        }
    }

    private func tabCard<Preview: View>(_ title: String, isSelected: Bool, isSplitGroup: Bool,
                                       @ViewBuilder preview: () -> Preview) -> some View {
        let cardContent = VStack(spacing: 7) {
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

        return Group {
            if isSplitGroup && !reduceTransparency && contrast != .increased {
                cardContent
                    .glassEffect(
                        .regular.tint(Color.accentColor.opacity(isSelected ? 0.24 : 0.10)),
                        in: .rect(cornerRadius: 15)
                    )
            } else {
                cardContent
                    .background {
                        RoundedRectangle(cornerRadius: 15)
                            .fill(isSelected ? Color.accentColor.opacity(contrast == .increased ? 0.26 : 0.16) : .clear)
                    }
            }
        }
        .scaleEffect(isSelected && !reduceMotion ? 1.03 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.85), value: isSelected)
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
