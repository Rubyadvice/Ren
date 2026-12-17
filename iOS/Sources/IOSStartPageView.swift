import SwiftUI

struct IOSStartPageView: View {
    let library: BrowserLibrary
    let openBookmark: (URL) -> Void
    let openSettings: () -> Void
    var showBackground: Bool = true
    var bookmarksOpacity: Double = 1.0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    private var sky: SkyEnvironment { SkyEnvironment.shared }

    @State private var showingBookmarksManager = false
    @State private var managerHapticTick = 0
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var viewportTileFrames: [String: CGRect] = [:]
    @State private var draggingID: String?
    @State private var frozenSlotFrames: [CGRect] = []
    @State private var dragSlotIndex: Int = 0
    @State private var dragLocation: CGPoint = .zero
    @State private var dragGrabOffset: CGSize = .zero

    private let columns = [GridItem(.adaptive(minimum: 112, maximum: 136), spacing: 10)]

    private var canvasBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.118, green: 0.118, blue: 0.118) // #1E1E1E (Notes dark)
            : .white                                       // #FFFFFF (Notes light)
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
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 16) {
                        let rootCollapsed = library.collapsedFolders.contains("__root__")
                        sectionHeader("Bookmarks", isCollapsed: rootCollapsed)

                        if !rootCollapsed {
                            if library.bookmarks.isEmpty {
                                Text("Bookmark pages from the toolbar menu or import bookmarks in Settings.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Button("Open Settings", action: openSettings)
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.regular)
                            } else if !topLevelBookmarks.isEmpty {
                                bookmarkGrid(topLevelBookmarks)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }

                    ForEach(folderTree) { node in
                        folderBranch(node, depth: 0)
                    }
                }
                .coordinateSpace(name: "iosStartPageGrid")
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.10), value: library.bookmarks.map(\.id))
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.10), value: library.bookmarkFolders)
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.08), value: library.collapsedFolders)
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 36)
                .padding(.bottom, 84)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .bottom)
            }
            .scrollDisabled(draggingID != nil)
            .defaultScrollAnchor(.bottom)
            .opacity(bookmarksOpacity)
            .overlay {
                if library.renBirdEnabled && bookmarksOpacity > 0.01 {
                    RenBirdStageOverlay(
                        soundEnabled: library.renBirdSoundEnabled,
                        usesSkyBackground: usesSkyBackground,
                        weatherScene: library.weatherSkyScene,
                        viewportSize: viewport.size,
                        perches: perchTargets(in: viewport.size),
                        draggedTileID: draggingID
                    )
                    .opacity(bookmarksOpacity)
                }
            }
            .coordinateSpace(name: "iosStartPageViewport")
        }
        .background {
            if showBackground {
                if usesSkyBackground {
                    SkyBackgroundView(scene: library.weatherSkyScene)
                } else {
                    canvasBackground
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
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
                .preferredColorScheme(library.appearance.colorScheme)
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: managerHapticTick)
        .sensoryFeedback(.selection, trigger: dragSlotIndex)
    }

    private func sectionHeader(_ title: String, isCollapsed: Bool) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.title2.weight(.semibold))
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
        }
        .shadow(color: usesSkyBackground && sky.prefersLightContent ? .black.opacity(0.24) : .clear, radius: 3, y: 1)
        .contentShape(.rect)
        .onTapGesture {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.08)) {
                library.toggleFolderCollapsed("__root__")
            }
        }
        .onLongPressGesture(minimumDuration: 0.4) {
            managerHapticTick += 1
            showingBookmarksManager = true
        }
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint("Tap to collapse or expand bookmarks, or tap and hold to open Bookmarks Manager")
    }

    private func folderBranch(_ node: BookmarkFolderNode, depth: Int) -> AnyView {
        let isCollapsed = library.collapsedFolders.contains(node.fullPath)
        return AnyView(
            VStack(alignment: .leading, spacing: depth == 0 ? 16 : 12) {
                folderHeader(node, depth: depth, isCollapsed: isCollapsed)
                if !isCollapsed {
                    VStack(alignment: .leading, spacing: 16) {
                        if !node.bookmarks.isEmpty {
                            bookmarkGrid(node.bookmarks)
                        }
                        if !node.children.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(node.children) { child in
                                    folderBranch(child, depth: depth + 1)
                                }
                            }
                            .padding(.leading, 16)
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
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint(isCollapsed ? "Expands folder bookmarks" : "Collapses folder bookmarks")
    }

    private func bookmarkGrid(_ items: [Bookmark], folder: String? = nil) -> some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(items) { bookmark in
                bookmarkTile(bookmark, inFolder: folder ?? bookmark.folder)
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

    private func bookmarkTile(_ bookmark: Bookmark, inFolder folder: String?) -> some View {
        let isDragging = draggingID == bookmark.id
        let offset = dragOffset(for: bookmark.id)

        let liftAndDrag = LongPressGesture(minimumDuration: 0.24)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("iosStartPageGrid")))
            .onChanged { value in
                switch value {
                case .first(true):
                    break
                case .second(true, let drag):
                    guard let drag else { return }
                    if draggingID == nil {
                        let liveSiblings = library.bookmarks(in: folder)
                        let frames = liveSiblings.compactMap { tileFrames[$0.id] }
                        guard frames.count == liveSiblings.count,
                              let startIdx = liveSiblings.firstIndex(where: { $0.id == bookmark.id }) else { return }
                        frozenSlotFrames = frames
                        dragSlotIndex = startIdx
                        draggingID = bookmark.id
                        let startFrame = frames[startIdx]
                        dragGrabOffset = CGSize(
                            width: drag.startLocation.x - startFrame.midX,
                            height: drag.startLocation.y - startFrame.midY
                        )
                    }
                    guard draggingID == bookmark.id else { return }
                    dragLocation = drag.location
                    let probePoint = CGPoint(
                        x: drag.location.x - dragGrabOffset.width,
                        y: drag.location.y - dragGrabOffset.height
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
                default:
                    break
                }
            }
            .onEnded { _ in
                guard draggingID == bookmark.id else { return }
                withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.08)) {
                    draggingID = nil
                    frozenSlotFrames = []
                }
                library.persistBookmarks()
            }

        let useCategoryIcons = library.categoryBookmarkIconsEnabled
        let category: BookmarkCategory? = useCategoryIcons
            ? BookmarkCategory.classify(url: bookmark.url, title: bookmark.title, folder: folder ?? bookmark.folder)
            : nil

        let tileContent = HStack(spacing: useCategoryIcons ? 7 : 8) {
            if let category {
                CategoryBookmarkBadge(url: bookmark.url, category: category, diameter: 26)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(iconTint)
                    .accessibilityHidden(true)
            }
            Text(bookmark.title)
                .font(.system(size: 13.5, weight: usesSkyBackground || useCategoryIcons ? .semibold : .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, useCategoryIcons ? 9 : 10)
        .frame(
            maxWidth: .infinity,
            minHeight: 48,
            maxHeight: 48,
            alignment: useCategoryIcons ? .leading : .center
        )

        return tileSurface(tileContent, cornerRadius: useCategoryIcons ? 14 : 13, isDragging: isDragging, category: category)
        .contentShape(.rect)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("iosStartPageGrid")) }) { frame in
            guard !frame.isEmpty, draggingID == nil else { return }
            tileFrames[bookmark.id] = frame
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("iosStartPageViewport")) }) { frame in
            guard !frame.isEmpty, draggingID == nil else { return }
            viewportTileFrames[bookmark.id] = frame
        }
        .scaleEffect(isDragging && !reduceMotion ? 1.04 : 1)
        .shadow(color: isDragging ? .black.opacity(0.22) : .clear, radius: isDragging ? 12 : 0, y: isDragging ? 5 : 0)
        .offset(offset)
        .transaction { tx in
            if isDragging { tx.animation = nil }
        }
        .zIndex(isDragging ? 100 : 0)
        .onTapGesture {
            guard draggingID == nil else { return }
            openBookmark(bookmark.url)
        }
        .simultaneousGesture(liftAndDrag)
        .contextMenu {
            Button("Manage Bookmarks…", systemImage: "folder") { showingBookmarksManager = true }
            Divider()
            Button("Remove Bookmark", systemImage: "trash", role: .destructive) {
                library.removeBookmark(bookmark)
            }
        }
    }

    private func perchTargets(in size: CGSize) -> [RenBirdPerchTarget] {
        guard size.width > 120, size.height > 120 else { return [] }
        // iOS floating toolbar sits 10pt above safe area bottom with height 50pt -> top rim at height - 60.
        let toolbarTopY = size.height - 60
        let midX = size.width / 2
        var targets: [RenBirdPerchTarget] = [
            RenBirdPerchTarget(id: "toolbar:center", point: CGPoint(x: midX, y: toolbarTopY)),
            RenBirdPerchTarget(id: "toolbar:left", point: CGPoint(x: max(64, midX - 60), y: toolbarTopY)),
            RenBirdPerchTarget(id: "toolbar:right", point: CGPoint(x: min(size.width - 64, midX + 60), y: toolbarTopY)),
        ]
        let visibleTiles = viewportTileFrames
            .filter { _, frame in
                frame.minY >= 86 && frame.minY <= toolbarTopY - 36 &&
                frame.midX >= 52 && frame.midX <= size.width - 52
            }
            .sorted { $0.key < $1.key }
        for (id, frame) in visibleTiles.prefix(10) {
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
}
