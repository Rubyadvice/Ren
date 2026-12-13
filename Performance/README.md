# Ren 1.15 scrolling audit

## Decision

Two local WebKit operations got measurably faster. The evidence does **not** establish sustained 60 FPS across websites. The gallery exceeded the 5 ms/s hitch target. Keep native momentum, the full Liquid Glass material, macOS Crisp and 110% CSS zoom. No alternate renderer, artificial scrolling physics, image-loading overrides or page-wide compositing hints were added.

## Isolated measurements

The test used a 1100 × 760 WebKit viewport and the mixed fixture. The independent export test alternated order for six pairs. Readiness measurements used the median of eight blocks of 50 calls per case. WebKit reported a hidden document during these tests. These figures isolate API costs and say nothing about display cadence.

| Operation | Before | Tuned | Change |
|---|---:|---:|---:|
| Median preview export | 27.93 ms | 3.25 ms | 88% less elapsed time |
| Export payload | 428,676 B | 51,911 B | 88% smaller |
| Readiness, 450 images | 0.10 ms | 0.10 ms | Unchanged |
| Readiness, 4,500 images | 0.98 ms | 0.46 ms | 53% less elapsed time |

The first grid prototype cost 0.50 ms at 450 images. The final implementation enumerates up to 512 images exactly. Above that it samples 30 viewport points and up to eight layers at each. It can miss small images between points. If no images are sampled on a large page it waits for document completion. Tests used 450 lazy SVGs and 4,050 additional image elements for the long case.

## Native trace data

One Animation Hitches capture per available case. Analysis uses the first 15 seconds from the first recorded surface endpoint. The table counts unique endpoints of recorded frame lifetimes across surfaces. These are estimates of compositor activity. A surface update can come from the toolbar, and the web content can hitch independently. GPU p95 uses the corresponding Instruments GPU durations. Hitch ms/s sums recorded hitch durations starting in the window and divides by the window length.

| Workload | Build | Updates/s | p95 / p99 ms | Max gap ms | Gaps >33 ms | GPU p95 ms | Hitches | Hitch ms/s |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| Text | Baseline | 60.00 | 16.67 / 16.67 | 16.67 | 0 | 2.15 | 0 | 0 |
| Text | Candidate | 60.00 | 16.67 / 16.67 | 16.67 | 0 | 2.11 | 0 | 0 |
| Gallery | Baseline | 58.20 | 16.67 / 16.67 | 400 | 5 | 6.36 | 1 | 3.33 |
| Gallery | Candidate | 59.73 | 16.67 / 16.67 | 33.33 | 4 | 2.11 | 3 | 36.67 |
| Mixed | Baseline | 56.13 | 16.67 / 33.33 | 600 | 15 | 7.51 | 2 | 2.22 |
| Mixed | Candidate | — | — | — | — | — | — | — |

The gallery’s largest candidate hitch lasted 516.67 ms at trace time 13.073 s. Instruments flagged potentially expensive application updates. The baseline mixed capture flagged possible rendering/GPU work and application updates. These classifications do not identify a specific function. Disk space fell below 2 GiB while processing the traces. Further large recordings were stopped. This and overlapping trace processing make causal comparisons unreliable.

## Webpage timing

[Runs.csv](Runs.csv) contains every completed trial. [Stalls.csv](Stalls.csv) lists gaps above 33 ms by onset and phase, including lower bounds at the end of a run. A long gap has no confirmed cause unless described separately. The script measures requestAnimationFrame callback availability and scroll distance. It cannot measure input-to-photon latency, native momentum or physical FPS.

Five 15-second trials per scrollable case used slow scrolling for 3 seconds, fast for 3, exponential decay for 3, then direction changes every half second for 6. Each run begins at the top. The baseline was the pre-edit 1.14.1 workspace. Candidate measurements preceded the non-wheel fallback, readiness cutoff tuning and blank-tab race fix. A final unprofiled comparison was attempted but the test window lost focus and callbacks stopped. No hidden or stationary controls are included. Safari remote automation was disabled. Safari ran the same local workloads at 110% CSS zoom in an 855 × 937 viewport. Ren used 1100 × 760. Safari is context only.

Rate is the median of five callback counts divided by 15. Low is the lowest count in any one-second bucket. Below 60 is the fraction of 75 buckets with fewer than 60 callbacks. p95 and p99 are medians of run percentiles. Max and count use all observed gaps across the five runs. Tail is the longest unsampled interval from the last recorded callback to the cutoff. The probe excluded the callback crossing the cutoff. Large tails can hide stalls and depress rate. Boundary rounding can yield 60.1 callbacks/s at 60 Hz.

| Workload | Build | Runs | Rate | Low | Below 60 % | p95 ms | p99 ms | Max ms | >33 ms | Tail ms |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Text | Baseline | 5 | 60.1 | 0.0 | 29.3 | 17.0 | 17.0 | 6365.0 | 1.0 | 14335.0 |
| Text | Candidate | 5 | 60.1 | 59.0 | 2.7 | 18.0 | 19.0 | 36.0 | 1.0 | 15.0 |
| Text | Safari | 5 | 60.1 | 16.0 | 1.3 | 17.0 | 18.0 | 748.0 | 1.0 | 11.0 |
| Lazy SVG gallery | Baseline | 5 | 60.1 | 0.0 | 8.0 | 18.0 | 18.0 | 4837.0 | 1.0 | 14.0 |
| Lazy SVG gallery | Candidate | 5 | 60.0 | 51.0 | 25.3 | 18.0 | 19.0 | 110.0 | 29.0 | 17.0 |
| Lazy SVG gallery | Safari | 5 | 60.1 | 60.0 | 0.0 | 17.0 | 18.0 | 21.0 | 0.0 | 10.0 |
| Mixed | Baseline | 5 | 60.1 | 0.0 | 18.7 | 17.0 | 18.0 | 24.0 | 0.0 | 12402.0 |
| Mixed | Candidate | 5 | 60.1 | 60.0 | 0.0 | 17.0 | 18.0 | 20.0 | 0.0 | 16.0 |
| Mixed | Safari | 5 | 60.1 | 59.0 | 1.3 | 17.0 | 18.0 | 49.0 | 2.0 | 15.0 |
| Wikipedia | Baseline | 5 | 60.1 | 59.0 | 1.3 | 17.0 | 18.0 | 62.0 | 1.0 | 16.0 |
| Wikipedia | Candidate | 5 | 60.1 | 60.0 | 0.0 | 18.0 | 18.0 | 26.0 | 0.0 | 5.0 |
| Apple Newsroom | Baseline | 5 | 60.1 | 59.0 | 4.0 | 18.0 | 18.0 | 49.0 | 2.0 | 15.0 |
| Apple Newsroom | Candidate | 5 | 60.1 | 58.0 | 4.0 | 18.0 | 18.0 | 64.0 | 4.0 | 12.0 |
| GitHub WebKit | Baseline | 5 | 60.0 | 0.0 | 28.0 | 17.0 | 18.0 | 4701.0 | 5.0 | 11401.0 |
| GitHub WebKit | Candidate | 5 | 60.1 | 59.0 | 4.0 | 19.0 | 19.0 | 24.0 | 0.0 | 17.0 |
| Unsplash | Baseline | 5 | 7.9 | 0.0 | 78.7 | 17.0 | 30.0 | 6985.0 | 9.0 | 14953.0 |
| Unsplash | Candidate | 5 | 60.0 | 56.0 | 6.7 | 18.0 | 19.0 | 84.0 | 6.0 | 14.0 |
| YouTube | Baseline | 0 | — | — | — | — | — | — | — | — |
| YouTube | Candidate | 0 | — | — | — | — | — | — | — | — |
| X | Baseline | 0 | — | — | — | — | — | — | — | — |
| X | Candidate | 0 | — | — | — | — | — | — | — | — |

Live targets were Wikipedia’s Typography article, Apple Newsroom, the WebKit repository on GitHub, and the Unsplash, YouTube and X homepages. YouTube and X exposed less than 500 px of scroll range in the isolated session. Their results are unavailable. The unusually long pauses on Unsplash and GitHub also occurred on local workloads. They cannot be attributed to site code or to a particular Ren change from these traces.

## Resource samples

Approximate one-second samples of the Ren process using ps. Values are median CPU as a percentage of one core and peak resident MiB. Samples use the most recent completed trial to label the workload, so intervals can cross navigation boundaries. No baseline process sampler was running during the live sites. Browser totals including WebKit content and GPU processes remain unknown.

| Workload | CPU before / candidate | Peak MiB before / candidate |
|---|---:|---:|
| Text | 2.0 / 60.8 | 141.1 / 158.1 |
| Gallery | 4.8 / 4.5 | 125.0 / 169.5 |
| Mixed | 4.1 / 4.9 | 89.7 / 90.7 |
| Wikipedia | — / 5.0 | — / 101.1 |
| Apple Newsroom | — / 6.3 | — / 118.1 |
| GitHub | — / 3.5 | — / 121.7 |
| Unsplash | — / 3.1 | — / 126.6 |

The text CPU spike needs independent replication. The scripted candidate kept the expanded glass toolbar visible before the non-wheel fallback was restored. No measurement isolates the toolbar’s contribution. Time Profiler recorded 562 of 744 samples on Ren’s main thread. The SwiftUI update and layout tables yielded no rows. The Metal recording lacked reliable attribution to Ren's separate WebKit processes. Allocations failed to attach. No per-site GPU or allocation claim follows from those captures.

## Implementation and verification

- Native wheel and momentum events move the session into scrolling once. A reusable timer settles it 150 ms after the last movement. Automatic hover waits. Keyboard, scrollbar and scripted motion use a limited offset observer while the unpinned strip is expanded.
- A candidate three-finger contact no longer owns the scroll stream. Recognition requires deliberate horizontal movement. Two-finger scrolling remains native.
- A session serializes previews. Scrolling cancels pending tasks and idle resumes the active tab’s pending preview. Requests ask WebKit for at most 180 points of width. ImageIO decodes off the main thread at up to 360 pixels. WebKit may finish an export already submitted, but stale results are discarded. Retention is capped at 20 tab previews and one homepage reference, with eviction on memory warnings.
- Identical CrispType and zoom values skip stylesheet replacement and inline style mutation. The navigation completion check remains for restored pages. Transition covers clear on disappearance and cancellation. A fresh macOS tab now shows the native Start Page without a competing blank HTML load.
- The isolated navigation checks reproduced a nil destination when an immediate URL competed with blank HTML. After the fix, the new tab loaded at 110% and the previous tab retained 130%. Holding and releasing content during slow navigation, cancellation, preview suspension and resumption, and tab close passed. Earlier foreground tests passed Command-click, switcher creation, toolbar hover, Command-plus and reset. Bookmark persistence, CrispType and swipe state checks passed. A later foreground test reported a hidden document. Fullscreen video and sustained five-tab scrolling were not verified. No production benchmarking hooks were added.

## Repeat and extend

Start the local server with `python3 Workloads.py` from this directory. Open `http://127.0.0.1:49328/text`, `/images` and `/mixed` separately. The server generates the same markup and SVGs without the original logging endpoint. [ScrollProbe.js](ScrollProbe.js) reproduces the callback workload in an inspector console on inspectable pages. Keep the window visible. The audit used an isolated test build with an internal WebPage script call. No developer mode is required by the shipping app.

1. First repeat the unprofiled controls on a visible display with ample free disk space. Alternate build order. Match inner viewport, zoom, power and refresh rate. Run five 15-second trials each at 60 Hz and on ProMotion hardware. Reject hidden tabs and separate cold loads from warm scrolling.
2. Repeat native trackpad, momentum, direction changes, scrolling while loading, five-tab, video and authenticated feed tests. Align event timestamps with presentation in Instruments. Capture the app and associated WebKit processes separately from the controls. Investigate the text CPU spike and the 517 ms gallery hitch before claiming a speedup.
3. Compare full glass against a temporary simplified material while moving, with a 150 ms restoration delay. Try toolbar isolation separately. Retain only changes that reduce reproducible hitches without harming legibility or input response.
4. Compare CSS and native WKWebView zoom at 110% with each CrispType preset and typography disabled. Check fixed-position content, accessibility and video. Keep the SwiftUI integration unless the paired trials identify a measurable bottleneck.
5. Exercise 20 or more tabs, memory pressure and rapid navigation cancellation. Measure preview cache residency and background WebKit activity. Recheck the 16.67 and 8.33 ms budgets, investigate every gap above 33 ms and require less than 5 ms/s of hitches.
