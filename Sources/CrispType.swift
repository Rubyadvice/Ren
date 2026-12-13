import Foundation

struct CrispType: Codable, Equatable {
    enum Smoothing: String, CaseIterable, Codable {
        case antialiased, auto, none

        var label: String {
            switch self {
            case .antialiased: "Grayscale"
            case .auto: "System"
            case .none: "None"
            }
        }
    }

    enum Rendering: String, CaseIterable, Codable {
        case optimizeLegibility, geometricPrecision, auto

        var label: String {
            switch self {
            case .optimizeLegibility: "Optimize Legibility"
            case .geometricPrecision: "Geometric Precision"
            case .auto: "Automatic"
            }
        }
    }

    enum Preset: String, CaseIterable {
        case macOSCrisp = "macOS Crisp"
        case balanced = "Balanced / Native"
        case ultraSharp = "Ultra Sharp"
    }

    static let bodySizes = [0, 13, 14, 15, 16]

    var enabled = true
    var smoothing = Smoothing.antialiased
    var rendering = Rendering.optimizeLegibility
    var strokeBoost = 0.0
    var bodySize = 0

    var preset: Preset? {
        guard strokeBoost == 0 else { return nil }
        switch (smoothing, rendering) {
        case (.antialiased, .optimizeLegibility): return .macOSCrisp
        case (.auto, .optimizeLegibility): return .balanced
        case (.antialiased, .geometricPrecision): return .ultraSharp
        default: return nil
        }
    }

    mutating func apply(_ preset: Preset) {
        smoothing = preset == .balanced ? .auto : .antialiased
        rendering = preset == .ultraSharp ? .geometricPrecision : .optimizeLegibility
        strokeBoost = 0
    }

    var stylesheet: String {
        guard enabled else { return "" }
        var rules = """
            html, body {
                -webkit-font-smoothing: \(smoothing.rawValue) !important;
                text-rendering: \(rendering.rawValue) !important;
                font-optical-sizing: auto !important;
            }
            """
        if strokeBoost.isFinite, strokeBoost > 0 {
            let stroke = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), min(0.3, strokeBoost))
            rules += """

                html, body { -webkit-text-stroke: \(stroke)px currentColor !important; }
                svg, svg *, [class*="icon"], [class*="fa-"], .fa, .fas, .far, .fab, .fal, .fad,
                .material-symbols-outlined, .material-symbols-rounded, .material-symbols-sharp,
                .octicon, .codicon, .bi, .ti, .ri, .lucide, [role="img"] {
                    -webkit-text-stroke: 0 !important;
                }
                """
        }
        if bodySize > 0, Self.bodySizes.contains(bodySize) {
            rules += "\nbody { font-size: \(bodySize)px !important; }"
        }
        return rules
    }

    static let installScript = """
        if (location.protocol !== 'http:' && location.protocol !== 'https:') return;
        const previous = globalThis.renCrispType;
        if (!css) {
            if (previous) document.adoptedStyleSheets = document.adoptedStyleSheets.filter(sheet => sheet !== previous);
            delete globalThis.renCrispType;
            return;
        }
        const sheet = previous ?? new CSSStyleSheet();
        sheet.replaceSync(css);
        if (!document.adoptedStyleSheets.includes(sheet)) document.adoptedStyleSheets.push(sheet);
        globalThis.renCrispType = sheet;
        """
}
