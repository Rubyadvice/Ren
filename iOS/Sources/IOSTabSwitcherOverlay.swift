import SwiftUI

struct IOSTabSwitcherOverlay: View {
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
                Color.black.opacity(reduceTransparency ? 0.32 : 0.18)
                    .ignoresSafeArea()

                surface {
                    VStack(spacing: 12) {
                        ScrollViewReader { scroll in
                            ScrollView(.horizontal) {
                                HStack(spacing: 10) {
                                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                                        IOSTabPreviewCard(tab: tab, isSelected: index == safeIndex, compact: true)
                                            .id(tab.id)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                            }
                            .scrollIndicators(.hidden)
                            .fixedSize(horizontal: tabs.count <= 2, vertical: true)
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
                            .padding(.horizontal, 18)
                        }
                    }
                    .padding(.vertical, 14)
                    .frame(maxWidth: max(220, viewport.size.width - 32))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(selectedTab.map { "Tab switcher, \($0.displayTitle)" } ?? "Tab switcher")
    }

    @ViewBuilder
    private func surface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content()
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 24))
                .overlay {
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(.primary.opacity(contrast == .increased ? 0.78 : 0.24))
                }
                .shadow(color: .black.opacity(0.28), radius: 22, y: 10)
        } else {
            content()
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
        }
    }
}

struct IOSTabGridSheet: View {
    let session: BrowserSession
    let onSelect: (BrowserTab) -> Void
    let onClose: (BrowserTab) -> Void
    let onNewTab: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var gridHeight: CGFloat = 0
    @State private var closeHapticTick = 0

    private let columns = [GridItem(.adaptive(minimum: 152), spacing: 14)]

    private var estimatedHeight: CGFloat {
        let rows = max(1, (session.tabs.count + 1) / 2)
        return CGFloat(rows) * 168 + 86
    }

    private var sheetDetent: PresentationDetent {
        let fitted = gridHeight > 0 ? gridHeight + 64 : estimatedHeight
        return fitted > 680 ? .large : .height(max(220, fitted))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(session.tabs) { tab in
                        SwipableTabGridCard(
                            tab: tab,
                            isActive: tab === session.active,
                            onSelect: {
                                onSelect(tab)
                                dismiss()
                            },
                            onClose: {
                                closeHapticTick += 1
                                onClose(tab)
                            }
                        )
                    }
                }
                .padding(16)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    if height > 0 { gridHeight = height }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .sensoryFeedback(.impact(weight: .light), trigger: closeHapticTick)
            .navigationTitle("\(session.tabs.count) \(session.tabs.count == 1 ? "Tab" : "Tabs")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("New Tab", systemImage: "plus") {
                        onNewTab()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([sheetDetent])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
    }
}

private struct SwipableTabGridCard: View {
    let tab: BrowserTab
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var dragOffsetY: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dismissProgress: CGFloat {
        min(1, max(0, -dragOffsetY / 80))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onSelect) {
                IOSTabPreviewCard(tab: tab, isSelected: isActive, compact: false)
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 26, height: 26)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(10)
            .accessibilityLabel("Close \(tab.displayTitle)")
        }
        .offset(y: dragOffsetY)
        .scaleEffect(1 - dismissProgress * 0.06)
        .opacity(1 - dismissProgress * 0.45)
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { value in
                    let dy = value.translation.height
                    let dx = value.translation.width
                    guard dy < -10 && abs(dy) > abs(dx) * 1.35 else { return }
                    dragOffsetY = max(-140, dy)
                }
                .onEnded { value in
                    let dy = value.translation.height
                    let predicted = value.predictedEndTranslation.height
                    if dragOffsetY < -10 && (dy < -52 || predicted < -110) {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            dragOffsetY = -160
                        }
                        onClose()
                    } else if dragOffsetY != 0 {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.14)) {
                            dragOffsetY = 0
                        }
                    }
                }
        )
    }
}

private struct IOSTabPreviewCard: View {
    let tab: BrowserTab
    let isSelected: Bool
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 7) {
            preview
                .frame(width: compact ? 132 : nil, height: compact ? 84 : 112)
                .frame(maxWidth: compact ? 132 : .infinity)
                .clipShape(.rect(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(
                            isSelected ? Color.accentColor : .primary.opacity(contrast == .increased ? 0.35 : 0.14),
                            lineWidth: isSelected ? 2.5 : 1
                        )
                }

            VStack(spacing: 2) {
                Text(tab.displayTitle)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                if !compact {
                    Text(tab.page.url?.host() ?? "Start Page")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: compact ? 128 : .infinity)
        }
        .padding(7)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .fill(isSelected ? Color.accentColor.opacity(contrast == .increased ? 0.24 : 0.14) : Color(uiColor: .secondarySystemBackground).opacity(compact ? 0 : 0.7))
        }
        .scaleEffect(compact && isSelected && !reduceMotion ? 1.04 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.85), value: isSelected)
    }

    @ViewBuilder
    private var preview: some View {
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
                        .foregroundStyle(.white.opacity(0.78))
                }
            }
        } else if let thumbnail = tab.thumbnail {
            Image(platformImage: thumbnail)
                .resizable()
                .scaledToFill()
                .background(Color(uiColor: .systemBackground))
        } else {
            ZStack {
                Color(uiColor: .tertiarySystemBackground)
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
}
