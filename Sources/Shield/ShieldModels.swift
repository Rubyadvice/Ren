import Foundation
import Observation

enum ShieldBlockCategory: String, Codable, Sendable {
    case ad = "Ads"
    case tracker = "Trackers"
    case cosmetic = "Cosmetic"
}

struct FilterListSource: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var name: String
    var url: URL
    var category: ShieldBlockCategory
    var enabled: Bool
    var isBuiltIn: Bool
    var etag: String?
    var lastModified: String?
    var lastUpdated: Date?
    var ruleCount: Int = 0

    static let defaults: [FilterListSource] = [
        FilterListSource(
            id: "easylist",
            name: "EasyList (Ads)",
            url: URL(string: "https://easylist.to/easylist/easylist.txt")!,
            category: .ad,
            enabled: true,
            isBuiltIn: true
        ),
        FilterListSource(
            id: "easyprivacy",
            name: "EasyPrivacy (Trackers)",
            url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!,
            category: .tracker,
            enabled: true,
            isBuiltIn: true
        ),
        FilterListSource(
            id: "easylist-cookie",
            name: "EasyList Cookie Notices",
            url: URL(string: "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt")!,
            category: .cosmetic,
            enabled: true,
            isBuiltIn: true
        ),
        FilterListSource(
            id: "ublock-filters",
            name: "uBlock Origin Filters",
            url: URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt")!,
            category: .ad,
            enabled: true,
            isBuiltIn: true
        ),
    ]
}

/// Serialized snapshot persisted to disk for <50ms cold-start initialization without reparsing raw text lists.
struct CompiledFilterSnapshot: Codable, Sendable {
    let version: Int
    let compiledAt: Date
    /// Empty in a snapshot read back from disk; see `FilterListUpdater.loadRuleListJSON()`.
    var contentRuleListJSON: String
    let networkRuleCount: Int
    let globalCosmeticSelectors: [String]
    let domainCosmeticSelectors: [String: [String]]
    let trackerDomains: [String]
    let adDomains: [String]

    static let currentVersion = 8
}

struct BlockedEvent: Identifiable, Equatable, Sendable {
    let id = UUID()
    let host: String
    let category: ShieldBlockCategory
    let timestamp: Date
}

@MainActor
@Observable
final class TabShieldTelemetry {
    private(set) var adsBlocked: Int = 0
    private(set) var trackersBlocked: Int = 0
    private(set) var cosmeticHidden: Int = 0
    private(set) var recentEvents: [BlockedEvent] = []

    var totalBlocked: Int { adsBlocked + trackersBlocked + cosmeticHidden }

    func reset() {
        adsBlocked = 0
        trackersBlocked = 0
        cosmeticHidden = 0
        recentEvents.removeAll()
    }

    func record(host: String, category: ShieldBlockCategory, count: Int = 1) {
        switch category {
        case .ad: adsBlocked += count
        case .tracker: trackersBlocked += count
        case .cosmetic: cosmeticHidden += count
        }
        guard !host.isEmpty else { return }
        recentEvents.insert(BlockedEvent(host: host, category: category, timestamp: Date()), at: 0)
        if recentEvents.count > 40 {
            recentEvents.removeLast(recentEvents.count - 40)
        }
    }
}
