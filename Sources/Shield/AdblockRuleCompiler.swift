import Foundation

/// Compiles Adblock Plus / uBlock Origin filter syntax into WebKit WKContentRuleList JSON
/// plus domain-indexed cosmetic CSS selectors. Malformed or unsupported rules are skipped safely.
enum AdblockRuleCompiler {
    /// WebKit enforces a hard limit of 150,000 rules per content rule list; keep a safe headroom.
    /// The built-in lists hold about 120,000 network rules. A lower cap silently dropped every
    /// list after EasyList, including all of EasyPrivacy's trackers.
    private static let maxWebKitRules = 140_000
    private static let maxGlobalCosmeticSelectors = 350

    struct CompilationOutput: Sendable {
        let snapshot: CompiledFilterSnapshot
    }

    /// Bundled offline baseline rules so first launch has immediate ad/tracker protection in <15ms.
    static let bundledBaselineRules = """
    ! Ren Shield Bundled Baseline (Ads + Trackers + Cosmetic)
    ||doubleclick.net^$third-party
    ||googlesyndication.com^$third-party
    ||googleadservices.com^$third-party
    ||google-analytics.com^$third-party
    ||googletagmanager.com^$third-party
    ||adservice.google.com^$third-party
    ||adnxs.com^$third-party
    ||amazon-adsystem.com^$third-party
    ||criteo.com^$third-party
    ||criteo.net^$third-party
    ||taboola.com^$third-party
    ||outbrain.com^$third-party
    ||pubmatic.com^$third-party
    ||rubiconproject.com^$third-party
    ||openx.net^$third-party
    ||casalemedia.com^$third-party
    ||advertising.com^$third-party
    ||adform.net^$third-party
    ||adsrvr.org^$third-party
    ||quantserve.com^$third-party
    ||scorecardresearch.com^$third-party
    ||hotjar.com^$third-party
    ||fullstory.com^$third-party
    ||clarity.ms^$third-party
    ||mixpanel.com^$third-party
    ||segment.io^$third-party
    ||amplitude.com^$third-party
    ||chartbeat.com^$third-party
    ||newrelic.com^$third-party
    ||sentry-cdn.com^$third-party
    ||facebook.net/en_US/fbevents.js$third-party
    ||connect.facebook.net^$third-party
    ||ads-twitter.com^$third-party
    ||static.ads-twitter.com^$third-party
    ||analytics.tiktok.com^$third-party
    ||ads.linkedin.com^$third-party
    ||snap.licdn.com^$third-party
    ||bat.bing.com^$third-party
    ||pixel.advertising.com^$third-party
    ||zedo.com^$third-party
    ||mgid.com^$third-party
    ||revcontent.com^$third-party
    ||yieldmo.com^$third-party
    ||sharethrough.com^$third-party
    ||teads.tv^$third-party
    ||moatads.com^$third-party
    ||doubleverify.com^$third-party
    ||iasds01.com^$third-party
    ##.adsbygoogle
    ##ins.adsbygoogle
    ##[id^="google_ads_iframe"]
    ##[id^="div-gpt-ad"]
    ##.ad-banner
    ##.ad-container
    ##.ad-slot
    ##.ad-wrapper
    ##.sponsored-content
    ##.outbrain-widget
    ##.taboola-container
    ##[data-ad-slot]
    """

    static func compile(
        sources: [(text: String, category: ShieldBlockCategory)],
        customRules: String,
        pausedDomains: Set<String>,
        whitelistedMediaSelectors: Set<String> = [],
        whitelistedMediaHosts: Set<String> = []
    ) -> CompilationOutput {
        var webkitRules: [[String: Any]] = []
        var exceptionRules: [[String: Any]] = []
        var globalCosmetics: [String] = []
        var globalCosmeticSet = Set<String>()
        var domainCosmetics: [String: [String]] = [:]
        var trackerDomains = Set<String>()
        var adDomains = Set<String>()
        var seenNetworkPatterns = Set<String>()

        let normalizedPaused = pausedDomains
            .map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()

        let excludedSelectors = whitelistedMediaSelectors.union([
            "[data-testid=\"placementTracking\"]",
            "[data-testid='placementTracking']"
        ])

        var allInputs = [(text: bundledBaselineRules, category: ShieldBlockCategory.ad)]
        // The user's own rules come before the lists, so the rule cap can never drop them.
        if !customRules.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            allInputs.append((text: customRules, category: .ad))
        }
        allInputs.append(contentsOf: sources)

        for input in allInputs {
            input.text.enumerateLines { rawLine, stop in
                if webkitRules.count + exceptionRules.count >= maxWebKitRules {
                    stop = true
                    return
                }
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty, !line.hasPrefix("!"), !line.hasPrefix("[") else { return }

                // Skip procedural / scriptlet / extended rules unsupported by pure CSS
                if line.contains("##+") || line.contains("#@#") || line.contains("#?#") || line.contains(":has(") || line.contains(":style(") {
                    return
                }

                // Cosmetic hiding rule: [domains]##selector
                if let range = line.range(of: "##") {
                    let domainPart = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let selector = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    guard isValidCSSSelector(selector),
                          !excludedSelectors.contains(selector),
                          !selector.localizedCaseInsensitiveContains("placementTracking") else { return }

                    if domainPart.isEmpty {
                        if globalCosmetics.count < maxGlobalCosmeticSelectors && globalCosmeticSet.insert(selector).inserted {
                            globalCosmetics.append(selector)
                        }
                    } else {
                        for rawDomain in domainPart.split(separator: ",") {
                            let d = rawDomain.trimmingCharacters(in: .whitespaces).lowercased()
                            guard !d.isEmpty, !d.hasPrefix("~") else { continue }
                            if (domainCosmetics[d]?.count ?? 0) < 120 {
                                domainCosmetics[d, default: []].append(selector)
                            }
                        }
                    }
                    return
                }

                // Network rule (block or @@exception)
                let isException = line.hasPrefix("@@")
                let ruleBody = isException ? String(line.dropFirst(2)) : line

                guard let compiled = compileNetworkRule(
                    ruleBody,
                    isException: isException,
                    category: input.category,
                    seenPatterns: &seenNetworkPatterns,
                    adDomains: &adDomains,
                    trackerDomains: &trackerDomains
                ) else { return }

                if isException {
                    exceptionRules.append(compiled)
                } else {
                    webkitRules.append(compiled)
                }
            }
        }

        // Exception rules must appear AFTER block rules so `ignore-previous-rules` overrides them.
        var finalRules = webkitRules
        finalRules.append(contentsOf: exceptionRules)

        // Add per-media-host whitelist exceptions (e.g. CDN / video hosts allowed via blank media card button).
        let safeMediaHosts = whitelistedMediaHosts
            .union(["twimg.com", "video.twimg.com", "pbs.twimg.com"])
            .map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { isASCIIHost($0) }
            .sorted()
        for host in safeMediaHosts {
            finalRules.append([
                "trigger": [
                    "url-filter": "^https?://([a-z0-9-]+\\.)*\(escapeRegex(host))[/:]"
                ],
                "action": ["type": "ignore-previous-rules"]
            ])
        }

        // Preserve X.com SPA bootstrap endpoints that EasyPrivacy blocks and can stall initial page loads.
        // WebKit rejects a whole list over one filter containing "|", so each endpoint gets its own rule.
        for endpoint in ["app_context", "user_flow"] {
            finalRules.append([
                "trigger": [
                    "url-filter": "^https?://([a-z0-9-]+\\.)*x\\.com/(i/api/)?1\\.1/graphql/\(endpoint)\\.json"
                ],
                "action": ["type": "ignore-previous-rules"]
            ])
        }

        // Add per-domain allowlist bypass rule at the very end so paused sites bypass all blocking.
        if !normalizedPaused.isEmpty {
            let allowRule: [String: Any] = [
                "trigger": [
                    "url-filter": ".*",
                    "if-top-url": normalizedPaused.map { "^https?://([a-z0-9-]+\\.)*\(escapeRegex($0))[/:]" }
                ],
                "action": ["type": "ignore-previous-rules"]
            ]
            finalRules.append(allowRule)
        }

        // Ensure valid non-empty JSON array for WKContentRuleListStore.
        let jsonString: String
        if let data = try? JSONSerialization.data(withJSONObject: finalRules, options: []),
           let encoded = String(data: data, encoding: .utf8) {
            jsonString = encoded
        } else {
            jsonString = "[]"
        }

        let snapshot = CompiledFilterSnapshot(
            version: CompiledFilterSnapshot.currentVersion,
            compiledAt: Date(),
            contentRuleListJSON: jsonString,
            networkRuleCount: finalRules.count,
            globalCosmeticSelectors: globalCosmetics,
            domainCosmeticSelectors: domainCosmetics,
            trackerDomains: Array(trackerDomains.prefix(1500)),
            adDomains: Array(adDomains.prefix(1500))
        )
        return CompilationOutput(snapshot: snapshot)
    }

    private static func compileNetworkRule(
        _ body: String,
        isException: Bool,
        category: ShieldBlockCategory,
        seenPatterns: inout Set<String>,
        adDomains: inout Set<String>,
        trackerDomains: inout Set<String>
    ) -> [String: Any]? {
        // Split pattern and $options
        let patternPart: String
        let optionsPart: String?
        if let dollarIdx = body.lastIndex(of: "$") {
            patternPart = String(body[..<dollarIdx])
            optionsPart = String(body[body.index(after: dollarIdx)...])
        } else {
            patternPart = body
            optionsPart = nil
        }

        guard patternPart.count >= 4, patternPart.count <= 180 else { return nil }
        // Skip raw /regex/ rules to prevent WebKit regex-compilation rejections
        if patternPart.hasPrefix("/") && patternPart.hasSuffix("/") { return nil }

        // Parse options
        var loadTypes: [String] = []
        var resourceTypes: [String] = []
        var ifDomains: [String] = []
        var unlessDomains: [String] = []
        var excludedResourceTypes = Set<String>()
        var isDomainScoped = false

        // An option that can't be expressed drops the rule. Ignoring it would widen the rule: a
        // "$generichide" exception, for one, would allow every request to that host.
        if let optionsPart {
            for rawOpt in optionsPart.split(separator: ",") {
                let opt = rawOpt.trimmingCharacters(in: .whitespaces).lowercased()
                switch opt {
                case "third-party", "3p":
                    loadTypes = ["third-party"]
                case "~third-party", "first-party", "1p":
                    loadTypes = ["first-party"]
                case "important", "match-case", "document", "doc", "all":
                    break
                default:
                    if let type = webKitResourceType(opt) {
                        resourceTypes.append(type)
                    } else if opt.hasPrefix("~"), let type = webKitResourceType(String(opt.dropFirst())) {
                        excludedResourceTypes.insert(type)
                    } else if opt.hasPrefix("domain=") || opt.hasPrefix("from=") {
                        let domains = opt.drop { $0 != "=" }.dropFirst().split(separator: "|")
                        if domains.contains(where: { !$0.hasPrefix("~") }) { isDomainScoped = true }
                        for d in domains {
                            let str = String(d)
                            guard isASCIIHost(str.hasPrefix("~") ? String(str.dropFirst()) : str) else { continue }
                            if str.hasPrefix("~") {
                                unlessDomains.append("*" + String(str.dropFirst()))
                            } else {
                                ifDomains.append("*" + str)
                            }
                        }
                    } else {
                        return nil
                    }
                }
            }
        }

        // Every listed site was unusable (e.g. "google.*"), so the rule would apply everywhere.
        if isDomainScoped && ifDomains.isEmpty { return nil }
        if resourceTypes.isEmpty && !excludedResourceTypes.isEmpty {
            resourceTypes = allSubresourceTypes.filter { !excludedResourceTypes.contains($0) }
        }

        // Convert ABP pattern to WebKit-safe ASCII regex
        guard let regex = abpPatternToWebKitRegex(patternPart, extractedHost: { host in
            guard !isException else { return }
            if category == .tracker {
                trackerDomains.insert(host)
            } else {
                adDomains.insert(host)
            }
        }) else { return nil }

        let dedupeKey = "\(isException ? "E" : "B")|\(regex)|\(loadTypes.joined())|\(resourceTypes.joined())|\(ifDomains.joined())|\(unlessDomains.joined())"
        guard seenPatterns.insert(dedupeKey).inserted else { return nil }

        var trigger: [String: Any] = ["url-filter": regex]
        if !loadTypes.isEmpty { trigger["load-type"] = loadTypes }
        if !resourceTypes.isEmpty { trigger["resource-type"] = Array(Set(resourceTypes)).sorted() }
        if !ifDomains.isEmpty {
            trigger["if-domain"] = ifDomains
        } else if !unlessDomains.isEmpty {
            trigger["unless-domain"] = unlessDomains
        }

        return [
            "trigger": trigger,
            "action": ["type": isException ? "ignore-previous-rules" : "block"]
        ]
    }

    private static let allSubresourceTypes = [
        "document", "font", "image", "media", "ping", "raw", "script", "style-sheet", "websocket"
    ]

    private static func webKitResourceType(_ option: String) -> String? {
        switch option {
        case "script", "image", "font", "media", "ping", "websocket": option
        case "stylesheet", "css": "style-sheet"
        case "xmlhttprequest", "xhr", "fetch": "raw"
        case "subdocument", "frame": "document"
        default: nil
        }
    }

    private static func abpPatternToWebKitRegex(_ pattern: String, extractedHost: (String) -> Void) -> String? {
        // WebKit content blocker url-filter only allows ASCII characters.
        guard pattern.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 && $0.value < 0x7F }) else {
            return nil
        }

        var working = pattern
        var prefix = ""
        if working.hasPrefix("||") {
            working.removeFirst(2)
            prefix = "^https?://([a-z0-9-]+\\.)*"
            // Extract host for telemetry classification
            let hostPart = working.prefix { $0 != "/" && $0 != "^" && $0 != "*" && $0 != "?" }
            if hostPart.contains(".") && isASCIIHost(String(hostPart)) {
                extractedHost(String(hostPart).lowercased())
            }
        } else if working.hasPrefix("|") {
            working.removeFirst(1)
            prefix = "^"
        }

        var suffix = ""
        if working.hasSuffix("|") {
            working.removeLast()
            suffix = "$"
        }

        // WebKit's url-filter parser rejects alternation (`a|b`), and one rejected rule fails the
        // whole list, so the ABP separator `^` ("separator character or end of URL") becomes a
        // character class mid-pattern and an optional group anchored at the end when trailing.
        // A trailing `^` right after a bare `||host` is always followed by `/` or `:port` in a
        // canonical URL, which keeps the common case a simple class.
        let separator = "[^a-zA-Z0-9_.%-]"
        if working.hasSuffix("^") {
            working.removeLast()
            let bareHost = prefix.hasPrefix("^https?://") && !working.isEmpty &&
                working.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
            suffix = bareHost ? "[/:]" : "(\(separator).*)?$"
        }

        guard !working.isEmpty else { return nil }

        var escaped = ""
        escaped.reserveCapacity(working.count + 16)
        for ch in working {
            switch ch {
            case "*":
                escaped.append(".*")
            case "^":
                escaped.append(separator)
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "$", "|", "\\":
                escaped.append("\\")
                escaped.append(ch)
            default:
                escaped.append(ch)
            }
        }
        return prefix + escaped + suffix
    }

    private static func isValidCSSSelector(_ selector: String) -> Bool {
        guard !selector.isEmpty, selector.count <= 140 else { return false }
        guard !selector.contains("{"), !selector.contains("}"), !selector.contains(";"),
              !selector.contains("\\"), !selector.contains("/*") else { return false }
        return selector.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 && $0.value < 0x7F }
    }

    private static func isASCIIHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 128 else { return false }
        return host.unicodeScalars.allSatisfy {
            ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") ||
            ($0 >= "0" && $0 <= "9") || $0 == "." || $0 == "-"
        }
    }

    private static func escapeRegex(_ literal: String) -> String {
        var out = ""
        for ch in literal {
            if ".+?^$()[]{}|\\*".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
