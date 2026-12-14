# Ren: smoother scrolling on heavy feeds (X, Instagram, Reddit) on Apple Silicon

## Context

Ren already has a lot of scroll work: native `pageZoom` (`Sources/WebViewTuning.swift`), Native CrispType, preview exports that wait for scroll idle, tracker and popup rule lists (`Sources/WebPerformanceBoost.swift`), async image decoding, and Turbo Mode for feed sites (`Sources/TurboMode.swift`, uncommitted). The 13 Dec re-run (`Performance/Rerun-2026-12-13.md`) shows 60 fps on local workloads and Unsplash. **X and Instagram were never measured**: logged out, they exposed under 500 px of scroll. Native trackpad scrolling and 120 Hz were not tested either. This machine is an M4 with a 60 Hz panel.

**What the hardware can and can't do.** WebKit decodes images, paints tiles, composites and scrolls in its own WebContent and GPU processes. On Apple Silicon these already use the GPU (Metal), unified memory, the media engines (VideoToolbox decodes H.264, HEVC and AV1 in hardware on M3 and later), and a separate scrolling thread. Ren cannot hand that pipeline to Core ML or the Neural Engine: no public or private API lets a host app put the ANE into WebKit's paint or composite path, and ML upscaling like MetalFX cannot reach web content. On feeds, smoothness comes from three things. Keep the web process's main thread free. Keep Ren's own GPU and main-thread work out of the frame. Let WebKit's hardware paths work unhindered. The plan covers those, plus one optional 120 Hz unlock.

**New findings from reading the code.** These scripts run on X and Instagram by default and cause **whole-document style recalculation during scrolling**:

1. **Adaptive Dark Mode** (`Sources/AdaptiveDarkMode.swift`, on by default). Each `sweep()` calls `isPageAlreadyDark()`. That function sets the dark `<style>` to `disabled = true` and then back to `false`, which restyles the whole page twice. Sweep runs from a `MutationObserver` on **every rAF that adds nodes**, and feeds add cells continuously while you scroll. It also runs on a full `document.body` sweep 220 ms after each scroll pause. That sweep is `querySelectorAll('div, section, …')` over thousands of nodes, plus `getComputedStyle` on each and `setAttribute` writes. Each write invalidates style again.
2. **Turbo Mode** (`Sources/TurboMode.swift`). It adds and removes the `__ren-turbo-scrolling` class on `<html>`, and the class drives `html.__ren-turbo-scrolling * { animation-play-state; transition: none }`. That restyles every element at the start and end of every scroll, which is exactly where the first frames drop. `content-visibility: auto` on X's `article` also sits inside X's own virtualized, absolutely positioned cells. That can produce wrong placeholder heights and scroll jumps.
3. **RenBird** (opt-in) posts a message to native on every rAF during scroll. Each message updates SwiftUI state (`screenPosition`), so Ren's main thread works on every frame of the scroll.

## Approach

**Naming and switch (user decision):** every new optimization ships under the existing **Turbo Mode** setting (`turboModeEnabled`, default on, Settings toggle on macOS and iOS). Turning it off restores today's behavior. Copy this plan into `Performance/Feeds-Plan.md`. Phase 3 (private 120 Hz SPI) is deferred: it can't be tested on this 60 Hz Mac.

### Phase 0: Measure feeds properly (do first)
- Add `Sources/ScrollProbe.swift`, gated by `defaults write local.liquid-glass.browser RenScrollProbe -bool YES`. Off and zero-cost by default. It injects a probe into its own `WKContentWorld` that records rAF intervals and `PerformanceObserver` `long-animation-frame`/`longtask` entries during user scrolling, not scripted `scrollBy`. Results go to a debug HUD and an `os_signpost` log. Reuse the stats logic in `Performance/ScrollProbe.js`.
- Add `os_signpost` intervals around Ren-side scroll work: `BrowserSession.setScrolling`, toolbar collapse in `BrowserView`, and preview export. Instruments' Animation Hitches can then line Ren's work up against frame drops.
- Measure signed-in X home, Instagram feed and Reddit, plus `Performance/Workloads.py`. Use real two-finger trackpad scrolling. Compare each toggle off and on: Dark Mode, Turbo Mode, Scroll Boost and RenBird. Record results in `Performance/Feeds-<date>.md`. Every later phase keeps a change only if these numbers improve.

### Phase 1: Remove page-side jank on feeds (biggest expected win)
**Adaptive Dark Mode** (`Sources/AdaptiveDarkMode.swift`):
- Decide whether the page is already dark **once per navigation**, and on theme-change signals: `prefers-color-scheme` media query changes, or attribute changes on `html`/`body` `class`/`data-theme`. Do not decide it per sweep. Never toggle `style.disabled` during scrolling.
- Replace the post-scroll `sweep(document.body)` with incremental processing. New nodes from the MutationObserver go into a queue. The queue drains in `requestIdleCallback` slices of about 4 ms. It does nothing while the page is scrolling (passive scroll flag plus a 150 ms idle timer) and caps nodes per slice.
- Batch reads and writes. Read every `getComputedStyle` value in the slice first, then write all the `data-ren-dark-*` attributes, so layout and style are never interleaved.
- Skip subtrees already marked, and nodes outside the viewport plus 1 screen, using one `IntersectionObserver`. Feeds only need the visible cells darkened.

**Turbo Mode** (`Sources/TurboMode.swift`):
- Delete the `html.__ren-turbo-scrolling *` universal rule and the class toggle. WebKit already scrolls on its own thread; pausing every animation costs more restyling than it saves.
- Keep `content-visibility: auto` only where Phase 0 shows it helps and causes no jumps. Expected: Instagram `article`, Reddit `shreddit-post`, YouTube renderers. **Not** X, which virtualizes its own cells. Put the per-host rules in a small table instead of one shared selector.
- Off-screen video pausing: also mark paused videos `preload="metadata"`, and resume a video Ren paused when it comes back into view, if it was autoplaying muted. This frees VideoToolbox sessions and decode bandwidth while keeping feed behavior.

**RenBird** (`Sources/RenBirdCompanion.swift`): while `session.isScrolling`, stop the per-rAF native posts. Move the bird with a CSS-transform-free approach: hide or fade it during the scroll and re-perch on idle. Ren's main thread then does nothing per scroll frame.

### Phase 2: Keep Ren's own GPU and main thread out of the frame
- **Sky renderer** (`Sources/SkyEngineView.swift`, `SkyRenderer.swift`): confirm the `MTKView` is `isPaused` whenever a web page is in front, not only when unfocused. Drop it to 0 fps while any tab is scrolling, so it never competes with WebKit's GPU process on the M4's shared GPU.
- **Liquid Glass over moving content** (`Sources/BrowserView.swift` `.glassEffect(.regular.interactive())`): A/B test, per `Performance/README.md` step 3. While `session.isScrolling`, use a non-interactive or simpler glass variant, then restore 150 ms after scrolling stops. Keep it only if Animation Hitches shows fewer GPU-heavy frames.
- **Thermal and Low Power awareness**: watch `ProcessInfo.thermalState` and `isLowPowerModeEnabled`. Under `.serious` thermal state or Low Power Mode, pause sky animation, the AddressLoadingGlow `TimelineView` and the bird. That keeps the GPU budget for page compositing so the M4 doesn't throttle mid-feed.

### Phase 3 (optional, experimental): 120 Hz page rendering
WebKit limits `requestAnimationFrame` and page rendering updates to about 60 fps by default, even on ProMotion displays, through its "Prefer page rendering updates near 60 fps" feature flag. Trackpad scrolling itself already runs at the display rate on the scrolling thread, but JS-driven feed animation is capped. This can be turned off only through **private WebKit SPI**: the `WKPreferences` feature-flag API. That is App Store risk on iOS. Gate it behind a hidden `defaults` key on macOS, and leave it off by default. It can't be tested on this 60 Hz M4 Air; it needs a ProMotion Mac or iPhone. If you'd rather stay public-API only, skip this phase.

### Explicitly not doing
- No Core ML or Neural Engine "frame prediction" or upscaling of web content. No hook into WebKit exists, and rendering a page through ML would add latency, not reduce it.
- No custom scroll physics or replacement compositor. Native momentum stays, matching earlier audit decisions.

## Critical files
- `Sources/AdaptiveDarkMode.swift`: sweep rewrite (Phase 1)
- `Sources/TurboMode.swift`: per-host rules, remove universal toggle (Phase 1)
- `Sources/RenBirdCompanion.swift`, `Sources/BrowserView.swift`: scroll-time bird and glass behavior
- `Sources/SkyEngineView.swift`, `Sources/AddressLoadingGlow.swift`: pause rules
- `Sources/BrowserSession.swift`: `setScrolling` signposts, thermal observer; reuse the existing `isScrolling` / `setScrolling` as the single "scrolling now" signal
- New: `Sources/ScrollProbe.swift`; register in `build.sh` (it copies all `Sources/*.swift` automatically) and `iOS/project.yml`
- iOS shares these scripts; check `iOS/Sources/IOSBrowserView.swift` for the glass and bird equivalents

## Verification
1. `./build.sh` succeeds; the iOS target builds (`xcodegen` + `xcodebuild` for the simulator).
2. With `RenScrollProbe` on, scroll signed-in X, Instagram and Reddit for 15 s with the trackpad, 5 runs each, before and after every phase. Targets: no frames over 33 ms after the first second, hitch time under 5 ms/s in Instruments Animation Hitches (attached to Ren plus its WebKit processes), and lower Ren main-thread time during scroll in Time Profiler.
3. Check behavior: dark mode still darkens new feed cells, with a short delay after scrolling stops being acceptable. Light-native and dark-native sites are still detected. X doesn't jump or blank cells. Videos resume when scrolled back into view. RenBird re-perches after scrolling.
4. Record results honestly in `Performance/Feeds-<date>.md`. Revert any change that doesn't measurably help.
