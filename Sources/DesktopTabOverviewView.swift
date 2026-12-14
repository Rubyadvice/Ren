import AppKit
import SwiftUI

struct DesktopTabOverviewView: View {
    let slots: [TabSlot]
    let activeTab: BrowserTab
    let toolbarCenter: CGPoint
    let viewportSize: CGSize
    let onSelectSlot: (TabSlot) -> Void
    let onCloseSlot: (TabSlot) -> Void
    let onNewTab: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredSlotID: TabSlot.ID?

    private let cardWidth: CGFloat = 192
    private let cardPreviewHeight: CGFloat = 114
    private let cardTextHeight: CGFloat = 34
    private let gridSpacing: CGFloat = 12
    private let panelPadding: CGFloat = 16
    private let headerHeight: CGFloat = 28

    var body: some View {
        let sideMargin: CGFloat = 24
        let toolbarTop = toolbarCenter.y - FloatingToolbarLayout.height / 2
        let toolbarBottom = toolbarCenter.y + FloatingToolbarLayout.height / 2
        let gapToToolbar: CGFloat = 12
        let spaceAbove = max(0, toolbarTop - gapToToolbar - 20)
        let spaceBelow = max(0, viewportSize.height - toolbarBottom - gapToToolbar - 20)
        let opensUpward = spaceAbove >= 210 || spaceAbove >= spaceBelow
        let availableVertical = opensUpward ? spaceAbove : spaceBelow

        let maxPanelWidth = max(cardWidth + panelPadding * 2, min(860, viewportSize.width - sideMargin * 2))
        let maxColumns = max(1, Int((maxPanelWidth - panelPadding * 2 + gridSpacing) / (cardWidth + gridSpacing)))
        let columnCount = max(1, min(slots.count, maxColumns))
        let panelWidth = CGFloat(columnCount) * cardWidth
            + CGFloat(max(0, columnCount - 1)) * gridSpacing
            + panelPadding * 2

        let rowCount = max(1, Int(ceil(Double(slots.count) / Double(columnCount))))
        let cardTotalHeight = cardPreviewHeight + cardTextHeight + 16
        let gridHeight = CGFloat(rowCount) * cardTotalHeight + CGFloat(max(0, rowCount - 1)) * gridSpacing
        let idealPanelHeight = panelPadding * 2 + headerHeight + 12 + gridHeight
        let maxPanelHeight = min(viewportSize.height * 0.66, max(200, availableVertical))
        let panelHeight = min(idealPanelHeight, maxPanelHeight)
        let needsScroll = idealPanelHeight > maxPanelHeight + 1

        let clampedX = min(
            max(toolbarCenter.x, sideMargin + panelWidth / 2),
            max(sideMargin + panelWidth / 2, viewportSize.width - sideMargin - panelWidth / 2)
        )
        let centerY: CGFloat = opensUpward
            ? toolbarTop - gapToToolbar - panelHeight / 2
            : toolbarBottom + gapToToolbar + panelHeight / 2

        let gridColumns = Array(repeating: GridItem(.fixed(cardWidth), spacing: gridSpacing), count: columnCount)

        ZStack {
            // Subtle click-outside scrim that leaves the floating toolbar interactive.
            Color.black.opacity(reduceTransparency ? 0.22 : 0.10)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { onDismiss() }

            surface {
                VStack(alignment: .leading, spacing: 12) {
                    header

                    if needsScroll {
                        ScrollView(.vertical) {
                            cardsGrid(columns: gridColumns)
                                .padding(.vertical, 2)
                        }
                        .scrollIndicators(.automatic)
                    } else {
                        cardsGrid(columns: gridColumns)
                    }
                }
                .padding(panelPadding)
                .frame(width: panelWidth, height: panelHeight, alignment: .topLeading)
            }
            .position(x: clampedX, y: centerY)
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .scale(scale: 0.92, anchor: opensUpward ? .bottom : .top)
                            .combined(with: .opacity)
                            .combined(with: .offset(y: opensUpward ? 16 : -16)),
                        removal: .scale(scale: 0.95, anchor: opensUpward ? .bottom : .top)
                            .combined(with: .opacity)
                            .combined(with: .offset(y: opensUpward ? 10 : -10))
                    )
            )
        }
        .onExitCommand(perform: onDismiss)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tab View, \(slots.count) \(slots.count == 1 ? "tab" : "tabs")")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(slots.count == 1 ? "1 Tab" : "\(slots.count) Tabs")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: onNewTab) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("New Tab")
            .accessibilityLabel("New Tab")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Close Tab View")
            .accessibilityLabel("Close Tab View")
        }
        .frame(height: headerHeight)
    }

    private func cardsGrid(columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: gridSpacing) {
            ForEach(slots) { slot in
                slotCard(slot)
            }
        }
    }

    private func slotCard(_ slot: TabSlot) -> some View {
        let isActive = slot.contains(activeTab)
        let isHovered = hoveredSlotID == slot.id
        let isSplit: Bool = if case .split = slot { true } else { false }

        let cardBody = VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topTrailing) {
                Group {
                    switch slot {
                    case .single(let tab):
                        preview(for: tab)
                    case .split(let pair):
                        splitPreview(for: pair)
                    }
                }
                .frame(width: cardWidth - 14, height: cardPreviewHeight)
                .clipShape(.rect(cornerRadius: 11))
                .overlay {
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(
                            isActive ? Color.accentColor : .primary.opacity(contrast == .increased ? 0.35 : 0.12),
                            lineWidth: isActive ? 2 : 1
                        )
                        .allowsHitTesting(false)
                }

                if isHovered || isActive {
                    Button {
                        onCloseSlot(slot)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(.black.opacity(0.62), in: Circle())
                            .overlay {
                                Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .help("Close \(slot.displayTitle)")
                    .accessibilityLabel("Close \(slot.displayTitle)")
                    .transition(.opacity)
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(slot.displayTitle)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(Color.primary.opacity(isActive ? 1 : 0.9))
                    .lineLimit(1)
                Text(slot.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: cardTextHeight, alignment: .topLeading)
        }
        .padding(7)
        .frame(width: cardWidth)
        .contentShape(.rect(cornerRadius: 15))
        .onTapGesture { onSelectSlot(slot) }

        return Group {
            if isSplit && !reduceTransparency && contrast != .increased {
                cardBody
                    .glassEffect(
                        .regular.tint(Color.accentColor.opacity(isActive ? 0.22 : 0.08)).interactive(),
                        in: .rect(cornerRadius: 15)
                    )
            } else {
                cardBody
                    .background {
                        RoundedRectangle(cornerRadius: 15)
                            .fill(
                                isActive
                                    ? Color.accentColor.opacity(contrast == .increased ? 0.24 : 0.14)
                                    : (isHovered ? .primary.opacity(0.07) : .primary.opacity(0.03))
                            )
                    }
            }
        }
        .scaleEffect(isHovered && !reduceMotion ? 1.02 : 1)
        .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.08), value: isHovered)
        .onHover { inside in
            hoveredSlotID = inside ? slot.id : (hoveredSlotID == slot.id ? nil : hoveredSlotID)
        }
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
        .overlay(alignment: .bottomLeading) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(.black.opacity(0.58), in: Capsule())
                .padding(5)
        }
    }

    private var startPageBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.118, green: 0.118, blue: 0.118)
            : .white
    }

    @ViewBuilder
    private func preview(for tab: BrowserTab) -> some View {
        if tab.isOnStartPage {
            ZStack {
                startPageBackground
                VStack(spacing: 5) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(colorScheme == .dark ? Color(red: 0.67, green: 0.82, blue: 1) : .accentColor)
                    Text("Start Page")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        } else if let thumbnail = tab.thumbnail {
            Image(platformImage: thumbnail)
                .resizable()
                .scaledToFill()
                .background(Color(nsColor: .windowBackgroundColor))
        } else {
            ZStack {
                Color(nsColor: .controlBackgroundColor).opacity(0.9)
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
                .shadow(color: .black.opacity(0.22), radius: 26, y: 12)
        }
    }
}
