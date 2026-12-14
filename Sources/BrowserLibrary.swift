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

struct Bookmark: Codable, Identifiable, Sendable {
    let title: String
    let url: URL

    var id: String { url.absoluteString }
}

@MainActor
@Observable
final class BrowserLibrary {
    private(set) var homepage: URL?
    private(set) var bookmarks: [Bookmark] = []
    var bookmarkError: String?
    var crispType: CrispType {
        didSet { defaults.set(try? JSONEncoder().encode(crispType), forKey: "crispType") }
    }
    var scrollBoostEnabled: Bool {
        didSet { defaults.set(scrollBoostEnabled, forKey: "scrollBoostEnabled") }
    }
    var trackerBlockingEnabled: Bool {
        didSet { defaults.set(trackerBlockingEnabled, forKey: "trackerBlockingEnabled") }
    }
    var popupBlockingEnabled: Bool {
        didSet { defaults.set(popupBlockingEnabled, forKey: "popupBlockingEnabled") }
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
        trackerBlockingEnabled = defaults.object(forKey: "trackerBlockingEnabled") as? Bool ?? true
        popupBlockingEnabled = defaults.object(forKey: "popupBlockingEnabled") as? Bool ?? true
        globalPrivacyControlEnabled = defaults.object(forKey: "globalPrivacyControlEnabled") as? Bool ?? true
        let initialAppearance = defaults.string(forKey: "appearance").flatMap(AppearanceMode.init(rawValue:)) ?? .system
        appearance = initialAppearance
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
            _ = try add([Bookmark(title: label.isEmpty ? url.host() ?? url.absoluteString : label, url: url)])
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

    func importBookmarks(from url: URL) async throws -> Int {
        let incoming = try await Task.detached(priority: .userInitiated) {
            try BookmarkHTML.read(from: url)
        }.value
        return try add(incoming)
    }

    private func add(_ incoming: [Bookmark]) throws -> Int {
        var known = Set(bookmarks.map { Self.bookmarkKey($0.url) })
        let new = incoming.filter { known.insert(Self.bookmarkKey($0.url)).inserted }
        if !new.isEmpty { try save(bookmarks + new) }
        return new.count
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

    var errorDescription: String? {
        switch self {
        case .invalidHomepage: "Enter a valid website address, such as https://example.com."
        case .unreadableBookmarks: "Your bookmark file couldn’t be read. It has been kept as-is."
        case .invalidBookmarkFile: "This file contains no website bookmarks. Export your bookmarks as HTML and try again."
        case .bookmarkFileTooLarge: "The bookmarks file exceeds the 10 MB import limit."
        }
    }
}
