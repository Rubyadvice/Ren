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
                        let isActive = tab === session.active
                        ZStack(alignment: .topTrailing) {
                            Button {
                                onSelect(tab)
                                dismiss()
                            } label: {
                                IOSTabPreviewCard(tab: tab, isSelected: isActive, compact: false)
                            }
                            .buttonStyle(.plain)

                            Button {
                                onClose(tab)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 26, height: 26)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .padding(10)
                            .accessibilityLabel("Close \(tab.displayTitle)")
                        }
                    }
                }
                .padding(16)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    if height > 0 { gridHeight = height }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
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
