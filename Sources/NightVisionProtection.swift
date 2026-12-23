import CryptoKit
import Foundation
import Network
import Observation
import WebKit

// MARK: - Proxy

struct NightVisionProxy: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case socks5, http
        var label: String { self == .socks5 ? "SOCKS5" : "HTTP (CONNECT)" }
    }

    var kind: Kind = .socks5
    var host = ""
    var port = 1080
    var username = ""

    var isLocal: Bool { ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()) }
    var isIPAddress: Bool { IPv4Address(host) != nil || IPv6Address(host) != nil }

    var isValid: Bool {
        guard (1...65535).contains(port), !host.isEmpty, host.count <= 253 else { return false }
        if isIPAddress { return true }
        return host.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-")
        }
    }
}

/// One proxy for every NightVision window and the AI helper. The password is kept
/// in memory only, so it has to be entered again after Ren restarts.
@MainActor
@Observable
final class NightVisionProxySettings {
    static let shared = NightVisionProxySettings()
    static let didChange = Notification.Name("RenNightVisionProxyDidChange")
    private static let key = "nightVisionProxy"

    private(set) var active: NightVisionProxy?
    private(set) var password = ""

    var needsPassword: Bool { active.map { !$0.username.isEmpty && password.isEmpty } ?? false }

    private init() {
        // A saved proxy that can't be read is kept as an invalid one, so pages stay
        // blocked instead of loading without it.
        if let data = UserDefaults.standard.data(forKey: Self.key) {
            active = (try? JSONDecoder().decode(NightVisionProxy.self, from: data)) ?? NightVisionProxy()
        }
    }

    func use(_ proxy: NightVisionProxy, password: String) {
        active = proxy
        self.password = password
        UserDefaults.standard.set(try? JSONEncoder().encode(proxy), forKey: Self.key)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func turnOff() {
        active = nil
        password = ""
        UserDefaults.standard.removeObject(forKey: Self.key)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Empty when no proxy is set. Throws when one is set but can't be used, so
    /// nothing ever falls back to a direct connection.
    func configurations() throws -> [ProxyConfiguration] {
        guard let active else { return [] }
        guard active.isValid, let port = NWEndpoint.Port(rawValue: UInt16(active.port)) else {
            throw NightVisionError.badProxy
        }
        guard !needsPassword else { throw NightVisionError.proxyPasswordNeeded }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(active.host), port: port)
        var proxy = active.kind == .socks5
            ? ProxyConfiguration(socksv5Proxy: endpoint)
            : ProxyConfiguration(httpCONNECTProxy: endpoint)
        proxy.allowFailover = false
        if !active.username.isEmpty {
            proxy.applyCredential(username: active.username, password: password)
        }
        return [proxy]
    }
}

enum NightVisionError: LocalizedError {
    case badProxy
    case proxyPasswordNeeded
    case protectionUnavailable(String)
    case helper(String)

    var errorDescription: String? {
        switch self {
        case .badProxy: "The proxy address isn’t valid. NightVision won’t connect without it."
        case .proxyPasswordNeeded: "Enter your proxy password in Proxy Settings. NightVision won’t connect without it."
        case .protectionUnavailable(let what): "\(what) couldn’t be turned on, so the page wasn’t loaded."
        case .helper(let message): message
        }
    }
}

/// Choices that trade protection for features sites can use.
@MainActor
@Observable
final class NightVisionOptions {
    static let shared = NightVisionOptions()
    static let didChange = Notification.Name("RenNightVisionOptionsDidChange")

    /// WebRTC can show sites an IP address through its own connections, so it's off
    /// unless allowed. It always stays off while a proxy is on.
    var allowsVideoCalls: Bool { didSet { save(allowsVideoCalls, "nightVisionVideoCalls") } }
    /// Also turns off WebGL and WebGPU, which describe the graphics hardware.
    var maximumProtection: Bool { didSet { save(maximumProtection, "nightVisionMaximum") } }

    private init() {
        allowsVideoCalls = UserDefaults.standard.bool(forKey: "nightVisionVideoCalls")
        maximumProtection = UserDefaults.standard.bool(forKey: "nightVisionMaximum")
    }

    private func save(_ value: Bool, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

// MARK: - Page protections

@MainActor
enum NightVisionProtection {
    /// Third-party cookies and tracking pings, on top of the filter lists.
    private static let extraRules = """
        [{"trigger":{"url-filter":".*","load-type":["third-party"]},"action":{"type":"block-cookies"}},
         {"trigger":{"url-filter":".*","resource-type":["ping"]},"action":{"type":"block"}}]
        """
    private static var extraRuleList: WKContentRuleList?

    static func ruleLists() async throws -> [WKContentRuleList] {
        if extraRuleList == nil {
            extraRuleList = try? await WKContentRuleListStore.default()?.compileContentRuleList(
                forIdentifier: "RenNightVision-v1", encodedContentRuleList: extraRules
            )
        }
        guard let extraRuleList, let trackers = await WebPerformanceBoost.trackerRuleList(),
              let shield = await ShieldEngine.shared.strictRuleList() else {
            throw NightVisionError.protectionUnavailable("Tracker blocking")
        }
        let popups = await WebPerformanceBoost.popupRuleList()
        return [extraRuleList, trackers, shield] + (popups.map { [$0] } ?? [])
    }

    static func configuration(store: WKWebsiteDataStore, rules: [WKContentRuleList]) throws -> WKWebViewConfiguration {
        let proxies = try NightVisionProxySettings.shared.configurations()
        store.proxyConfigurations = proxies
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.applicationNameForUserAgent = BrowserTab.safariUserAgentSuffix
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let options = NightVisionOptions.shared
        if !proxies.isEmpty || !options.allowsVideoCalls {
            // WebRTC uses its own UDP connections, which would go around the proxy.
            guard setFeature("PeerConnectionEnabled", false, in: configuration.preferences) else {
                throw NightVisionError.protectionUnavailable("WebRTC leak protection")
            }
        }
        if options.maximumProtection {
            guard setFeature("WebGLEnabled", false, in: configuration.preferences),
                  setFeature("WebGPUEnabled", false, in: configuration.preferences) else {
                throw NightVisionError.protectionUnavailable("Maximum Protection")
            }
        }
        // Fonts the user installed can single them out. The ones macOS includes are the same on every Mac.
        _ = setFeature("ShouldAllowUserInstalledFonts", false, in: configuration.preferences)
        apply(to: configuration.defaultWebpagePreferences)
        for rule in rules { configuration.userContentController.add(rule) }
        configuration.userContentController.addUserScript(WebPerformanceBoost.popupDismissScript)
        configuration.userContentController.addUserScript(WebPerformanceBoost.bannerDismissScript)
        return configuration
    }

    static func apply(to preferences: WKWebpagePreferences, allowHTTP: Bool = false) {
        // WebKit's own fallback screen hides the reason a page failed, so the tab shows the error.
        preferences.preferredHTTPSNavigationPolicy = allowHTTP ? .keepAsRequested : .errorOnFailure
        if #available(macOS 27.0, *) { preferences.globalPrivacyControlEnabled = true }
        // The protection Safari uses in private windows: canvas and audio readings get
        // different noise in each data store, and the real screen size is hidden.
        // WebKit has no public API for it, so check for the method first.
        let selector = NSSelectorFromString("_setNetworkConnectionIntegrityPolicy:")
        guard preferences.responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(preferences.method(for: selector), to: Setter.self)(preferences, selector, 1 << 6)
    }

    /// False if WebKit no longer has the feature flag or its private methods.
    private static func setFeature(_ name: String, _ enabled: Bool, in preferences: WKPreferences) -> Bool {
        let list = NSSelectorFromString("_features"), key = NSSelectorFromString("key")
        let setter = NSSelectorFromString("_setEnabled:forFeature:")
        guard WKPreferences.responds(to: list), preferences.responds(to: setter),
              let features = WKPreferences.perform(list)?.takeUnretainedValue() as? [NSObject],
              let feature = features.first(where: {
                  $0.responds(to: key) && $0.perform(key)?.takeUnretainedValue() as? String == name
              }) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        unsafeBitCast(preferences.method(for: setter), to: Setter.self)(preferences, setter, enabled, feature)
        return true
    }
}
