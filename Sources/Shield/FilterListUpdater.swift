import Foundation

/// Background actor responsible for offline-first filter list fetching (ETag / If-Modified-Since),
/// raw list disk caching, and binary CompiledFilterSnapshot persistence. Never touches the main thread.
actor FilterListUpdater {
    private let cacheDirectory: URL
    private let listsDirectory: URL
    private let snapshotURL: URL
    private let refreshInterval: TimeInterval = 24 * 60 * 60 // 24 hours

    init() {
        let base = URL.applicationSupportDirectory.appending(path: "Ren/ShieldCache")
        cacheDirectory = base
        listsDirectory = base.appending(path: "lists")
        snapshotURL = base.appending(path: "snapshot.plist")
    }

    func loadCachedSnapshot() -> CompiledFilterSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? PropertyListDecoder().decode(CompiledFilterSnapshot.self, from: data),
              snapshot.version == CompiledFilterSnapshot.currentVersion else {
            return nil
        }
        return snapshot
    }

    func saveSnapshot(_ snapshot: CompiledFilterSnapshot) {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(snapshot)
            try data.write(to: snapshotURL, options: .atomic)
        } catch {
            // Non-fatal: next cold start will recompile from cached lists or baseline.
        }
    }

    /// Recompiles immediately from locally cached list files + bundled baseline + custom rules (offline).
    func compileFromLocalCache(
        sources: [FilterListSource],
        customRules: String,
        pausedDomains: Set<String>,
        whitelistedMediaSelectors: Set<String> = [],
        whitelistedMediaHosts: Set<String> = []
    ) -> CompiledFilterSnapshot {
        var rawInputs: [(text: String, category: ShieldBlockCategory)] = []
        for source in sources where source.enabled {
            let fileURL = listFileURL(for: source.id)
            if let text = try? String(contentsOf: fileURL, encoding: .utf8), !text.isEmpty {
                rawInputs.append((text: text, category: source.category))
            }
        }
        let output = AdblockRuleCompiler.compile(
            sources: rawInputs,
            customRules: customRules,
            pausedDomains: pausedDomains,
            whitelistedMediaSelectors: whitelistedMediaSelectors,
            whitelistedMediaHosts: whitelistedMediaHosts
        )
        saveSnapshot(output.snapshot)
        return output.snapshot
    }

    /// Downloads stale enabled lists using ETag / If-Modified-Since, persists updated raw files,
    /// and returns updated FilterListSource metadata + newly compiled snapshot if anything changed.
    func refreshIfNeeded(
        sources: [FilterListSource],
        customRules: String,
        pausedDomains: Set<String>,
        whitelistedMediaSelectors: Set<String> = [],
        whitelistedMediaHosts: Set<String> = [],
        force: Bool = false
    ) async -> (sources: [FilterListSource], snapshot: CompiledFilterSnapshot?, didChange: Bool) {
        try? FileManager.default.createDirectory(at: listsDirectory, withIntermediateDirectories: true)

        var updatedSources = sources
        var anyDownloaded = false
        let now = Date()

        for index in updatedSources.indices {
            let source = updatedSources[index]
            guard source.enabled else { continue }
            let localFile = listFileURL(for: source.id)
            let hasLocalFile = FileManager.default.fileExists(atPath: localFile.path)
            if !force, hasLocalFile, let last = source.lastUpdated, now.timeIntervalSince(last) < refreshInterval {
                continue
            }

            if let fetchResult = await fetchList(source) {
                switch fetchResult {
                case .notModified:
                    updatedSources[index].lastUpdated = now
                case .downloaded(let text, let etag, let lastModified):
                    try? Data(text.utf8).write(to: localFile, options: .atomic)
                    updatedSources[index].etag = etag
                    updatedSources[index].lastModified = lastModified
                    updatedSources[index].lastUpdated = now
                    updatedSources[index].ruleCount = text.split(whereSeparator: \.isNewline).count
                    anyDownloaded = true
                }
            }
        }

        guard anyDownloaded || force else {
            return (updatedSources, nil, false)
        }

        let snapshot = compileFromLocalCache(
            sources: updatedSources,
            customRules: customRules,
            pausedDomains: pausedDomains,
            whitelistedMediaSelectors: whitelistedMediaSelectors,
            whitelistedMediaHosts: whitelistedMediaHosts
        )
        return (updatedSources, snapshot, true)
    }

    private enum FetchOutcome {
        case notModified
        case downloaded(text: String, etag: String?, lastModified: String?)
    }

    private func fetchList(_ source: FilterListSource) async -> FetchOutcome? {
        var request = URLRequest(url: source.url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag = source.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastMod = source.lastModified {
            request.setValue(lastMod, forHTTPHeaderField: "If-Modified-Since")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 304 {
                return .notModified
            }
            guard (200..<300).contains(http.statusCode),
                  data.count <= 16 * 1024 * 1024,
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return .downloaded(
                text: text,
                etag: http.value(forHTTPHeaderField: "ETag"),
                lastModified: http.value(forHTTPHeaderField: "Last-Modified")
            )
        } catch {
            return nil
        }
    }

    private func listFileURL(for id: String) -> URL {
        let safe = id.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return listsDirectory.appending(path: "\(safe).txt")
    }
}
