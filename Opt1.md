You are working in the **Ren Browser** repository (a minimal Swift 6 / SwiftUI Liquid Glass browser targeting **macOS 26.0+** via `./build.sh` and **iOS 26.0+** via `iOS/project.yml` → `iOS/Ren.xcodeproj`, built on WebKit’s `WebPage` / `WebView` API).

Your task is to implement a coordinated 6-part scrolling performance & 60/120fps smoothness upgrade for both **text-heavy** (Wikipedia, Hacker News, GitHub diffs, long docs) and **graphic-heavy** (X.com, Reddit, news portals, image feeds) websites across macOS and iOS, without regressing any existing UI, gestures, or accessibility behavior.

---

## Root-Cause Context (What You Are Fixing)

1. **CSS `zoom: 1.1 !important` on `<html>` (`Sources/BrowserSession.swift`)**: macOS defaults to `zoomPercent = 110` and currently injects CSS `zoom` via JS at `.atDocumentEnd` and `.finished`. This triggers a full-document reflow right as scrolling begins, causes subpixel layout drift, and desynchronizes `window.scrollY`/`innerHeight` from `getBoundingClientRect()`, causing JS virtual scrollers (X, Reddit, GitHub, Notion) to thrash below 60fps. SwiftUI’s `WebView(tab.page)` hosts a public `WKWebView` subview that supports native hardware-composited `WKWebView.pageZoom` on both macOS and iOS.
2. **Global `text-rendering: optimizeLegibility !important` & `svg *` selectors (`Sources/CrispType.swift`)**: Setting `optimizeLegibility` on `html, body` disables WebCore’s fast glyph-advance cache and forces CoreText’s complex OpenType shaping on every paragraph, table cell, and `<code>` block during tile paint (3×–8× slower on long text pages). When `strokeBoost > 0`, `svg *` forces universal descendant matching even though `-webkit-text-stroke` is inherited.
3. **Permanent `@MainActor` `NSEvent` local monitors (`Sources/TrackpadTabSwipe.swift`, `Sources/ToolbarPointerTracker.swift`)**: When 3-finger tab swipe is enabled, a permanent `.scrollWheel` local monitor serializes every 120Hz 2-finger trackpad scroll event through `@MainActor`. `ToolbarPointerTracker` also keeps a permanent window-wide `.mouseMoved` local monitor on top of its `NSTrackingArea`.
4. **Continuous scroll-geometry callbacks & mid-scroll GPU snapshot readbacks (`Sources/BrowserView.swift`, `Sources/BrowserSession.swift`)**: macOS fires `.webViewOnScrollGeometryChange` every 24pt for the entire page even after the toolbar is already collapsed, and `captureThumbnail(delayMilliseconds: 250)` calls `page.exported(as: .image(...))` right after `.finished` while the user is actively scrolling.
5. **Non-opaque macOS window & shadow blur inside Liquid Glass (`Sources/BrowserView.swift`, `Sources/AddressLoadingGlow.swift`)**: `.containerBackground(.clear, for: .window)` keeps the macOS window non-opaque in WindowServer even when displaying opaque webpages (`StartPageView` already manages behind-window transparency via `DesktopMaterial.BackdropView`). `AddressLoadingGlow` renders `.shadow(radius: 3)` at 30fps inside the Liquid Glass capsule.
6. **Synchronous image decoding & third-party ad/tracker scroll jank**: Many graphic-heavy pages omit `decoding="async"` on `<img>` tags (stalling tile rasterization) and load heavy third-party ad/session-replay scripts that attach main-thread scroll listeners.

---

## Required Implementation

### 1. Native Hardware-Composited Zoom & Inactive Tab Suspension (`Sources/WebViewTuning.swift` + `Sources/BrowserSession.swift`)
- Create `Sources/WebViewTuning.swift` with a cross-platform zero-size view representable (`NSViewRepresentable` on macOS, `UIViewRepresentable` on iOS; zero hit-testing) attached to `WebView(tab.page)` via `.background { WebViewTuning(zoomPercent: tab.zoomPercent, isStartPage: tab.isOnStartPage) }`.
- Using **only public APIs**, locate the sibling `WKWebView` in the parent/hosting view hierarchy (re-checking cleanly on `viewDidMoveToWindow` / `didMoveToWindow` and updates) and apply:
  - `webView.pageZoom = isStartPage ? 1.0 : CGFloat(zoomPercent) / 100.0` (only mutating when `abs(webView.pageZoom - target) > 0.001`).
  - `webView.configuration.preferences.inactiveSchedulingPolicy = .suspend` so background tabs suspend timers/RAF loops instead of competing with active-tab scrolling.
- In `Sources/BrowserSession.swift`:
  - Remove `zoomWorld`, `zoomUpdate`, `zoomScript`, and `applyZoom()` JS injection completely. Keep `zoomPercent` defaulting to `110` on macOS and `100` on iOS, clamped to `50...200` via `setZoom(_:)`.
  - Add scroll-idle awareness (`noteScrollActivity()` recording `ContinuousClock.now`) on `BrowserTab`, and update `captureThumbnail` so if a scroll occurred within the last `450ms`, it waits until scrolling has been idle for `450ms` before calling `page.exported(as:)` (preventing mid-scroll GPU readback hitches).

### 2. CrispType Fast-Text Glyph Path (`Sources/CrispType.swift`)
- Keep `-webkit-font-smoothing: \(smoothing.rawValue) !important;` and `font-optical-sizing: auto !important;` on `html, body`.
- When `rendering == .optimizeLegibility`, apply `text-rendering: optimizeLegibility !important;` only to `h1, h2, h3, h4, h5, h6` (leaving body/code/tables on WebKit’s fast glyph-advance cache). When `rendering == .geometricPrecision` or `.auto`, apply `text-rendering: \(rendering.rawValue) !important;` as before.
- When `strokeBoost > 0`, replace `svg, svg *` with `svg` in the stroke-reset rule (since `-webkit-text-stroke` inherits).

### 3. Async Image Decoding & Native `WKContentRuleList` Tracker Blocker (`Sources/WebPerformanceBoost.swift` + Settings)
- Create `Sources/WebPerformanceBoost.swift`:
  1. **Async Image Decode `WKUserScript`** in an isolated `WKContentWorld.world(name: "Ren Scroll Boost")` injected at `.atDocumentEnd` (`forMainFrameOnly: false`, guarded to `http:`/`https:`):
     - Upgrades existing `<img>` elements without a `decoding` attribute (`img:not([decoding])`) to `img.decoding = "async"`.
     - Observes newly added DOM subtrees with a lightweight `MutationObserver` batched via `requestIdleCallback` (falling back to `requestAnimationFrame`) to set `decoding = "async"` on dynamically inserted images without touching layout, styles, or pointer/scroll events.
  2. **Native `WKContentRuleList` compiler/cache** (`@MainActor`):
     - Uses `WKContentRuleListStore.default()` (`lookUpContentRuleList` first, falling back to `compileContentRuleList`) for identifier `"RenHeavyTrackerBlocker-v1"`.
     - Blocks `resource-type: ["script", "raw"]` with `load-type: ["third-party"]` from high-CPU ad/tracker/session-replay domains: `doubleclick.net`, `googlesyndication.com`, `googleadservices.com`, `adnxs.com`, `criteo.com`, `taboola.com`, `outbrain.com`, `hotjar.com`, `fullstory.com`, `clarity.ms`, `scorecardresearch.com`.
- In `Sources/BrowserLibrary.swift`:
  - Persist `scrollBoostEnabled: Bool` (default `true`) and `trackerBlockingEnabled: Bool` (default `true`) in `UserDefaults`.
- Wire both settings into `BrowserTab` / `BrowserSession` so toggling either in Settings dynamically reconfigures `WKUserContentController` (user scripts + content rule lists) across all open tabs.
- Add clean toggles for **"Async image decoding (Smooth Scroll)"** and **"Block heavy ad & tracker scripts"** in both `Sources/BrowserSettingsView.swift` (macOS General tab) and `iOS/Sources/IOSSettingsView.swift` (iPhone Settings).

### 4. On-Demand Event Monitors & Zero-Callback Scroll Pipeline (`Sources/TrackpadTabSwipe.swift`, `Sources/ToolbarPointerTracker.swift`, `Sources/BrowserView.swift`, `iOS/Sources/IOSBrowserView.swift`, `Sources/AddressLoadingGlow.swift`)
- **`Sources/TrackpadTabSwipe.swift`**:
  - Split `TouchView`’s local `NSEvent` monitor into two:
    1. Idle gesture monitor matching only `[.gesture, .leftMouseDown]` (so 2-finger `.scrollWheel` events are **never** intercepted on `@MainActor` during normal scrolling).
    2. On-demand `.scrollWheel` monitor attached **only** while `swipe.ownsScroll || suppressMomentumScroll` is `true`, and removed via `NSEvent.removeMonitor` immediately when both become `false` (preserving vertical & horizontal scroll suppression while the 3-finger tab switcher is active and during its post-release momentum tail).
- **`Sources/ToolbarPointerTracker.swift`**:
  - Remove the permanent `.mouseMoved` / `.leftMouseDragged` `NSEvent.addLocalMonitorForEvents` hook; use `NSTrackingArea` with `[.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow, .enabledDuringMouseDrag]` (removing `.zero`/fixed rect mismatch by passing `.zero` with `.inVisibleRect`) plus `NSWindow.didResignKeyNotification`.
- **`Sources/BrowserView.swift` & `iOS/Sources/IOSBrowserView.swift`**:
  - On macOS, change `.webViewOnScrollGeometryChange` from `Int` buckets to `Bool`: `($0.contentOffset.y + $0.contentInsets.top) > 6` so it fires **only on top/scrolled transitions** (calling `tab.noteScrollActivity()` and `if isScrolled && !tab.page.isLoading { pageDidScroll() }`), avoiding callbacks during continuous scrolling.
  - On iOS, keep directional collapse/expand in `.webViewOnScrollGeometryChange` and call `tab.noteScrollActivity()` when the bucket changes.
  - Attach `.background { WebViewTuning(zoomPercent: tab.zoomPercent, isStartPage: tab.isOnStartPage) }` to `WebView(tab.page)` on both macOS and iOS.
  - On macOS `BrowserView`, remove `.containerBackground(.clear, for: .window)` so webpages composite into an opaque WindowServer backing store (verify `StartPageView`’s `DesktopMaterial.BackdropView` still sets `window.backgroundColor = .clear` and `window.isOpaque = false` while on the Start Page and restores opacity when leaving).
- **`Sources/AddressLoadingGlow.swift`**:
  - Remove `.shadow(color: .cyan.opacity(0.7), radius: 3)` from the animated streak inside `TimelineView` (use gradient opacity alone so CoreAnimation doesn’t perform offscreen blur shadow passes inside Liquid Glass).

### 5. Xcode Project & Build Verification
- Add `../Sources/WebViewTuning.swift` and `../Sources/WebPerformanceBoost.swift` under `targets.Ren.sources` (group `Shared`) in `iOS/project.yml` (and include `../Sources/AddressLoadingGlow.swift` if needed on iOS, or keep `AddressLoadingGlow.swift` macOS-scoped / cross-platform clean).
- Run `xcodegen generate --spec iOS/project.yml` to update `iOS/Ren.xcodeproj`.
- Verify **both** builds succeed with exit code `0` and **zero warnings** under Swift 6 strict concurrency:
  1. `./build.sh`
  2. `xcodebuild -project iOS/Ren.xcodeproj -scheme Ren -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -quiet build`