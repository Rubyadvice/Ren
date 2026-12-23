import Foundation
import Observation
import WebKit

/// Shared adblocking & tracker-protection engine across all tabs and windows.
/// Owns the compiled WKContentRuleList, offline binary snapshot, cosmetic CSS lookup,
/// custom filter lists/rules, and per-domain allowlist.
@MainActor
@Observable
final class ShieldEngine {
    static let shared = ShieldEngine()
    static let world = WKContentWorld.world(name: "Ren Shield")
    static let telemetryMessageName = "renShieldTelemetry"

    private static let ruleListID = "RenShieldCompiled-v2"

    private(set) var activeRuleList: WKContentRuleList?
    private(set) var ruleGeneration: Int = 0
    private(set) var compiledRuleCount: Int = 0
    private(set) var isUpdatingLists = false
    private(set) var lastUpdatedAt: Date?
    private(set) var coldStartMilliseconds: Int = 0

    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "shieldEnabled")
            ruleGeneration &+= 1
        }
    }
    var sponsorBlockEnabled: Bool {
        didSet {
            defaults.set(sponsorBlockEnabled, forKey: "shieldSponsorBlockEnabled")
            ruleGeneration &+= 1
        }
    }
    private(set) var filterLists: [FilterListSource]
    var customRules: String {
        didSet { defaults.set(customRules, forKey: "shieldCustomRules") }
    }
    private(set) var pausedDomains: Set<String>
    private(set) var whitelistedMediaSelectors: Set<String>
    private(set) var whitelistedMediaHosts: Set<String>

    private var snapshot: CompiledFilterSnapshot?
    private var trackerDomainSet: Set<String> = []
    private var adDomainSet: Set<String> = []
    private let updater = FilterListUpdater()
    private let defaults = UserDefaults.standard
    private var bootstrapStarted = false
    private var compileTask: Task<Void, Never>?

    private init() {
        enabled = defaults.object(forKey: "shieldEnabled") as? Bool ?? true
        sponsorBlockEnabled = defaults.object(forKey: "shieldSponsorBlockEnabled") as? Bool ?? true
        customRules = defaults.string(forKey: "shieldCustomRules") ?? ""
        pausedDomains = Set(defaults.stringArray(forKey: "shieldPausedDomains") ?? [])
        whitelistedMediaSelectors = Set(defaults.stringArray(forKey: "shieldWhitelistedMediaSelectors") ?? [])
        whitelistedMediaHosts = Set(defaults.stringArray(forKey: "shieldWhitelistedMediaHosts") ?? [])
        if let data = defaults.data(forKey: "shieldFilterLists"),
           let decoded = try? JSONDecoder().decode([FilterListSource].self, from: data),
           !decoded.isEmpty {
            filterLists = decoded
        } else {
            filterLists = FilterListSource.defaults
        }
    }

    func startIfNeeded() {
        guard !bootstrapStarted else { return }
        bootstrapStarted = true
        let start = CFAbsoluteTimeGetCurrent()

        Task {
            // 1. Fast-path: load precompiled WebKit bytecode from WKContentRuleListStore (<15ms).
            if let store = WKContentRuleListStore.default(),
               let existing = try? await store.contentRuleList(forIdentifier: Self.ruleListID) {
                activeRuleList = existing
                ruleGeneration &+= 1
            }

            // 2. Load serialized snapshot from disk off the main thread.
            var cached = await updater.loadCachedSnapshot()
            if cached != nil, activeRuleList == nil {
                // WebKit has no compiled copy: rebuild from the saved source, or from the lists.
                if let json = await updater.loadRuleListJSON() {
                    cached?.contentRuleListJSON = json
                } else {
                    cached = nil
                }
            }
            if let cached {
                applySnapshotMetadata(cached)
                coldStartMilliseconds = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded()))
                if activeRuleList == nil {
                    await compileIntoWebKit(cached)
                }
            } else {
                // First-ever launch: compile bundled baseline off the main thread immediately.
                let baseline = await updater.compileFromLocalCache(
                    sources: filterLists,
                    customRules: customRules,
                    pausedDomains: pausedDomains,
                    whitelistedMediaSelectors: whitelistedMediaSelectors,
                    whitelistedMediaHosts: whitelistedMediaHosts
                )
                applySnapshotMetadata(baseline)
                await compileIntoWebKit(baseline)
                coldStartMilliseconds = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded()))
            }

            // 3. Background ETag-aware refresh of EasyList / EasyPrivacy / uAssets (non-blocking).
            await refreshLists(force: false)
        }
    }

    func isPaused(host: String?) -> Bool {
        guard let normalized = normalizeHost(host) else { return false }
        return pausedDomains.contains(normalized)
    }

    func togglePause(for host: String?) {
        guard let normalized = normalizeHost(host) else { return }
        if pausedDomains.contains(normalized) {
            pausedDomains.remove(normalized)
        } else {
            pausedDomains.insert(normalized)
        }
        defaults.set(Array(pausedDomains).sorted(), forKey: "shieldPausedDomains")
        recompileFromLocalCache()
    }

    func togglePauseAndApply(for host: String?) async {
        guard let normalized = normalizeHost(host) else { return }
        if pausedDomains.contains(normalized) {
            pausedDomains.remove(normalized)
        } else {
            pausedDomains.insert(normalized)
        }
        defaults.set(Array(pausedDomains).sorted(), forKey: "shieldPausedDomains")
        await recompileAndInstallNow()
    }

    func whitelistMediaCard(siteHost: String?, mediaHost: String?, selector: String?) async {
        var changed = false
        if let mediaHost = normalizeHost(mediaHost), !whitelistedMediaHosts.contains(mediaHost) {
            whitelistedMediaHosts.insert(mediaHost)
            defaults.set(Array(whitelistedMediaHosts).sorted(), forKey: "shieldWhitelistedMediaHosts")
            changed = true
        }
        if let selector = selector?.trimmingCharacters(in: .whitespacesAndNewlines),
           !selector.isEmpty, !whitelistedMediaSelectors.contains(selector) {
            whitelistedMediaSelectors.insert(selector)
            defaults.set(Array(whitelistedMediaSelectors).sorted(), forKey: "shieldWhitelistedMediaSelectors")
            changed = true
        }
        // If neither a specific mediaHost nor selector was reported, whitelist the site itself so media always loads.
        if !changed, let site = normalizeHost(siteHost), !pausedDomains.contains(site) {
            pausedDomains.insert(site)
            defaults.set(Array(pausedDomains).sorted(), forKey: "shieldPausedDomains")
            changed = true
        }
        if changed {
            await recompileAndInstallNow()
        }
    }

    func removeWhitelistedMediaHost(_ host: String) {
        whitelistedMediaHosts.remove(host)
        defaults.set(Array(whitelistedMediaHosts).sorted(), forKey: "shieldWhitelistedMediaHosts")
        recompileFromLocalCache()
    }

    func setListEnabled(_ id: String, enabled: Bool) {
        guard let idx = filterLists.firstIndex(where: { $0.id == id }) else { return }
        filterLists[idx].enabled = enabled
        saveFilterLists()
        recompileFromLocalCache()
    }

    func addCustomList(name: String, urlString: String) -> Bool {
        guard let url = BrowserLibrary.webURL(urlString) else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = FilterListSource(
            id: "custom-\(UUID().uuidString.prefix(8))",
            name: trimmed.isEmpty ? (url.host() ?? "Custom List") : trimmed,
            url: url,
            category: .ad,
            enabled: true,
            isBuiltIn: false
        )
        filterLists.append(source)
        saveFilterLists()
        Task { await refreshLists(force: true) }
        return true
    }

    func removeCustomList(_ id: String) {
        filterLists.removeAll { $0.id == id && !$0.isBuiltIn }
        saveFilterLists()
        recompileFromLocalCache()
    }

    func applyCustomRules() {
        recompileFromLocalCache()
    }

    func refreshLists(force: Bool) async {
        guard !isUpdatingLists else { return }
        isUpdatingLists = true
        defer { isUpdatingLists = false }

        let result = await updater.refreshIfNeeded(
            sources: filterLists,
            customRules: customRules,
            pausedDomains: pausedDomains,
            whitelistedMediaSelectors: whitelistedMediaSelectors,
            whitelistedMediaHosts: whitelistedMediaHosts,
            force: force
        )
        filterLists = result.sources
        saveFilterLists()
        if let newSnapshot = result.snapshot {
            applySnapshotMetadata(newSnapshot)
            await compileIntoWebKit(newSnapshot)
        }
    }

    /// Returns lightweight CSS to collapse empty ad containers for `host` (empty if paused or disabled).
    func cosmeticStylesheet(forHost rawHost: String?) -> String {
        guard enabled, let snapshot, !isPaused(host: rawHost) else { return "" }
        var selectors = snapshot.globalCosmeticSelectors
        if let host = normalizeHost(rawHost) {
            // Walk exact host and parent registrable domains (e.g. "m.example.com" -> "example.com")
            let parts = host.split(separator: ".")
            for start in 0..<max(1, parts.count - 1) {
                let candidate = parts[start...].joined(separator: ".")
                if let specific = snapshot.domainCosmeticSelectors[candidate] {
                    selectors.append(contentsOf: specific)
                }
            }
        }
        guard !selectors.isEmpty else { return "" }
        // Chunk selectors in groups of 80 so CSS parser stays fast and resilient.
        var rules: [String] = []
        var idx = 0
        while idx < selectors.count {
            let end = min(idx + 80, selectors.count)
            let group = selectors[idx..<end].joined(separator: ",")
            rules.append("\(group){display:none!important;visibility:hidden!important;height:0!important;min-height:0!important;}")
            idx = end
        }
        return rules.joined(separator: "\n")
    }

    func classifyBlockedHost(_ rawHost: String) -> ShieldBlockCategory {
        let host = rawHost.lowercased()
        var candidate = host[...]
        while true {
            if trackerDomainSet.contains(String(candidate)) { return .tracker }
            guard let dot = candidate.firstIndex(of: ".") else { return .ad }
            candidate = candidate[candidate.index(after: dot)...]
        }
    }

    /// Script injected into `ShieldEngine.world` to apply cosmetic CSS cleanly and report blocked requests.
    static var telemetryUserScript: WKUserScript {
        WKUserScript(
            source: telemetryScriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        )
    }

    static let injectCosmeticCSSScript = """
        const id = '__ren_shield_cosmetic';
        let style = document.getElementById(id);
        if (!css) {
            if (style) style.remove();
            return 0;
        }
        if (!style) {
            style = document.createElement('style');
            style.id = id;
            (document.head || document.documentElement).appendChild(style);
        }
        // Runs at commit and again when loading finishes. Rewriting the same text restyles the page.
        if (style.textContent !== css) style.textContent = css;
        return 1;
        """

    private static let telemetryScriptSource = """
        (() => {
            if (location.protocol !== 'http:' && location.protocol !== 'https:') return;
            const post = payload => {
                try {
                    window.webkit?.messageHandlers?.renShieldTelemetry?.postMessage(payload);
                } catch (_) {}
            };
            const reported = new Set();
            const reportBlocked = urlStr => {
                try {
                    const u = new URL(urlStr, location.href);
                    if (u.hostname === location.hostname) return;
                    if (reported.has(u.hostname)) return;
                    reported.add(u.hostname);
                    post({ type: 'network', host: u.hostname });
                } catch (_) {}
            };

            // Detect blocked external scripts/images/iframes without touching page network stack.
            window.addEventListener('error', e => {
                const target = e.target;
                if (!target || target === window) return;
                const src = target.src || target.href;
                if (typeof src === 'string' && src.startsWith('http')) {
                    reportBlocked(src);
                }
            }, true);

            // Report zero-transfer blocked third-party entries observed by PerformanceObserver.
            const blockedMediaHosts = new Set();
            if (typeof PerformanceObserver !== 'undefined') {
                try {
                    const po = new PerformanceObserver(list => {
                        for (const entry of list.getEntries()) {
                            if (entry.transferSize === 0 && entry.decodedBodySize === 0 && entry.duration < 35 && entry.name.startsWith('http')) {
                                reportBlocked(entry.name);
                                try {
                                    const u = new URL(entry.name);
                                    if (u.hostname !== location.hostname) blockedMediaHosts.add(u.hostname);
                                } catch (_) {}
                            }
                        }
                    });
                    po.observe({ type: 'resource', buffered: true });
                } catch (_) {}
            }

            // Detect blank / blocked media cards and offer an inline "Add to Whitelist" pill button.
            const attachWhitelistPill = (container, mediaHost, selectorHint) => {
                if (!(container instanceof HTMLElement) || container.dataset.renWhitelistPill === '1') return;
                container.dataset.renWhitelistPill = '1';
                const style = getComputedStyle(container);
                if (style.position === 'static') container.style.position = 'relative';

                const pill = document.createElement('div');
                pill.className = '__ren_shield_whitelist_pill';
                Object.assign(pill.style, {
                    position: 'absolute', left: '50%', top: '50%', transform: 'translate(-50%, -50%)',
                    zIndex: '20', display: 'flex', alignItems: 'center', gap: '8px',
                    padding: '7px 12px', borderRadius: '999px',
                    background: 'rgba(20, 22, 28, 0.84)', color: '#f8fafc',
                    border: '1px solid rgba(255,255,255,0.16)',
                    backdropFilter: 'blur(12px)', WebkitBackdropFilter: 'blur(12px)',
                    fontFamily: '-apple-system, BlinkMacSystemFont, sans-serif', fontSize: '12px',
                    boxShadow: '0 8px 24px rgba(0,0,0,0.22)'
                });

                const label = document.createElement('span');
                label.textContent = 'Media hidden by Shield';
                label.style.opacity = '0.82';

                const btn = document.createElement('button');
                btn.type = 'button';
                btn.textContent = 'Add to Whitelist';
                Object.assign(btn.style, {
                    background: '#0a84ff', color: '#fff', border: 'none', borderRadius: '999px',
                    padding: '4px 10px', fontSize: '11.5px', fontWeight: '600', cursor: 'pointer'
                });
                btn.addEventListener('click', e => {
                    e.preventDefault();
                    e.stopPropagation();
                    btn.textContent = 'Whitelisting…';
                    btn.disabled = true;
                    post({
                        type: 'whitelistMedia',
                        siteHost: location.hostname,
                        mediaHost: mediaHost || Array.from(blockedMediaHosts)[0] || '',
                        selector: selectorHint || ''
                    });
                });

                pill.appendChild(label);
                pill.appendChild(btn);
                container.appendChild(pill);
            };

            const hasWorkingMedia = el => {
                const imgs = el.querySelectorAll('img');
                for (let i = 0; i < imgs.length; i++) {
                    const img = imgs[i];
                    const st = getComputedStyle(img);
                    if (st.display !== 'none' && st.visibility !== 'hidden' && img.naturalWidth > 0) return true;
                }
                const videos = el.querySelectorAll('video');
                for (let i = 0; i < videos.length; i++) {
                    const v = videos[i];
                    const st = getComputedStyle(v);
                    if (st.display !== 'none' && st.visibility !== 'hidden' &&
                        (v.readyState >= 1 || v.videoWidth > 0 || v.poster || v.src || v.querySelector('source'))) {
                        return true;
                    }
                }
                if (el.querySelector('canvas')) return true;
                // X.com and many sites render photos via CSS background-image on a child div.
                const divs = el.querySelectorAll('div');
                for (let i = 0; i < divs.length && i < 24; i++) {
                    const bg = getComputedStyle(divs[i]).backgroundImage;
                    if (bg && bg !== 'none' && bg.includes('url(')) return true;
                }
                return false;
            };

            const scanBlankMediaCards = () => {
                const shieldActive = !!document.getElementById('__ren_shield_cosmetic') || blockedMediaHosts.size > 0;
                const candidates = document.querySelectorAll(
                    '[data-testid="card.wrapper"], [data-testid="videoPlayer"], [data-testid="tweetPhoto"], [data-testid="media"], figure, [class*="media-card" i], [class*="embed-card" i]'
                );
                for (let i = 0; i < candidates.length && i < 80; i++) {
                    const el = candidates[i];
                    if (hasWorkingMedia(el)) {
                        const existing = el.querySelector(':scope > .__ren_shield_whitelist_pill');
                        if (existing) existing.remove();
                        el.dataset.renWhitelistPill = '';
                        continue;
                    }
                    if (!shieldActive || el.dataset.renWhitelistPill === '1') continue;
                    const rect = el.getBoundingClientRect();
                    if (rect.width < 180 || rect.height < 110) continue;

                    // Require positive evidence of a Shield block: a hidden media child or an image whose host was blocked.
                    const mediaChild = el.querySelector('iframe, video, img');
                    const childStyle = mediaChild ? getComputedStyle(mediaChild) : null;
                    const isHiddenByCSS = childStyle && (childStyle.display === 'none' || childStyle.visibility === 'hidden');

                    let brokenBlockedHost = '';
                    const img = el.querySelector('img');
                    if (img && img.complete && img.naturalWidth === 0 && img.src && img.src.startsWith('http')) {
                        try {
                            const h = new URL(img.src).hostname;
                            if (blockedMediaHosts.has(h)) brokenBlockedHost = h;
                        } catch (_) {}
                    }

                    if (isHiddenByCSS || brokenBlockedHost) {
                        let mediaHost = brokenBlockedHost;
                        const src = mediaChild && (mediaChild.src || mediaChild.currentSrc);
                        if (!mediaHost && typeof src === 'string' && src.startsWith('http')) {
                            try { mediaHost = new URL(src).hostname; } catch (_) {}
                        }
                        const testId = mediaChild?.getAttribute('data-testid');
                        const selectorHint = testId ? `[data-testid="${testId}"]` : '';
                        attachWhitelistPill(el, mediaHost, selectorHint);
                    }
                }
            };

            setTimeout(scanBlankMediaCards, 900);
            setTimeout(scanBlankMediaCards, 2400);
            if (document.body) {
                let pending = false;
                const obs = new MutationObserver(() => {
                    if (pending) return;
                    pending = true;
                    setTimeout(() => {
                        pending = false;
                        scanBlankMediaCards();
                    }, 600);
                });
                obs.observe(document.body, { childList: true, subtree: true });
            }
        })();
        """

    private func recompileFromLocalCache() {
        compileTask?.cancel()
        compileTask = Task {
            await recompileAndInstallNow()
        }
    }

    private func recompileAndInstallNow() async {
        let lists = filterLists
        let custom = customRules
        let paused = pausedDomains
        let selectors = whitelistedMediaSelectors
        let mediaHosts = whitelistedMediaHosts
        let newSnapshot = await updater.compileFromLocalCache(
            sources: lists,
            customRules: custom,
            pausedDomains: paused,
            whitelistedMediaSelectors: selectors,
            whitelistedMediaHosts: mediaHosts
        )
        applySnapshotMetadata(newSnapshot)
        await compileIntoWebKit(newSnapshot)
    }

    private func applySnapshotMetadata(_ newSnapshot: CompiledFilterSnapshot) {
        snapshot = newSnapshot
        // WebKit has its own compiled copy; don't keep over 10 MB of source in memory.
        snapshot?.contentRuleListJSON = ""
        compiledRuleCount = newSnapshot.networkRuleCount
        lastUpdatedAt = newSnapshot.compiledAt
        trackerDomainSet = Set(newSnapshot.trackerDomains)
        adDomainSet = Set(newSnapshot.adDomains)
    }

    @ObservationIgnored private var strictRules: (generation: Int, list: WKContentRuleList)?

    /// Every built-in list, without the sites and media the user has allowed in
    /// regular tabs. NightVision uses this whether or not Shield is on there.
    func strictRuleList() async -> WKContentRuleList? {
        startIfNeeded()
        let generation = ruleGeneration
        if let strictRules, strictRules.generation == generation { return strictRules.list }
        var sources = filterLists
        for index in sources.indices where sources[index].isBuiltIn { sources[index].enabled = true }
        let snapshot = await updater.compileFromLocalCache(
            sources: sources, customRules: customRules, pausedDomains: [], persist: false
        )
        guard let list = try? await WKContentRuleListStore.default()?.compileContentRuleList(
            forIdentifier: "RenShieldStrict-v1", encodedContentRuleList: snapshot.contentRuleListJSON
        ) else { return strictRules?.list }
        strictRules = (generation, list)
        return list
    }

    private func compileIntoWebKit(_ snapshot: CompiledFilterSnapshot) async {
        guard let store = WKContentRuleListStore.default() else { return }
        if let compiled = try? await store.compileContentRuleList(
            forIdentifier: Self.ruleListID,
            encodedContentRuleList: snapshot.contentRuleListJSON
        ) {
            activeRuleList = compiled
            ruleGeneration &+= 1
        }
    }

    private func saveFilterLists() {
        if let data = try? JSONEncoder().encode(filterLists) {
            defaults.set(data, forKey: "shieldFilterLists")
        }
    }

    private func normalizeHost(_ raw: String?) -> String? {
        guard var host = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}

/// Bridges isolated Shield telemetry messages from a tab's WKUserContentController to TabShieldTelemetry.
final class TabShieldMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var telemetry: TabShieldTelemetry?
    private weak var engine: ShieldEngine?
    private weak var page: WebPage?

    init(telemetry: TabShieldTelemetry, engine: ShieldEngine, page: WebPage) {
        self.telemetry = telemetry
        self.engine = engine
        self.page = page
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        Task { @MainActor [weak self] in
            guard let self, let telemetry, let engine else { return }
            if type == "network", let host = body["host"] as? String {
                let category = engine.classifyBlockedHost(host)
                telemetry.record(host: host, category: category)
            } else if type == "cosmetic", let count = body["count"] as? Int, count > 0 {
                telemetry.record(host: "Ad container", category: .cosmetic, count: count)
            } else if type == "whitelistMedia" {
                let siteHost = body["siteHost"] as? String
                let mediaHost = body["mediaHost"] as? String
                let selector = body["selector"] as? String
                await engine.whitelistMediaCard(siteHost: siteHost, mediaHost: mediaHost, selector: selector)
                _ = page?.reload()
            }
        }
    }
}
