import Foundation

struct BookmarkHTML {
    private let anchors = /(?is)<!--.*?-->|<(?:script|style)\b[^>]*>.*?<\/(?:script|style)\s*>|<a\b((?:"[^"]*"|'[^']*'|[^'">])*)>(.*?)<\/a\s*>/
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

        guard let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .windowsCP1252) else {
            throw LibraryError.invalidBookmarkFile
        }
        let bookmarks = BookmarkHTML().extract(from: html)
        guard !bookmarks.isEmpty else { throw LibraryError.invalidBookmarkFile }
        return bookmarks
    }

    private func extract(from html: String) -> [Bookmark] {
        html.matches(of: anchors).compactMap { anchor -> Bookmark? in
            guard let attributesText = anchor.1, let contents = anchor.2,
                  let href = attributesText.matches(of: attributes).first(where: { $0.1.lowercased() == "href" }),
                  let rawURL = href.2 ?? href.3 ?? href.4,
                  let url = BrowserLibrary.webURL(unescape(String(rawURL))) else { return nil }
            let label = unescape(String(contents.replacing(tags, with: "")))
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            return Bookmark(title: label.isEmpty ? url.host() ?? url.absoluteString : label, url: url)
        }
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
