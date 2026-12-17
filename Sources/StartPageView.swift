import AppKit
import SwiftUI

struct StartPageView: View {
    let library: BrowserLibrary
    var duplicateSplitHost: String?
    let openBookmark: (URL) -> Void
    let openBookmarkInBackground: (URL) -> Void
    var onDuplicateSplit: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    private var sky: SkyEnvironment { SkyEnvironment.shared }

    @State private var showingBookmarksManager = false
    @State private var hoveredHeader: String?
    @State private var hoveredTileID: String?
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var viewportTileFrames: [String: CGRect] = [:]
    @State private var draggingID: String?
    @State private var draggingFolder: String?
    @State private var frozenSlotFrames: [CGRect] = []
    @State private var dragSlotIndex: Int = 0
    @State private var dragLocation: CGPoint = .zero
    @State private var dragGrabOffset: CGSize = .zero

    private let columns = [GridItem(.adaptive(minimum: 124, maximum: 142), spacing: 10)]

    private var canvasBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.118, green: 0.118, blue: 0.118) // #1E1E1E (macOS Notes dark)
            : .white                                       // #FFFFFF (macOS Notes light)
    }

    private var usesSkyBackground: Bool {
        library.weatherSkyBackgroundEnabled
    }

    private var tileBackground: Color {
        if usesSkyBackground {
            // Frosted glass that follows the sky: clear on dark skies, milkier on bright ones.
            return sky.prefersLightContent ? .white.opacity(0.12) : .white.opacity(0.32)
        }
        return colorScheme == .dark
            ? Color(red: 0.165, green: 0.165, blue: 0.173)
            : Color(red: 0.945, green: 0.945, blue: 0.955)
    }

    private var tileBorder: Color {
        if usesSkyBackground {
            if sky.prefersLightContent { return .white.opacity(contrast == .increased ? 0.55 : 0.24) }
            return .black.opacity(contrast == .increased ? 0.45 : 0.12)
        }
        if contrast == .increased {
            return .primary.opacity(0.45)
        }
        return colorScheme == .dark ? .white.opacity(0.09) : .black.opacity(0.07)
    }

    private var iconTint: Color {
        if usesSkyBackground { return sky.prefersLightContent ? .white : .black.opacity(0.78) }
        return colorScheme == .dark
            ? Color(red: 0.67, green: 0.82, blue: 1)
            : .accentColor
    }

    var body: some View {
        let topLevelBookmarks = library.bookmarks(in: nil)
        let folderTree = library.folderTree

        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if let duplicateSplitHost, let onDuplicateSplit {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Split View")
                                .font(.title2.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)

                            LazyVGrid(columns: columns, spacing: 12) {
                                duplicateTile(host: duplicateSplitHost, action: onDuplicateSplit)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        let rootCollapsed = library.collapsedFolders.contains("__root__")
                        sectionHeader("Bookmarks", id: "__root__", isCollapsed: rootCollapsed)

                        if !rootCollapsed {
                            if library.bookmarks.isEmpty {
                                Text("Save a page with ⌘D or import bookmarks in Settings.")
                                    .foregroundStyle(.secondary)
                                SettingsLink {
                                    Text("Open Settings")
                                }
                            } else if !topLevelBookmarks.isEmpty {
                                bookmarkGrid(topLevelBookmarks, folder: nil)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }

                    ForEach(folderTree) { node in
                        folderBranch(node, depth: 0)
                    }
                }
                .coordinateSpace(name: "startPageGrid")
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.10), value: library.bookmarks.map(\.id))
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.10), value: library.bookmarkFolders)
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.08), value: library.collapsedFolders)
                .frame(maxWidth: 780, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 56)
                .padding(.bottom, FloatingToolbarLayout.height + 34)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .bottom)
            }
            .defaultScrollAnchor(.bottom)
            .overlay {
                if library.renBirdEnabled {
                    RenBirdStageOverlay(
                        soundEnabled: library.renBirdSoundEnabled,
                        usesSkyBackground: usesSkyBackground,
                        weatherScene: library.weatherSkyScene,
                        viewportSize: viewport.size,
                        perches: perchTargets(in: viewport.size),
                        draggedTileID: draggingID
                    )
                }
            }
            .coordinateSpace(name: "startPageViewport")
            .onContinuousHover { phase in
                guard library.renBirdEnabled else { return }
                switch phase {
                case .active(let location):
                    let nx = (location.x / max(1, viewport.size.width)) * 2 - 1
                    let ny = (location.y / max(1, viewport.size.height)) * 2 - 1
                    RenBirdEventHub.shared.normalizedGaze = CGPoint(x: nx, y: ny)
                case .ended:
                    RenBirdEventHub.shared.normalizedGaze = nil
                }
            }
        }
        .background {
            if !usesSkyBackground {
                canvasBackground
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topLeading) {
            if usesSkyBackground && sky.hudVisible {
                SkyDebugHUD()
            }
        }
        .environment(\.colorScheme, usesSkyBackground ? (sky.prefersLightContent ? .dark : .light) : colorScheme)
        .sheet(isPresented: $showingBookmarksManager) {
            BookmarksManagerView(library: library)
        }
    }

    private func sectionHeader(_ title: String, id: String, isCollapsed: Bool) -> some View {
        let isHovered = hoveredHeader == id
        return HStack(spacing: 6) {
            Text(title)
                .font(.title2.weight(.semibold))
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
        }
        .shadow(color: usesSkyBackground && sky.prefersLightContent ? .black.opacity(0.24) : .clear, radius: 3, y: 1)
        .contentShape(.rect)
        .onTapGesture {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.08)) {
                library.toggleFolderCollapsed(id)
            }
        }
        .onLongPressGesture(minimumDuration: 0.4) {
            showingBookmarksManager = true
        }
        .contextMenu {
            Button("Manage Bookmarks…") { showingBookmarksManager = true }
        }
        .onHover { inside in
            hoveredHeader = inside ? id : (hoveredHeader == id ? nil : hoveredHeader)
        }
        .help("Click to collapse or expand. Click and hold to manage bookmarks.")
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint("Click to toggle bookmarks, or press and hold to open Bookmarks Manager")
    }

    private func folderBranch(_ node: BookmarkFolderNode, depth: Int) -> AnyView {
        let isCollapsed = library.collapsedFolders.contains(node.fullPath)
        return AnyView(
            VStack(alignment: .leading, spacing: depth == 0 ? 16 : 12) {
                folderHeader(node, depth: depth, isCollapsed: isCollapsed)
                if !isCollapsed {
                    VStack(alignment: .leading, spacing: 16) {
                        if !node.bookmarks.isEmpty {
                            bookmarkGrid(node.bookmarks, folder: node.fullPath)
                        }
                        if !node.children.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(node.children) { child in
                                    folderBranch(child, depth: depth + 1)
                                }
                            }
                            .padding(.leading, 18)
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(.primary.opacity(colorScheme == .dark ? 0.12 : 0.10))
                                    .frame(width: 1.5)
                                    .padding(.leading, 4)
                                    .padding(.vertical, 2)
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        )
    }

    private func folderHeader(_ node: BookmarkFolderNode, depth: Int, isCollapsed: Bool) -> some View {
        let isHovered = hoveredHeader == node.fullPath
        let headingFont: Font = switch depth {
        case 0: .title2.weight(.semibold)
        case 1: .title3.weight(.semibold)
        default: .headline.weight(.semibold)
        }
        return Button {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.08)) {
                library.toggleFolderCollapsed(node.fullPath)
            }
        } label: {
            HStack(spacing: 6) {
                Text(node.name)
                    .font(headingFont)
                Image(systemName: "chevron.right")
                    .font(.system(size: depth == 0 ? 13 : 11, weight: .semibold))
                    .foregroundStyle(isHovered ? .primary : .tertiary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredHeader = inside ? node.fullPath : (hoveredHeader == node.fullPath ? nil : hoveredHeader)
        }
        .help(isCollapsed ? "Expand \(node.name)" : "Collapse \(node.name)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint(isCollapsed ? "Expands folder bookmarks" : "Collapses folder bookmarks")
    }

    private func bookmarkGrid(_ items: [Bookmark], folder: String?) -> some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(items) { bookmark in
                bookmarkTile(bookmark, inFolder: folder, siblings: items)
            }
        }
    }

    private func dragOffset(for bookmarkID: String) -> CGSize {
        guard draggingID == bookmarkID, frozenSlotFrames.indices.contains(dragSlotIndex) else { return .zero }
        let slotFrame = frozenSlotFrames[dragSlotIndex]
        let desiredCenterX = dragLocation.x - dragGrabOffset.width
        let desiredCenterY = dragLocation.y - dragGrabOffset.height
        return CGSize(width: desiredCenterX - slotFrame.midX, height: desiredCenterY - slotFrame.midY)
    }

    private func bookmarkTile(_ bookmark: Bookmark, inFolder folder: String?, siblings: [Bookmark]) -> some View {
        let isDragging = draggingID == bookmark.id
        let isHovered = hoveredTileID == bookmark.id && draggingID == nil
        let offset = dragOffset(for: bookmark.id)

        let useCategoryIcons = library.categoryBookmarkIconsEnabled
        let category: BookmarkCategory? = useCategoryIcons
            ? BookmarkCategory.classify(url: bookmark.url, title: bookmark.title, folder: folder ?? bookmark.folder)
            : nil

        let tileContent = HStack(spacing: useCategoryIcons ? 8 : 7) {
            if let category {
                CategoryBookmarkBadge(url: bookmark.url, category: category, diameter: 26)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(iconTint)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(bookmark.title)
                    .font(.system(size: 13, weight: usesSkyBackground || useCategoryIcons ? .semibold : .medium))
                    .lineLimit(1)

                if isHovered {
                    Text(bookmark.url.host() ?? bookmark.url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(Color.primary.opacity(usesSkyBackground ? 0.78 : 0.60))
                        .lineLimit(1)
                        .transition(.opacity.combined(with: .offset(y: 4)))
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.08), value: isHovered)
        .padding(.horizontal, 10)
        .frame(
            maxWidth: .infinity,
            minHeight: 48,
            maxHeight: 48,
            alignment: useCategoryIcons ? .leading : .center
        )

        return tileSurface(tileContent, cornerRadius: useCategoryIcons ? 13 : 12, isDragging: isDragging, category: category)
        .contentShape(.rect)
        .onHover { inside in
            hoveredTileID = inside ? bookmark.id : (hoveredTileID == bookmark.id ? nil : hoveredTileID)
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("startPageGrid")) }) { frame in
            guard !frame.isEmpty, draggingID == nil else { return }
            tileFrames[bookmark.id] = frame
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("startPageViewport")) }) { frame in
            guard !frame.isEmpty, draggingID == nil else { return }
            viewportTileFrames[bookmark.id] = frame
        }
        .scaleEffect(isDragging && !reduceMotion ? 1.04 : 1)
        .shadow(color: isDragging ? .black.opacity(0.24) : .clear, radius: isDragging ? 14 : 0, y: isDragging ? 6 : 0)
        .offset(offset)
        .transaction { tx in
            if isDragging { tx.animation = nil }
        }
        .zIndex(isDragging ? 100 : 0)
        .onTapGesture {
            guard draggingID == nil else { return }
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                openBookmarkInBackground(bookmark.url)
            } else {
                openBookmark(bookmark.url)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("startPageGrid"))
                .onChanged { value in
                    if draggingID == nil {
                        let liveSiblings = library.bookmarks(in: folder)
                        let frames = liveSiblings.compactMap { tileFrames[$0.id] }
                        guard frames.count == liveSiblings.count,
                              let startIdx = liveSiblings.firstIndex(where: { $0.id == bookmark.id }) else { return }
                        frozenSlotFrames = frames
                        dragSlotIndex = startIdx
                        draggingID = bookmark.id
                        draggingFolder = folder
                        hoveredTileID = nil
                        let startFrame = frames[startIdx]
                        dragGrabOffset = CGSize(
                            width: value.startLocation.x - startFrame.midX,
                            height: value.startLocation.y - startFrame.midY
                        )
                    }
                    guard draggingID == bookmark.id else { return }
                    dragLocation = value.location
                    if library.renBirdEnabled {
                        RenBirdEventHub.shared.normalizedGaze = CGPoint(
                            x: max(-1, min(1, (value.location.x / 390) - 1)),
                            y: max(-1, min(1, (value.location.y / 300) - 1))
                        )
                    }
                    let probePoint = CGPoint(
                        x: value.location.x - dragGrabOffset.width,
                        y: value.location.y - dragGrabOffset.height
                    )
                    if let targetIdx = frozenSlotFrames.indices.first(where: { idx in
                        idx != dragSlotIndex && frozenSlotFrames[idx].insetBy(dx: 12, dy: 6).contains(probePoint)
                    }) {
                        let liveSiblings = library.bookmarks(in: folder)
                        guard liveSiblings.indices.contains(targetIdx) else { return }
                        let targetID = liveSiblings[targetIdx].id
                        dragSlotIndex = targetIdx
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.08)) {
                            library.moveBookmark(fromID: bookmark.id, toID: targetID, persist: false)
                        }
                    }
                }
                .onEnded { _ in
                    guard draggingID == bookmark.id else { return }
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.08)) {
                        draggingID = nil
                        draggingFolder = nil
                        frozenSlotFrames = []
                    }
                    library.persistBookmarks()
                }
        )
        .help(bookmark.url.absoluteString)
        .contextMenu {
            Button("Manage Bookmarks…") { showingBookmarksManager = true }
            Divider()
            Button("Remove Bookmark", role: .destructive) { library.removeBookmark(bookmark) }
        }
    }

    private func perchTargets(in size: CGSize) -> [RenBirdPerchTarget] {
        guard size.width > 120, size.height > 120 else { return [] }
        // Floating toolbar sits 16pt above the bottom with height 44pt -> top rim is at height - 60.
        let toolbarTopY = size.height - 16 - FloatingToolbarLayout.height
        let midX = size.width / 2
        var targets: [RenBirdPerchTarget] = [
            RenBirdPerchTarget(id: "toolbar:center", point: CGPoint(x: midX, y: toolbarTopY)),
            RenBirdPerchTarget(id: "toolbar:left", point: CGPoint(x: max(80, midX - 74), y: toolbarTopY)),
            RenBirdPerchTarget(id: "toolbar:right", point: CGPoint(x: min(size.width - 80, midX + 74), y: toolbarTopY)),
        ]
        // Add visible bookmark tile top rims as additional UI perches.
        let visibleTiles = viewportTileFrames
            .filter { _, frame in
                frame.minY >= 86 && frame.minY <= toolbarTopY - 36 &&
                frame.midX >= 60 && frame.midX <= size.width - 60
            }
            .sorted { $0.key < $1.key }
        for (id, frame) in visibleTiles.prefix(12) {
            targets.append(RenBirdPerchTarget(id: "tile:\(id)", point: CGPoint(x: frame.midX, y: frame.minY)))
        }
        return targets
    }

    @ViewBuilder
    private func tileSurface<Content: View>(
        _ content: Content,
        cornerRadius: CGFloat,
        isDragging: Bool,
        category: BookmarkCategory? = nil
    ) -> some View {
        if usesSkyBackground {
            if reduceTransparency || contrast == .increased {
                content
                    .background(.regularMaterial, in: .rect(cornerRadius: cornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(
                                isDragging
                                    ? Color.accentColor.opacity(0.75)
                                    : (category?.canvasTileBorder(colorScheme: colorScheme, increasedContrast: contrast == .increased) ?? tileBorder),
                                lineWidth: isDragging ? 1.5 : 1
                            )
                            .allowsHitTesting(false)
                    }
            } else {
                let glass: Glass = if let category {
                    .regular.tint(category.glassTint(prefersLightContent: sky.prefersLightContent)).interactive()
                } else {
                    .regular.interactive()
                }
                content
                    .glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
                    .overlay {
                        if isDragging {
                            RoundedRectangle(cornerRadius: cornerRadius)
                                .strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1.5)
                                .allowsHitTesting(false)
                        }
                    }
            }
        } else if let category {
            if reduceTransparency || contrast == .increased {
                content
                    .background(category.canvasTileFill(colorScheme: colorScheme), in: .rect(cornerRadius: cornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(
                                isDragging
                                    ? Color.accentColor.opacity(0.65)
                                    : category.canvasTileBorder(colorScheme: colorScheme, increasedContrast: contrast == .increased),
                                lineWidth: isDragging ? 1.5 : 1
                            )
                            .allowsHitTesting(false)
                    }
            } else {
                content
                    .glassEffect(
                        .regular.tint(category.canvasTileFill(colorScheme: colorScheme)).interactive(),
                        in: .rect(cornerRadius: cornerRadius)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(
                                isDragging
                                    ? Color.accentColor.opacity(0.65)
                                    : category.canvasTileBorder(colorScheme: colorScheme, increasedContrast: false),
                                lineWidth: isDragging ? 1.5 : 0.75
                            )
                            .allowsHitTesting(false)
                    }
            }
        } else {
            content
                .background(tileBackground, in: .rect(cornerRadius: cornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(isDragging ? Color.accentColor.opacity(0.65) : tileBorder, lineWidth: isDragging ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
        }
    }

    private func duplicateTile(host: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(iconTint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Duplicate")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(host)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(tileBackground, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(tileBorder)
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Open a copy of \(host) in this split")
    }
}
