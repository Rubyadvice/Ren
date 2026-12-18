import Foundation
import Observation
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

enum AppearanceMode: String, CaseIterable, Codable, Sendable {
    case system, light, dark

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    #if canImport(AppKit)
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
    #endif
}

enum SiteBottomBarBehavior: String, CaseIterable, Codable, Sendable {
    case floatAbove, moveToTop, off

    var label: String {
        switch self {
        case .floatAbove: "Float Above"
        case .moveToTop: "Move to Top"
        case .off: "Off"
        }
    }
}

struct BookmarkFolderNode: Identifiable, Equatable {
    let fullPath: String
    let name: String
    let bookmarks: [Bookmark]
    let children: [BookmarkFolderNode]

    var id: String { fullPath }
}

struct Bookmark: Codable, Identifiable, Equatable, Sendable {
    var title: String
    let url: URL
    var folder: String?

    var id: String { url.absoluteString }

    init(title: String, url: URL, folder: String? = nil) {
        self.title = title
        self.url = url
        self.folder = folder
    }
}

@MainActor
@Observable
final class BrowserLibrary {
    private(set) var homepage: URL?
    private(set) var bookmarks: [Bookmark] = []
    private(set) var bookmarkFolders: [String] = []
    private(set) var collapsedFolders: Set<String> = []
    var bookmarkError: String?
    var crispType: CrispType {
        didSet { defaults.set(try? JSONEncoder().encode(crispType), forKey: "crispType") }
    }
    var scrollBoostEnabled: Bool {
        didSet { defaults.set(scrollBoostEnabled, forKey: "scrollBoostEnabled") }
    }
    var turboModeEnabled: Bool {
        didSet { defaults.set(turboModeEnabled, forKey: "turboModeEnabled") }
    }
    /// Experimental: lets WebKit render pages at the display's full refresh rate (120 Hz on ProMotion).
    var highRefreshRateEnabled: Bool {
        didSet { defaults.set(highRefreshRateEnabled, forKey: "highRefreshRateEnabled") }
    }
    var trackerBlockingEnabled: Bool {
        didSet { defaults.set(trackerBlockingEnabled, forKey: "trackerBlockingEnabled") }
    }
    var popupBlockingEnabled: Bool {
        didSet { defaults.set(popupBlockingEnabled, forKey: "popupBlockingEnabled") }
    }
    var autoDismissBannersEnabled: Bool {
        didSet { defaults.set(autoDismissBannersEnabled, forKey: "autoDismissBannersEnabled") }
    }
    var shadowShieldEnabled: Bool {
        didSet { defaults.set(shadowShieldEnabled, forKey: "shadowShieldEnabled") }
    }
    var globalPrivacyControlEnabled: Bool {
        didSet { defaults.set(globalPrivacyControlEnabled, forKey: "globalPrivacyControlEnabled") }
    }
    var appearance: AppearanceMode {
        didSet {
            defaults.set(appearance.rawValue, forKey: "appearance")
            #if canImport(AppKit)
            NSApp?.appearance = appearance.nsAppearance
            #endif
        }
    }
    var weatherSkyBackgroundEnabled: Bool {
        didSet { defaults.set(weatherSkyBackgroundEnabled, forKey: "weatherSkyBackgroundEnabled") }
    }
    var categoryBookmarkIconsEnabled: Bool {
        didSet { defaults.set(categoryBookmarkIconsEnabled, forKey: "categoryBookmarkIconsEnabled") }
    }
    var siteToolbarTintEnabled: Bool {
        didSet { defaults.set(siteToolbarTintEnabled, forKey: "siteToolbarTintEnabled") }
    }
    var siteBottomBarBehavior: SiteBottomBarBehavior {
        didSet { defaults.set(siteBottomBarBehavior.rawValue, forKey: "siteBottomBarBehavior") }
    }
    var adaptiveDarkModeEnabled: Bool {
        didSet { defaults.set(adaptiveDarkModeEnabled, forKey: "adaptiveDarkModeEnabled") }
    }
    var renBirdEnabled: Bool {
        didSet { defaults.set(renBirdEnabled, forKey: "renBirdEnabled") }
    }
    var renBirdSoundEnabled: Bool {
        didSet { defaults.set(renBirdSoundEnabled, forKey: "renBirdSoundEnabled") }
    }
    var weatherSkyScene: WeatherSkyScene {
        didSet { defaults.set(weatherSkyScene.rawValue, forKey: "weatherSkyScene") }
    }
    #if os(macOS)
    var tabSwipe: TabSwipeSettings {
        didSet { defaults.set(try? JSONEncoder().encode(tabSwipe), forKey: "tabSwipe") }
    }
    #endif

    private let defaults: UserDefaults
    private let storage: URL
    private var couldReadBookmarks = true

    init(
        defaults: UserDefaults = .standard,
        storage: URL? = nil
    ) {
        self.defaults = defaults
        var storedCrispType = defaults.data(forKey: "crispType")
            .flatMap { try? JSONDecoder().decode(CrispType.self, from: $0) } ?? CrispType()
        // Version 2 made Native the default. Move profiles still on the old default,
        // or on the old Balanced preset, to Native; keep any customized settings.
        if defaults.integer(forKey: "crispTypeDefaultsVersion") < 2 {
            if storedCrispType.enabled, storedCrispType.strokeBoost == 0, storedCrispType.bodySize == 0,
               storedCrispType.rendering == .optimizeLegibility,
               storedCrispType.smoothing == .antialiased || storedCrispType.smoothing == .auto {
                storedCrispType = CrispType()
                defaults.set(try? JSONEncoder().encode(storedCrispType), forKey: "crispType")
            }
            defaults.set(2, forKey: "crispTypeDefaultsVersion")
        }
        crispType = storedCrispType
        scrollBoostEnabled = defaults.object(forKey: "scrollBoostEnabled") as? Bool ?? true
        turboModeEnabled = defaults.object(forKey: "turboModeEnabled") as? Bool ?? true
        highRefreshRateEnabled = defaults.object(forKey: "highRefreshRateEnabled") as? Bool ?? false
        trackerBlockingEnabled = defaults.object(forKey: "trackerBlockingEnabled") as? Bool ?? true
        popupBlockingEnabled = defaults.object(forKey: "popupBlockingEnabled") as? Bool ?? true
        autoDismissBannersEnabled = defaults.object(forKey: "autoDismissBannersEnabled") as? Bool ?? true
        shadowShieldEnabled = defaults.object(forKey: "shadowShieldEnabled") as? Bool ?? true
        globalPrivacyControlEnabled = defaults.object(forKey: "globalPrivacyControlEnabled") as? Bool ?? true
        let initialAppearance = defaults.string(forKey: "appearance").flatMap(AppearanceMode.init(rawValue:)) ?? .system
        appearance = initialAppearance
        weatherSkyBackgroundEnabled = defaults.object(forKey: "weatherSkyBackgroundEnabled") as? Bool ?? false
        categoryBookmarkIconsEnabled = defaults.object(forKey: "categoryBookmarkIconsEnabled") as? Bool ?? false
        siteToolbarTintEnabled = defaults.object(forKey: "siteToolbarTintEnabled") as? Bool ?? true
        siteBottomBarBehavior = defaults.string(forKey: "siteBottomBarBehavior")
            .flatMap(SiteBottomBarBehavior.init(rawValue:)) ?? .floatAbove
        adaptiveDarkModeEnabled = defaults.object(forKey: "adaptiveDarkModeEnabled") as? Bool ?? true
        renBirdEnabled = defaults.object(forKey: "renBirdEnabled") as? Bool ?? true
        renBirdSoundEnabled = defaults.object(forKey: "renBirdSoundEnabled") as? Bool ?? true
        weatherSkyScene = defaults.string(forKey: "weatherSkyScene").flatMap(WeatherSkyScene.init(rawValue:)) ?? .clear
        #if canImport(AppKit)
        NSApp?.appearance = initialAppearance.nsAppearance
        #endif
        #if os(macOS)
        tabSwipe = defaults.data(forKey: "tabSwipe").flatMap { try? JSONDecoder().decode(TabSwipeSettings.self, from: $0) }
            ?? TabSwipeSettings()
        #endif
        let supportDirectory = URL.applicationSupportDirectory
        self.storage = storage ?? supportDirectory.appending(path: "Ren/Bookmarks.json")
        homepage = defaults.string(forKey: "homepage").flatMap { Self.webURL($0) }

        do {
            let data: Data
            #if os(macOS)
            do {
                data = try Data(contentsOf: self.storage)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile && storage == nil {
                // Read existing bookmarks until Ren first saves its own copy.
                data = try Data(contentsOf: supportDirectory.appending(path: "Liquid Chrome/Bookmarks.json"))
            }
            #else
            data = try Data(contentsOf: self.storage)
            #endif
            bookmarks = try JSONDecoder().decode([Bookmark].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A fresh profile has no bookmark file yet.
        } catch {
            couldReadBookmarks = false
            bookmarkError = "Couldn’t read saved bookmarks. \(error.localizedDescription)"
        }
        var storedFolders = defaults.stringArray(forKey: "bookmarkFolders") ?? []
        for bookmark in bookmarks {
            if let folder = bookmark.folder, !folder.isEmpty, !storedFolders.contains(folder) {
                storedFolders.append(folder)
            }
        }
        bookmarkFolders = storedFolders
        collapsedFolders = Set(defaults.stringArray(forKey: "collapsedBookmarkFolders") ?? [])
    }

    func saveHomepage(_ value: String) throws {
        let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty {
            homepage = nil
            defaults.removeObject(forKey: "homepage")
            return
        }
        guard let url = Self.webURL(address, allowBareHost: true) else {
            throw LibraryError.invalidHomepage
        }
        homepage = url
        defaults.set(url.absoluteString, forKey: "homepage")
    }

    func addBookmark(title: String, url: URL) {
        guard let url = Self.webURL(url.absoluteString) else { return }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let added = try add([Bookmark(title: label.isEmpty ? url.host() ?? url.absoluteString : label, url: url)])
            if added > 0 {
                RenBirdEventHub.shared.notify(.bookmarkSaved)
            }
        } catch {
            bookmarkError = error.localizedDescription
        }
    }

    func removeBookmark(_ bookmark: Bookmark) {
        do {
            try save(bookmarks.filter { $0.id != bookmark.id })
        } catch {
            bookmarkError = error.localizedDescription
        }
    }

    func moveBookmark(fromID sourceID: String, toID destinationID: String, persist: Bool = true) {
        guard sourceID != destinationID,
              let fromIndex = bookmarks.firstIndex(where: { $0.id == sourceID }),
              let toIndex = bookmarks.firstIndex(where: { $0.id == destinationID }) else { return }
        var updated = bookmarks
        updated.move(
            fromOffsets: IndexSet(integer: fromIndex),
            toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
        )
        if persist {
            do {
                try save(updated)
            } catch {
                bookmarkError = error.localizedDescription
            }
        } else {
            bookmarks = updated
        }
    }

    func persistBookmarks() {
        do {
            try save(bookmarks)
        } catch {
            bookmarkError = error.localizedDescription
        }
    }

    func bookmarks(in folder: String?) -> [Bookmark] {
        bookmarks.filter { $0.folder == folder }
    }

    /// Builds a nested folder tree from `" / "`-delimited folder paths, keeping only branches with bookmarks.
    var folderTree: [BookmarkFolderNode] {
        var orderedPaths: [String] = []
        var seen = Set<String>()

        func registerPathAndAncestors(_ fullPath: String) {
            let parts = fullPath
                .components(separatedBy: " / ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !parts.isEmpty else { return }
            var current = ""
            for part in parts {
                current = current.isEmpty ? part : "\(current) / \(part)"
                if seen.insert(current).inserted {
                    orderedPaths.append(current)
                }
            }
        }

        for folder in bookmarkFolders {
            registerPathAndAncestors(folder)
        }
        for bookmark in bookmarks {
            if let folder = bookmark.folder {
                registerPathAndAncestors(folder)
            }
        }

        var directBookmarks: [String: [Bookmark]] = [:]
        for bookmark in bookmarks {
            if let folder = bookmark.folder, !folder.isEmpty {
                directBookmarks[folder, default: []].append(bookmark)
            }
        }

        var childrenByParent: [String: [String]] = [:]
        var roots: [String] = []
        for path in orderedPaths {
            if let range = path.range(of: " / ", options: .backwards) {
                let parent = String(path[..<range.lowerBound])
                childrenByParent[parent, default: []].append(path)
            } else {
                roots.append(path)
            }
        }

        func buildNode(for path: String) -> BookmarkFolderNode? {
            let name = path.components(separatedBy: " / ").last ?? path
            let items = directBookmarks[path] ?? []
            let kids = (childrenByParent[path] ?? []).compactMap { buildNode(for: $0) }
            guard !items.isEmpty || !kids.isEmpty else { return nil }
            return BookmarkFolderNode(fullPath: path, name: name, bookmarks: items, children: kids)
        }

        return roots.compactMap { buildNode(for: $0) }
    }

    func renameBookmark(_ bookmark: Bookmark, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = bookmarks.firstIndex(where: { $0.id == bookmark.id }) else { return }
        var updated = bookmarks
        updated[index].title = trimmed
        do {
            try save(updated)
        } catch {
            bookmarkError = error.localizedDescription
        }
    }

    func assignBookmark(_ bookmark: Bookmark, toFolder folder: String?) {
        guard let index = bookmarks.firstIndex(where: { $0.id == bookmark.id }) else { return }
        let normalized = folder?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetFolder = (normalized?.isEmpty == false) ? normalized : nil
        if let targetFolder, !bookmarkFolders.contains(targetFolder) {
            bookmarkFolders.append(targetFolder)
            defaults.set(bookmarkFolders, forKey: "bookmarkFolders")
        }
        var updated = bookmarks
        updated[index].folder = targetFolder
        do {
            try save(updated)
        } catch {
            bookmarkError = error.localizedDescription
        }
    }

    func moveBookmarks(in folder: String?, fromOffsets source: IndexSet, toOffset destination: Int) {
        var section = bookmarks(in: folder)
        section.move(fromOffsets: source, toOffset: destination)
        var sectionIterator = section.makeIterator()
        let updated = bookmarks.map { item -> Bookmark in
            item.folder == folder ? (sectionIterator.next() ?? item) : item
        }
        do {
            try save(updated)
        } catch {
            bookmarkError = error.localizedDescription
        }
    }

    @discardableResult
    func createFolder(named rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if !bookmarkFolders.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            bookmarkFolders.append(name)
            defaults.set(bookmarkFolders, forKey: "bookmarkFolders")
        }
        return bookmarkFolders.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
    }

    func renameFolder(from oldName: String, to rawNewName: String) {
        let newName = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, oldName != newName,
              let index = bookmarkFolders.firstIndex(of: oldName),
              !bookmarkFolders.contains(where: { $0.caseInsensitiveCompare(newName) == .orderedSame && $0 != oldName }) else {
            return
        }
        bookmarkFolders[index] = newName
        defaults.set(bookmarkFolders, forKey: "bookmarkFolders")
        let updated = bookmarks.map { item -> Bookmark in
            var copy = item
            if copy.folder == oldName { copy.folder = newName }
            return copy
        }
        do {
            try save(updated)
        } catch {
            bookmarkError = error.localizedDescription
        }
    }

    func deleteFolder(_ name: String) {
        bookmarkFolders.removeAll { $0 == name }
        defaults.set(bookmarkFolders, forKey: "bookmarkFolders")
        let updated = bookmarks.map { item -> Bookmark in
            var copy = item
            if copy.folder == name { copy.folder = nil }
            return copy
        }
        do {
            try save(updated)
        } catch {
            bookmarkError = error.localizedDescription
        }
    }

    func moveFolders(fromOffsets source: IndexSet, toOffset destination: Int) {
        bookmarkFolders.move(fromOffsets: source, toOffset: destination)
        defaults.set(bookmarkFolders, forKey: "bookmarkFolders")
    }

    func toggleFolderCollapsed(_ folder: String) {
        if collapsedFolders.contains(folder) {
            collapsedFolders.remove(folder)
        } else {
            collapsedFolders.insert(folder)
        }
        defaults.set(Array(collapsedFolders), forKey: "collapsedBookmarkFolders")
    }

    func importBookmarks(from url: URL) async throws -> Int {
        let incoming = try await Task.detached(priority: .userInitiated) {
            try BookmarkHTML.read(from: url)
        }.value
        return try add(incoming)
    }

    #if os(macOS)
    func importFromSafari() async throws -> Int {
        let incoming = try await Task.detached(priority: .userInitiated) {
            try BookmarkHTML.readSafariLocalBookmarks()
        }.value
        return try add(incoming)
    }

    func importFromChrome() async throws -> Int {
        let incoming = try await Task.detached(priority: .userInitiated) {
            try BookmarkHTML.readChromeLocalBookmarks()
        }.value
        return try add(incoming)
    }
    #endif

    private func add(_ incoming: [Bookmark]) throws -> Int {
        var updated = bookmarks
        var indexByKey: [String: Int] = [:]
        for (idx, item) in updated.enumerated() {
            indexByKey[Self.bookmarkKey(item.url)] = idx
        }

        var foldersChanged = false
        var updatedFolders = bookmarkFolders
        func registerFolder(_ name: String?) {
            guard let name, !name.isEmpty, !updatedFolders.contains(name) else { return }
            updatedFolders.append(name)
            foldersChanged = true
        }

        var addedCount = 0
        var updatedExistingFolders = false
        for item in incoming {
            let key = Self.bookmarkKey(item.url)
            registerFolder(item.folder)
            if let existingIndex = indexByKey[key] {
                // If an existing ungrouped bookmark is re-imported with a folder, organize it into that folder.
                if updated[existingIndex].folder == nil, let folder = item.folder {
                    updated[existingIndex].folder = folder
                    updatedExistingFolders = true
                }
            } else {
                indexByKey[key] = updated.count
                updated.append(item)
                addedCount += 1
            }
        }

        if foldersChanged {
            bookmarkFolders = updatedFolders
            defaults.set(bookmarkFolders, forKey: "bookmarkFolders")
        }
        if addedCount > 0 || updatedExistingFolders {
            try save(updated)
        }
        return addedCount
    }

    private func save(_ updated: [Bookmark]) throws {
        guard couldReadBookmarks else { throw LibraryError.unreadableBookmarks }
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: storage, options: .atomic)
        bookmarks = updated
    }

    nonisolated static func webURL(_ value: String, allowBareHost: Bool = false) -> URL? {
        let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !address.contains(where: \.isWhitespace) else { return nil }
        let startsWithScheme = address.contains("://")
        let candidate = allowBareHost && !startsWithScheme ? "https://" + address : address
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        if !startsWithScheme && !(host.contains(".") || host.contains(":") || host.lowercased() == "localhost") {
            return nil
        }
        return url
    }

    private static func bookmarkKey(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        parts.host = parts.host?.lowercased()
        parts.scheme = parts.scheme?.lowercased()
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        return parts.string ?? url.absoluteString
    }
}

enum LibraryError: LocalizedError {
    case invalidHomepage
    case unreadableBookmarks
    case invalidBookmarkFile
    case bookmarkFileTooLarge
    case safariNotFound
    case safariPermissionDenied
    case chromeNotFound
    case noBookmarksFound(browser: String)

    var errorDescription: String? {
        switch self {
        case .invalidHomepage: "Enter a valid website address, such as https://example.com."
        case .unreadableBookmarks: "Your bookmark file couldn’t be read. It has been kept as-is."
        case .invalidBookmarkFile: "This file contains no website bookmarks. Export your bookmarks as HTML, plist, or JSON and try again."
        case .bookmarkFileTooLarge: "The bookmarks file exceeds the 10 MB import limit."
        case .safariNotFound: "Safari bookmarks weren’t found on this Mac."
        case .safariPermissionDenied: "macOS blocked direct access to Safari’s bookmarks. Grant Ren Full Disk Access in System Settings, or export from Safari (File → Export → Bookmarks) and use Import from File…."
        case .chromeNotFound: "Google Chrome bookmarks weren’t found on this Mac."
        case .noBookmarksFound(let browser): "No website bookmarks were found in \(browser)."
        }
    }
}
