import SwiftUI

struct BookmarksManagerView: View {
    let library: BrowserLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var newFolderName = ""
    @State private var renamingBookmark: Bookmark?
    @State private var bookmarkRenameText = ""
    @State private var renamingFolder: String?
    @State private var folderRenameText = ""

    var body: some View {
        NavigationStack {
            List {
                createFolderSection

                if !library.bookmarkFolders.isEmpty {
                    foldersSection
                }

                bookmarkSection(title: "Bookmarks", folder: nil)

                ForEach(library.bookmarkFolders, id: \.self) { folder in
                    bookmarkSection(title: folder, folder: folder)
                }
            }
            .navigationTitle("Bookmarks")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                #endif
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
        .alert("Rename Bookmark", isPresented: Binding(
            get: { renamingBookmark != nil },
            set: { if !$0 { renamingBookmark = nil } }
        )) {
            TextField("Title", text: $bookmarkRenameText)
            Button("Save") {
                if let bookmark = renamingBookmark {
                    library.renameBookmark(bookmark, to: bookmarkRenameText)
                }
                renamingBookmark = nil
            }
            Button("Cancel", role: .cancel) { renamingBookmark = nil }
        }
        .alert("Rename Folder", isPresented: Binding(
            get: { renamingFolder != nil },
            set: { if !$0 { renamingFolder = nil } }
        )) {
            TextField("Folder Name", text: $folderRenameText)
            Button("Save") {
                if let oldName = renamingFolder {
                    library.renameFolder(from: oldName, to: folderRenameText)
                }
                renamingFolder = nil
            }
            Button("Cancel", role: .cancel) { renamingFolder = nil }
        }
    }

    private var createFolderSection: some View {
        Section("New Folder") {
            HStack(spacing: 8) {
                TextField("Folder name", text: $newFolderName)
                    .onSubmit { addFolder() }
                Button("Create") { addFolder() }
                    .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var foldersSection: some View {
        Section("Folders") {
            ForEach(Array(library.bookmarkFolders.enumerated()), id: \.element) { index, folder in
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(folder)
                            .font(.body.weight(.medium))
                        let count = library.bookmarks(in: folder).count
                        Text(count == 1 ? "1 bookmark" : "\(count) bookmarks")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    #if os(macOS)
                    reorderButtons(
                        canMoveUp: index > 0,
                        canMoveDown: index < library.bookmarkFolders.count - 1,
                        onMoveUp: { library.moveFolders(fromOffsets: IndexSet(integer: index), toOffset: index - 1) },
                        onMoveDown: { library.moveFolders(fromOffsets: IndexSet(integer: index), toOffset: index + 2) }
                    )
                    #endif
                    Button {
                        folderRenameText = folder
                        renamingFolder = folder
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("Rename Folder")

                    Button(role: .destructive) {
                        library.deleteFolder(folder)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Delete Folder (keeps bookmarks)")
                }
            }
            .onMove { source, destination in
                library.moveFolders(fromOffsets: source, toOffset: destination)
            }
        }
    }

    private func bookmarkSection(title: String, folder: String?) -> some View {
        let items = library.bookmarks(in: folder)
        return Section(title) {
            if items.isEmpty {
                Text(folder == nil ? "No top-level bookmarks." : "No bookmarks in this folder yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, bookmark in
                    HStack(spacing: 10) {
                        Image(systemName: "globe")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(bookmark.title)
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            Text(bookmark.url.host() ?? bookmark.url.absoluteString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()

                        #if os(macOS)
                        reorderButtons(
                            canMoveUp: index > 0,
                            canMoveDown: index < items.count - 1,
                            onMoveUp: {
                                library.moveBookmarks(in: folder, fromOffsets: IndexSet(integer: index), toOffset: index - 1)
                            },
                            onMoveDown: {
                                library.moveBookmarks(in: folder, fromOffsets: IndexSet(integer: index), toOffset: index + 2)
                            }
                        )
                        #endif

                        if !library.bookmarkFolders.isEmpty || bookmark.folder != nil {
                            Menu {
                                Button {
                                    library.assignBookmark(bookmark, toFolder: nil)
                                } label: {
                                    Label("Bookmarks (Top Level)", systemImage: bookmark.folder == nil ? "checkmark" : "bookmark")
                                }
                                if !library.bookmarkFolders.isEmpty {
                                    Divider()
                                    ForEach(library.bookmarkFolders, id: \.self) { targetFolder in
                                        Button {
                                            library.assignBookmark(bookmark, toFolder: targetFolder)
                                        } label: {
                                            Label(targetFolder, systemImage: bookmark.folder == targetFolder ? "checkmark" : "folder")
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "folder")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help("Move to Folder")
                        }

                        Button {
                            bookmarkRenameText = bookmark.title
                            renamingBookmark = bookmark
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .help("Rename Bookmark")

                        Button(role: .destructive) {
                            library.removeBookmark(bookmark)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove Bookmark")
                    }
                }
                .onMove { source, destination in
                    library.moveBookmarks(in: folder, fromOffsets: source, toOffset: destination)
                }
            }
        }
    }

    #if os(macOS)
    private func reorderButtons(canMoveUp: Bool, canMoveDown: Bool,
                                onMoveUp: @escaping () -> Void, onMoveDown: @escaping () -> Void) -> some View {
        HStack(spacing: 2) {
            Button(action: onMoveUp) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .disabled(!canMoveUp)
            .help("Move Up")

            Button(action: onMoveDown) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .disabled(!canMoveDown)
            .help("Move Down")
        }
    }
    #endif

    private func addFolder() {
        guard library.createFolder(named: newFolderName) != nil else { return }
        newFolderName = ""
    }
}
