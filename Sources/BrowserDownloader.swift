import Foundation
import Observation
import WebKit
#if canImport(AppKit)
import AppKit
#endif

struct DownloadRecord: Identifiable, Equatable {
    enum Status: Equatable {
        case downloading
        case completed(URL)
        case failed(String)
    }

    let id = UUID()
    let filename: String
    var status: Status
}

@MainActor
@Observable
final class BrowserDownloader {
    private(set) var latest: DownloadRecord?
    private var dismissTask: Task<Void, Never>?

    func startDownload(from url: URL, suggestedFilename: String?, referer: URL?, page: WebPage) {
        let initialName = Self.cleanFilename(suggestedFilename, fallbackURL: url)
        let record = DownloadRecord(filename: initialName, status: .downloading)
        latest = record
        dismissTask?.cancel()

        Task {
            do {
                var request = URLRequest(url: url)
                if let referer {
                    request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
                }
                let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                let matching = cookies.filter { Self.cookie($0, matches: url) }
                if !matching.isEmpty {
                    for (field, value) in HTTPCookie.requestHeaderFields(with: matching) {
                        request.setValue(value, forHTTPHeaderField: field)
                    }
                }

                let (tempURL, response) = try await URLSession.shared.download(for: request)
                let finalName = Self.cleanFilename(
                    suggestedFilename ?? response.suggestedFilename,
                    fallbackURL: response.url ?? url
                )
                let destination = try Self.uniqueDestination(named: finalName)
                try FileManager.default.moveItem(at: tempURL, to: destination)

                if latest?.id == record.id {
                    latest = DownloadRecord(filename: destination.lastPathComponent, status: .completed(destination))
                    RenBirdEventHub.shared.notify(.downloadCompleted)
                    scheduleAutoDismiss(for: latest?.id)
                }
            } catch {
                if latest?.id == record.id {
                    latest = DownloadRecord(filename: initialName, status: .failed(error.localizedDescription))
                    scheduleAutoDismiss(for: latest?.id, delaySeconds: 6)
                }
            }
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        latest = nil
    }

    #if os(macOS)
    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    #endif

    private func scheduleAutoDismiss(for id: UUID?, delaySeconds: Int = 8) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, self.latest?.id == id else { return }
            self.latest = nil
        }
    }

    private static func cleanFilename(_ suggested: String?, fallbackURL: URL) -> String {
        let candidate = (suggested ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        if !candidate.isEmpty && candidate != "Unknown" {
            return candidate
        }
        let last = fallbackURL.lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        return last.isEmpty ? "Download" : last
    }

    private static func uniqueDestination(named filename: String) throws -> URL {
        let fm = FileManager.default
        #if os(macOS)
        let directory = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appending(path: "Downloads")
        #else
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let directory = docs.appending(path: "Downloads")
        #endif
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        var target = directory.appending(path: filename)
        if !fm.fileExists(atPath: target.path) {
            return target
        }

        let ext = target.pathExtension
        let stem = target.deletingPathExtension().lastPathComponent
        for counter in 1...999 {
            let nextName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            target = directory.appending(path: nextName)
            if !fm.fileExists(atPath: target.path) {
                return target
            }
        }
        return directory.appending(path: "\(UUID().uuidString)-\(filename)")
    }

    private static func cookie(_ cookie: HTTPCookie, matches url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        if cookie.isSecure && url.scheme?.lowercased() != "https" { return false }
        let domain = cookie.domain.lowercased()
        let hostMatches = domain.hasPrefix(".")
            ? (host == String(domain.dropFirst()) || host.hasSuffix(domain))
            : (host == domain)
        guard hostMatches else { return false }
        let path = url.path.isEmpty ? "/" : url.path
        return path.hasPrefix(cookie.path)
    }
}
