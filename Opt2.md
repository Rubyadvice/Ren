You are working in the Ren browser repo at:
/Users/evan/Documents/Misc/Chrome Themes/Ren

Ren is a SwiftUI + WebKit browser (WebKit's SwiftUI `WebPage`/`WebView` API) for macOS 26+ and iOS 26+.
- Swift 6, strict concurrency is on.
- Build the macOS app with `./build.sh`.
- The iOS project is generated from `iOS/project.yml` with XcodeGen. iOS shares some files from `Sources/`.
- Do not commit. Leave all changes uncommitted for review.

GOAL
Make web-page scrolling steady at 60 Hz and at 120 Hz (ProMotion) on both text-heavy and graphic-heavy sites.
Work through the phases below in order. Measure before and after.
If a change doesn't help in measurement, revert it and say so.
Report results honestly, including anything you couldn't verify.

BACKGROUND
WebKit scrolls on its own thread. Frames drop when:
- tiles can't be painted fast enough,
- the web process's main thread is stuck in style/layout/JS, or
- Ren's main thread stalls and delays wheel events or the start of a scroll.

Below is what a code-reading audit found Ren adds on top of WebKit. These are expected causes; nothing has been measured yet.

A1. Default CrispType forces `text-rendering: optimizeLegibility !important` on html/body. This takes the slow complex-text path for all text.
    (Sources/CrispType.swift lines 37-38 and 58-65)
A2. Stroke Boost applies `-webkit-text-stroke` to all text. Glyphs are stroked as paths, which skips the glyph cache.
    (Sources/CrispType.swift lines 67-77)
A3. The CrispType exemption selectors (`svg *`, `[class*="icon"]`, `[class*="fa-"]`) can't be indexed. They are re-checked against every element on every restyle.
A4. The `.finished` navigation event calls `applyCrispType()`. That runs `sheet.replaceSync(css)` with the same CSS the document-start script already installed, which restyles the whole page right after load.
    (Sources/BrowserSession.swift lines 59-60 and 162-171)
A5. On macOS the default zoom is 110%, applied as CSS `zoom` at document END. It calls `getComputedStyle`, then writes `zoom`, forcing a full relayout after first paint. Images are also drawn at 1.1×.
    (Sources/BrowserSession.swift lines 36, 137-144 and 173-208)
    WebPage has no native pageZoom API, so CSS is the only option.
A6. `BrowserView.body` is one big invalidation scope. It reads page.url, title, isLoading, backForwardList, hasOnlySecureContent and fullscreenState. Any of those changing re-runs the whole window: toolbar, glass and tab strip.
    This happens on sites that call `replaceState`/`pushState` during scroll.
A7. `.focusedSceneValue(\.browserActions, actions)` publishes a new struct of closures on every body pass. The struct isn't Equatable, so RenApp's `.commands` (the menu bar) is re-evaluated each time.
    (Sources/BrowserView.swift line 118, Sources/RenApp.swift)
A8. The first scroll event collapses the glass toolbar from 620 pt to 250 pt with a 0.28 s spring. That is main-thread layout work during the first frames of the scroll.
    (Sources/BrowserView.swift lines 136-141, 513-515 and 533-542)
A9. The scroll handler runs every 24 pt on macOS (every 12 pt on iOS). It evaluates `tabStripPinned`, which calls `isShowingHomepage`, which builds 2-4 URLComponents. The cheap checks come last.
A10. A thumbnail snapshot (`page.exported(.image)`) runs 250 ms after load, often while the user is already scrolling.
    (Sources/BrowserSession.swift lines 61 and 210-235)
A11. `.containerBackground(.clear, for: .window)` makes the window non-opaque, so the full window is blended with the desktop every frame.
A12. `.glassEffect(.regular.interactive())` sits over moving content, so its backdrop is re-sampled every frame.
A13. Ren has no content blocking. Ads and trackers add heavy iframes, layout shifts and non-passive scroll/wheel listeners.
A14. iOS is missing `CADisableMinimumFrameDurationOnPhone`, so Ren's own animations are capped at 60 Hz on ProMotion iPhones.
A15. While the load cover is up, PageTransition's readiness poll calls getBoundingClientRect on every <img> every 300 ms, forcing layout.
    (Sources/PageTransition.swift)
A16. AddressLoadingGlow runs a 30 fps TimelineView with a moving `.shadow`, which costs an offscreen render pass on every tick.

Checked and fine; leave these alone: the event monitors (HoverWindowControls, ToolbarPointerTracker, TrackpadTabSwipe), viewport geometry, and TabSwitcherOverlay.

DECISIONS ALREADY MADE BY THE OWNER
- Content blocking ships ON by default, with an off switch in Settings.
- The default CrispType changes to the "Native" look.

PHASE 0: MEASUREMENT (do this first)
1. Add Sources/ScrollProbe.swift, enabled with:
   defaults write local.liquid-glass.browser RenScrollProbe -bool YES
   - At document start, inject a script into its own WKContentWorld.
   - The script samples requestAnimationFrame intervals while scrolling.
   - It reports p50 and p95 frame time, % of frames over 16.7 ms, % over 8.3 ms, and the longest frame.
   - It sends the results through a WKScriptMessageHandler that prints them.
   - Copy the registration pattern from Sources/ModifiedLinkClicks.swift and BrowserSession.swift lines 47-50.
   - When the probe is on, also set `page.isInspectable = true` so Safari Web Inspector Timelines can attach.
2. Record the UI-process side with:
   xcrun xctrace record --template 'Animation Hitches' --attach Ren --time-limit 20s
   Also run Time Profiler on the main thread.
3. Test pages. Flick-scroll each one top to bottom 3 times, at 60 Hz and at 120 Hz.
   - Text-heavy: a long Wikipedia article, an Apple Developer docs page, a long Hacker News thread, a GitHub file view.
   - Graphic-heavy: theverge.com, unsplash.com, an apple.com product page, cnn.com, reddit.com.
4. A/B switches:
   - CrispType on vs off
   - Stroke Boost 0 vs 0.2
   - zoom 100% vs 110%
   - controls shown vs hidden (⇧⌘L)
5. Write the baseline table to docs/scroll-perf.md.

PHASE 1: PAGE RENDERING COST (A1-A5)
- Change the CrispType() default to smoothing = .auto and rendering = .auto.
  Make `apply(.balanced)` use `.auto` rendering as well.
- When everything is at its neutral value (auto/auto, strokeBoost 0, bodySize 0), the stylesheet must be empty, so no CSS is injected.
- One-time migration in BrowserLibrary.init (around line 35), keyed by `crispTypeDefaultsVersion = 2`:
  if the stored value equals the old default (antialiased + optimizeLegibility, strokeBoost 0, bodySize 0), rewrite it to the new default.
  Users who customized their settings keep their values.
- In both settings screens (Sources/BrowserSettingsView.swift and iOS/Sources/IOSSettingsView.swift), add a note under Stroke Boost: "Slows scrolling on text-heavy pages."
- Replace the selectors `svg *`, `[class*="icon"]` and `[class*="fa-"]` with cheap ones: `svg`, `svg text`, `i`, `[class^="fa"]`, plus the explicit class list.
  Text stroke is inherited, so resetting it on `svg` covers its children.
- installScript must return early when the same CSS is already installed. Track the CSS in `globalThis.renCrispTypeCSS`. This stops the restyle after load.
- Install zoom at DOCUMENT START as an adopted stylesheet in zoomWorld (`:root { zoom: <factor> !important }`), the same way CrispType.installScript does it.
  - Live zoom changes update that sheet through callJavaScript.
  - Remove the getComputedStyle call and the document-end zoom write.
  - Skip re-applying zoom on `.finished` when the sheet is already present.

PHASE 2: CONTENT BLOCKING (A13), ON BY DEFAULT
- Add Resources/ContentBlockers.json, a WebKit content-rule list of major ad and tracker hosts.
  - Write it by hand. Do NOT copy EasyList, because of its GPL/CC-BY-SA license.
  - Hosts include doubleclick, googlesyndication, adservice.google, amazon-adsystem, taboola, outbrain, criteo, scorecardresearch, adnxs, and similar.
  - Host rules use: url-filter + "load-type": ["third-party"] + "action": {"type": "block"}.
  - Add a small `css-display-none` rule for common ad-slot selectors.
- Add Sources/ContentBlocking.swift (@MainActor). It loads one shared WKContentRuleList:
  - First try WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier:), with a version number in the identifier.
  - On a miss, compile the list.
- BrowserTab adds the list to its userContentController when the list is ready. Tabs created before compilation finishes get it when it arrives.
  configurePageScripts() only removes user scripts, so the rule list survives it.
- Add `contentBlocking = true` to BrowserLibrary, persisted like `tabSwipe`. Add a toggle in both settings views.
  Toggling adds the list to, or removes it from, every tab, then reloads the active tab.
- Copy the JSON in build.sh, next to Start.html. Add it to the resources in iOS/project.yml.

PHASE 3: UI MAIN THREAD (A6-A9)
- Split BrowserView into separate View structs: page content, floating toolbar, compact controls, navigation controls, tab strip, address field.
  - Each one reads only the WebPage properties it needs, so a url/title/isLoading change re-renders only the toolbar text.
  - Do the same in iOS/Sources/IOSBrowserView.swift.
- Make the commands stable:
  - Keep the closures in a per-window @State final class `BrowserCommands`.
  - Publish an Equatable `BrowserCommandState` (tab id, the can… booleans, zoom bounds) as the focusedSceneValue.
  - RenApp uses the state for `.disabled` and calls actions through the class.
  - Goal: menus re-evaluate only when an enable flag actually changes.
- Store `isPinned` on BrowserTab. Recompute it only on commit, URL change or homepage change.
  In the scroll handlers on both platforms, check cheap @State first and return early before touching the tab.
- Collapse the toolbar only after 48 pt of scroll, using `.snappy(duration: 0.2)`.
  - On macOS, use a GlassEffectContainer + glassEffectID morph instead of a conditional view swap.
  - If Animation Hitches still shows a hitch, use an opacity crossfade instead.

PHASE 4: SNAPSHOTS, COMPOSITING, GLASS (A10-A12, A15, A16)
- Capture the thumbnail after 1.2 s with no scrolling, instead of 250 ms after load.
  The scroll handlers reschedule a pending capture. Capture only for the active, visible tab.
- When a web page is showing, put an opaque background behind the WebView. Keep the clear background for the start page.
  Keep this change only if measurement shows a gain.
- Glass: if hiding the controls measurably helps, drop `.interactive()` on macOS. Otherwise leave the glass as is.
- Readiness poll: install one IntersectionObserver that counts visible images and how many are complete. Later polls read those counters, so no layout is forced.
- Loading glow: remove the `.shadow`, put a blurred gradient inside the streak instead, and apply `.drawingGroup()`.

PHASE 5: iOS (A14)
- Add `CADisableMinimumFrameDurationOnPhone: true` to the info properties in iOS/project.yml, then run xcodegen.
- Apply the Phase 3 fixes to IOSBrowserView.swift (around lines 131-177 and 148-157).

VERIFICATION
- `./build.sh` succeeds. The iOS target builds after xcodegen, with no strict-concurrency errors.
- Re-run the full Phase 0 matrix and fill in the "after" column of docs/scroll-perf.md.
  Targets:
  - Text pages: p95 frame ≤ 16.7 ms at 60 Hz and ≤ 8.3 ms at 120 Hz.
  - Graphic pages with blocking on: fewer than 1% of frames over budget.
- Functional checks:
  - CrispType presets still apply live, and an old-default profile migrates to the new default.
  - ⌘+, ⌘− and ⌘0 zoom still work, and pages don't visibly reflow on load.
  - Ads disappear on cnn.com, and come back after turning blocking off and reloading.
  - Menu items enable and disable correctly when switching tabs and zooming.
  - The toolbar collapses on scroll and expands on hover.
  - Tab switcher thumbnails still appear.
  - On iPhone Pro, the toolbar animates at 120 Hz.
- Final report: a before/after table, the changes you reverted and why, and anything left unverified.