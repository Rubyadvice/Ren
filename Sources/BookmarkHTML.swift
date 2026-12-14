import Foundation

struct BookmarkHTML {
    private let attributes = /(?i)([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'`=<>]+))/
    private let tags = /<[^>]*>/
    private let entities = /&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[A-Za-z]+);/
    private static let namedEntities = [
        "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">",
        "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ", "shy": "",
        "ndash": "–", "mdash": "—", "hellip": "…",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "laquo": "«", "raquo": "»", "bull": "•", "middot": "·",
        "copy": "©", "reg": "®", "trade": "™",
        "times": "×", "divide": "÷", "plusmn": "±", "deg": "°",
        "euro": "€", "pound": "£", "yen": "¥", "cent": "¢",
        "sect": "§", "para": "¶",
        "larr": "←", "uarr": "↑", "rarr": "→", "darr": "↓", "harr": "↔"
    ]

    static func read(from url: URL) throws -> [Bookmark] {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let limit = 10 * 1024 * 1024
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw LibraryError.bookmarkFileTooLarge }

        return try parse(data: data)
    }

    static func parse(data: Data) throws -> [Bookmark] {
        // 1. Try Safari binary/XML property list
        if let safari = try? parseSafariPlist(data: data), !safari.isEmpty {
            return safari
        }
        // 2. Try Chrome Bookmarks JSON
        if let chrome = try? parseChromeJSON(data: data), !chrome.isEmpty {
            return chrome
        }
        // 3. Fall back to standard Netscape/HTML bookmark export
        guard let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .windowsCP1252) else {
            throw LibraryError.invalidBookmarkFile
        }
        let bookmarks = BookmarkHTML().extract(from: html)
        guard !bookmarks.isEmpty else { throw LibraryError.invalidBookmarkFile }
        return bookmarks
    }

    static func parseSafariPlist(data: Data) throws -> [Bookmark] {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let root = plist as? [String: Any] else { return [] }
        var results: [Bookmark] = []
        collectSafariBookmarks(from: root, into: &results)
        return results
    }

    private static func collectSafariBookmarks(
        from node: [String: Any],
        folderPath: [String] = [],
        into results: inout [Bookmark]
    ) {
        let rawTitle = (node["Title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if rawTitle == "com.apple.ReadingList" {
            return
        }

        if let type = node["WebBookmarkType"] as? String, type == "WebBookmarkTypeLeaf" {
            if let rawURL = node["URLString"] as? String,
               let url = BrowserLibrary.webURL(rawURL) {
                let uriDict = node["URIDictionary"] as? [String: Any]
                let leafTitle = ((uriDict?["title"] as? String) ?? rawTitle)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let folder = folderPath.isEmpty ? nil : folderPath.joined(separator: " / ")
                results.append(Bookmark(
                    title: leafTitle.isEmpty ? (url.host() ?? url.absoluteString) : leafTitle,
                    url: url,
                    folder: folder
                ))
            }
            return
        }

        var nextPath = folderPath
        let ignoredRootFolders: Set<String> = ["", "BookmarksBar", "BookmarksMenu", "Favorites"]
        if let type = node["WebBookmarkType"] as? String, type == "WebBookmarkTypeList",
           !ignoredRootFolders.contains(rawTitle) {
            nextPath.append(rawTitle)
        }

        if let children = node["Children"] as? [[String: Any]] {
            for child in children {
                collectSafariBookmarks(from: child, folderPath: nextPath, into: &results)
            }
        }
    }

    static func parseChromeJSON(data: Data) throws -> [Bookmark] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else {
            return []
        }
        var results: [Bookmark] = []
        let preferredOrder = ["bookmark_bar", "other", "synced"]
        for key in preferredOrder {
            if let folder = roots[key] as? [String: Any] {
                let initialPath: [String] = key == "bookmark_bar" ? [] : [
                    ((folder["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                        ?? (key == "other" ? "Other Bookmarks" : "Mobile Bookmarks")
                ]
                if let children = folder["children"] as? [[String: Any]] {
                    for child in children {
                        collectChromeBookmarks(from: child, folderPath: initialPath, into: &results)
                    }
                }
            }
        }
        for (key, value) in roots where !preferredOrder.contains(key) {
            if let folder = value as? [String: Any] {
                collectChromeBookmarks(from: folder, folderPath: [], into: &results)
            }
        }
        return results
    }

    private static func collectChromeBookmarks(
        from node: [String: Any],
        folderPath: [String] = [],
        into results: inout [Bookmark]
    ) {
        if let type = node["type"] as? String, type == "url" {
            if let rawURL = node["url"] as? String,
               let url = BrowserLibrary.webURL(rawURL) {
                let rawTitle = (node["name"] as? String) ?? ""
                let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let folder = folderPath.isEmpty ? nil : folderPath.joined(separator: " / ")
                results.append(Bookmark(
                    title: title.isEmpty ? (url.host() ?? url.absoluteString) : title,
                    url: url,
                    folder: folder
                ))
            }
            return
        }

        var nextPath = folderPath
        if let type = node["type"] as? String, type == "folder",
           let rawName = (node["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawName.isEmpty {
            nextPath.append(rawName)
        }

        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                collectChromeBookmarks(from: child, folderPath: nextPath, into: &results)
            }
        }
    }

    #if os(macOS)
    static func readSafariLocalBookmarks() throws -> [Bookmark] {
        let safariPlist = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Safari/Bookmarks.plist")
        guard FileManager.default.fileExists(atPath: safariPlist.path) else {
            throw LibraryError.safariNotFound
        }
        let data: Data
        do {
            data = try Data(contentsOf: safariPlist)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw LibraryError.safariPermissionDenied
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EPERM) {
            throw LibraryError.safariPermissionDenied
        }
        let bookmarks = try parseSafariPlist(data: data)
        guard !bookmarks.isEmpty else { throw LibraryError.noBookmarksFound(browser: "Safari") }
        return bookmarks
    }

    static func readChromeLocalBookmarks() throws -> [Bookmark] {
        let chromeRoot = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Google/Chrome")
        let fm = FileManager.default
        guard fm.fileExists(atPath: chromeRoot.path) else {
            throw LibraryError.chromeNotFound
        }

        var candidateFiles: [URL] = []
        let defaultFile = chromeRoot.appending(path: "Default/Bookmarks")
        if fm.fileExists(atPath: defaultFile.path) {
            candidateFiles.append(defaultFile)
        }
        if let entries = try? fm.contentsOfDirectory(
            at: chromeRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let profileFiles = entries
                .filter { $0.lastPathComponent.hasPrefix("Profile ") }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map { $0.appending(path: "Bookmarks") }
                .filter { fm.fileExists(atPath: $0.path) }
            candidateFiles.append(contentsOf: profileFiles)
        }

        guard !candidateFiles.isEmpty else {
            throw LibraryError.chromeNotFound
        }

        var combined: [Bookmark] = []
        for file in candidateFiles {
            if let data = try? Data(contentsOf: file),
               let parsed = try? parseChromeJSON(data: data) {
                combined.append(contentsOf: parsed)
            }
        }
        guard !combined.isEmpty else { throw LibraryError.noBookmarksFound(browser: "Chrome") }
        return combined
    }
    #endif

    private let htmlTokens = /(?is)<!--.*?-->|<(?:script|style)\b[^>]*>.*?<\/(?:script|style)\s*>|<h3\b[^>]*>(.*?)<\/h3\s*>|<dl\b[^>]*>|<\/dl\s*>|<a\b((?:"[^"]*"|'[^']*'|[^'">])*)>(.*?)<\/a\s*>/

    private func extract(from html: String) -> [Bookmark] {
        let ignoredRootFolders: Set<String> = [
            "bookmarks", "bookmarks bar", "bookmarks menu", "favorites", "favorites bar"
        ]
        var folderStack: [String?] = []
        var pendingFolder: String?
        var results: [Bookmark] = []

        for match in html.matches(of: htmlTokens) {
            let token = String(match.0)
            if let heading = match.1 {
                let cleaned = unescape(String(heading.replacing(tags, with: "")))
                    .split(whereSeparator: \.isWhitespace)
                    .joined(separator: " ")
                pendingFolder = ignoredRootFolders.contains(cleaned.lowercased()) ? nil : (cleaned.isEmpty ? nil : cleaned)
            } else if token.lowercased().hasPrefix("<dl") {
                folderStack.append(pendingFolder)
                pendingFolder = nil
            } else if token.lowercased().hasPrefix("</dl") {
                if !folderStack.isEmpty { folderStack.removeLast() }
                pendingFolder = nil
            } else if let attributesText = match.2, let contents = match.3,
                      let href = attributesText.matches(of: attributes).first(where: { $0.1.lowercased() == "href" }),
                      let rawURL = href.2 ?? href.3 ?? href.4,
                      let url = BrowserLibrary.webURL(unescape(String(rawURL))) {
                let label = unescape(String(contents.replacing(tags, with: "")))
                    .split(whereSeparator: \.isWhitespace)
                    .joined(separator: " ")
                let path = folderStack.compactMap { $0 }
                let folder = path.isEmpty ? nil : path.joined(separator: " / ")
                results.append(Bookmark(
                    title: label.isEmpty ? url.host() ?? url.absoluteString : label,
                    url: url,
                    folder: folder
                ))
            }
        }
        return results
    }

    private func unescape(_ value: String) -> String {
        value.replacing(entities) { entity in
            let token = entity.1
            if let replacement = Self.namedEntities[String(token)] { return replacement }
            let hex = token.hasPrefix("#x") || token.hasPrefix("#X")
            if token.hasPrefix("#"),
               let scalar = UInt32(token.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10)
                .flatMap(UnicodeScalar.init) {
                return String(scalar)
            }
            return String(entity.0)
        }
    }
}
