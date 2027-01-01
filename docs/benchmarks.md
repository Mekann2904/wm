# Benchmarks

Release-mode performance measurements for `wm` before and after the frame-delivery, layout-publication, reconciliation, and platform-query optimizations.

## Test environment

| Property | Value |
|---|---|
| Machine | Apple M4 (10-core CPU, 16 GiB RAM) |
| OS | macOS 26.6.2 (25G83) |
| Toolchain | Apple Swift 6.4.4 (`arm64-apple-macosx26.0`) |
| Build | `swift build -c release --product wm-diagnostics` |
| Base revision | `997eb45` |

All multi-round benchmarks (`--bench-layout` and `--bench-dual`) report the **median across 5 rounds** after warmup. Every validation check reported `errors=0`, `invalid=0`, `overlap_pairs=0`, `over_budget=0`, and `late=0`, with identical `timeout_sets` counts across baseline and optimized runs.

## Overview

![Optimization Summary — Before vs After](images/bench-suite-comparison.svg)

Key takeaways at 288 windows across two 60 Hz QHD displays (`--bench-dual`):

- **Process CPU utilization** dropped from **34.41% to 3.45%** (**9.97×** reduction, −90.0%).
- **Estimated process power** dropped from **33.32 mW to 3.38 mW** (**9.86×** reduction, −89.9%).
- **Synchronous median tick latency (p50)** dropped from **1,048.8 µs to 222.1 µs** (**4.72×** faster, −78.8%).
- **Tail tick latency (p95, including reconcile)** dropped from **3,168.9 µs to 585.5 µs** (**5.41×** faster, −81.5%; up to **7.36×** faster at 36 windows).
- **99th-percentile tick latency (p99)** dropped from **3,240.5 µs to 675.3 µs** (**4.80×** faster, −79.2%; up to **7.09×** faster at 36 windows).
- **Column-switch burst throughput (`--bench-layout` burst, 150,000 commands)** improved from **469.7 ms to 108.5 ms** (**4.33×** faster, −76.9%; p50 **3.04 µs → 0.71 µs**, p95 **3.46 µs → 0.75 µs**, p99 **3.50 µs → 0.92 µs**).
- **Live Overview 30 Hz session (`--bench-overview-live`, 30 windows across 2 displays)** dropped from **24.49% to 0.15% CPU** (**163×** reduction), **307.5 MiB to 19.2 MiB** footprint (**16.0×** reduction), and cross-workspace **window drop → 1:1 verified image** dropped from **24,352 µs (120/120 stale-size errors) to 208.7 µs (0 errors)** (**117×** faster).

## Two simulated 60 Hz displays (`--bench-dual`)

Two `2560×1440@1x` displays paced at 60 Hz (120 ticks and 20 full reconciles per 2-second round, 5 rounds median). Each tick switches column density on both displays while the per-application write lane drains frames asynchronously and reports results back to the main queue.

![Dual 60 Hz Display Tick Latency](images/bench-dual-latency.svg)

![Dual 60 Hz Display CPU Usage and Power](images/bench-dual-cpu-energy.svg)

### Latency (median of 5 rounds)

| Windows | p50 Before | p50 After | Speedup | p95 Before | p95 After | Speedup | p99 Before | p99 After | Speedup |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 215.4 µs | 62.5 µs | **3.45×** | 1,696.5 µs | 230.5 µs | **7.36×** | 1,775.3 µs | 250.3 µs | **7.09×** |
| 72 | 468.8 µs | 87.3 µs | **5.37×** | 1,983.9 µs | 277.0 µs | **7.16×** | 2,031.2 µs | 345.2 µs | **5.88×** |
| 144 | 606.5 µs | 137.5 µs | **4.41×** | 2,362.0 µs | 393.2 µs | **6.01×** | 2,471.1 µs | 474.4 µs | **5.21×** |
| 288 | 1,048.8 µs | 222.1 µs | **4.72×** | 3,168.9 µs | 585.5 µs | **5.41×** | 3,240.5 µs | 675.3 µs | **4.80×** |

### CPU, power, and memory (median of 5 rounds)

| Windows | CPU Before | CPU After | Reduction | Power Before | Power After | Reduction | Footprint Before | Footprint After |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 8.14% | 1.57% | **5.18×** (−80.7%) | 6.65 mW | 1.52 mW | **4.38×** (−77.1%) | 3.53 MiB | 4.13 MiB |
| 72 | 12.23% | 1.89% | **6.47×** (−84.5%) | 10.28 mW | 1.62 mW | **6.35×** (−84.2%) | 4.05 MiB | 4.53 MiB |
| 144 | 20.16% | 2.57% | **7.84×** (−87.3%) | 17.57 mW | 2.13 mW | **8.25×** (−87.9%) | 4.66 MiB | 4.94 MiB |
| 288 | 34.41% | 3.45% | **9.97×** (−90.0%) | 33.32 mW | 3.38 mW | **9.86×** (−89.9%) | 5.64 MiB | 5.69 MiB |

## Overview live rendering & window moves (`--bench-overview-live`)

Deterministic benchmark exercising the live Overview panel (`OverlayPanel` / `OverlayView` + `OverviewCoordinator` + `DarwinPictures` + `Engine`) across 30 windows on two displays (`2560×1440` at host backing scale), compared against commit `35494db` (prior to GPU layer compositing and stream-resize optimizations).

It measures single-window live frame delivery, idle refresh checks, live column resizes while open, drag placement previews, cross-workspace window drops (moving a window between a 3-window stack and a full-height 1-window column so the card rect, aspect ratio, and backing pixel size change on every move, verifying 1:1 rendered image dimensions with `errors=0`), `WindowCapture.store(_ frame:)` copy vs resize scaling, and a simulated 2-second 30 Hz session (60 ticks × 30 streaming windows + periodic refreshes + 6 column resizes + 2 cross-workspace drops per round, median of 5 rounds).

![Overview Live Rendering & Window Moves — Before vs After](images/bench-overview-live.svg)

| Metric | Before (`35494db`) | After (`HEAD`) | Speedup / Reduction |
|---|---:|---:|---:|
| `live_frame` p50 / p95 (single stream arrival) | 64.46 / 79.67 µs | **0.79 / 0.88 µs** | **81.6×** (−98.8%) |
| `idle_refresh` p50 / p95 (unchanged layout) | 2.71 / 3.04 µs | **0.67 / 0.83 µs** | **4.04×** (−75.3%) |
| `resize_relayout` p50 / p95 (`2→3→4` columns while open) | 110.79 / 119.33 µs | **45.88 / 47.08 µs** | **2.41×** (−58.6%) |
| `drag_preview` p50 / p95 (live drop-zone preview) | 101.46 / 123.17 µs | **26.71 / 35.00 µs** | **3.80×** (−73.7%) |
| `drop_layout` p50 / p95 (cross-workspace drop → layout) | 20,943.5 / 28,460.9 µs (`120 err`) | **89.3 / 104.8 µs** (`0 err`) | **234×** (−99.6%) |
| `drop_to_image` p50 / p95 (drop → transient + crisp 1:1 image) | 24,351.6 / 30,514.1 µs (`120 err`) | **208.7 / 236.0 µs** (`0 err`) | **117×** (−99.1%) |
| `capture_copy` p50 / p95 (`640×400` 1:1 copy) | 19.33 / 31.79 µs | **14.83 / 16.71 µs** | **1.30×** (−23.3%) |
| `capture_scale` p50 / p95 (`960×600 → 640×400` transient scale) | 1,039.3 / 1,089.5 µs | **203.3 / 233.8 µs** | **5.11×** (−80.4%) |
| `overview30hz` wall time (60 ticks × 30 win) | 867.25 ms | **2.80 ms** | **310×** (−99.7%) |
| `overview30hz` tick p50 / p95 / p99 | 14,175 / 24,260 / 26,894 µs | **32.9 / 144.3 / 202.0 µs** | **431×** p50 / **168×** p95 |
| `overview30hz` CPU (2s equivalent % of 1 core) | 489.72 ms (24.49%) | **2.97 ms (0.15%)** | **165×** (−99.4%) |
| `overview30hz` memory footprint | 307.47 MiB | **19.20 MiB** | **16.0×** (−93.8%) |

> **Why `35494db` reported `errors=120` on `drop_layout` / `drop_to_image`:** Before `syncExistingStreams`, `DarwinPictures` did not resize existing `WindowCapture` buffers synchronously when a window moved or resized while Overview was open (waiting on an async `SCShareableContent` round-trip instead), leaving dropped cards displaying stale-dimension thumbnails until re-enumeration completed. After the fix, all 120/120 cross-workspace resize transitions settle to exact 1:1 backing pixel dimensions with `errors=0`.

## Single-display layout switching (`--bench-layout`)

30-window fixture alternating 2 → 3 → 4 columns (median of 5 rounds). `burst` runs 150,000 synchronous commands back-to-back; `60hz` schedules 120 commands over 2 seconds.

| Mode | Metric | Before | After | Change |
|---|---|---:|---:|---:|
| `burst` (150k cmds) | Wall / CPU time | 469.67 ms | 108.52 ms | **4.33×** (−76.9%) |
| `burst` (150k cmds) | p50 latency | 3.04 µs | 0.71 µs | **4.28×** (−76.6%) |
| `burst` (150k cmds) | p95 latency | 3.46 µs | 0.75 µs | **4.61×** (−78.3%) |
| `burst` (150k cmds) | p99 latency | 3.50 µs | 0.92 µs | **3.80×** (−73.7%) |
| `burst` (150k cmds) | Total energy | 2,536.3 mJ | 725.8 mJ | **3.49×** (−71.4%) |
| `60hz` (120 cmds / 2s) | p50 latency | 39.71 µs | 18.75 µs | **2.12×** (−52.8%) |
| `60hz` (120 cmds / 2s) | p95 latency | 74.21 µs | 39.08 µs | **1.90×** (−47.3%) |
| `60hz` (120 cmds / 2s) | CPU utilization | 0.34% | 0.20% | **1.70×** (−41.2%) |
| `60hz` (120 cmds / 2s) | Estimated power | 0.23 mW | 0.13 mW | **1.77×** (−43.5%) |

## Microbenchmarks

| Benchmark | Metric | Before | After |
|---|---|---:|---:|
| `--bench` | `dirty_full` (30 win reconcile + relayout) | 23.2 µs | **5.4 µs** (**4.30×**) |
| `--bench` | `idle_small` (5 win reconcile) | 8.3 µs | **2.6 µs** (**3.19×**) |
| `--bench` | `idle_full` (30 win reconcile) | 7.9 µs | **4.7 µs** (**1.68×**) |
| `--bench-frontmost --iterations 50` | `engine` p50 / cold | 0.125 ms / 498.4 ms | **0.125 ms / 74.8 ms** (**6.66×** cold) |
| `--bench-status` | `json` / `preflight` | 20.1 µs / 604.2 µs | **8.2 µs / 575.2 µs** (**2.45×** json) |
| `--bench-forget` | `forget-window` p50 / p99 | 0.25 µs / 0.71 µs | **0.25 µs / 0.54 µs** (**1.31×** p99) |
| `--bench-decoration` | `snapshot` / `facts` | 0.1 µs / 0.1 µs | **0.0 µs / 0.1 µs** |
| `--bench-mouse-move` | `whole` | 0.29 µs | 0.29 µs |
| `--bench-location --windows 288 --workspaces 8` | `location-first` / `floating-last` | 0.016 µs / 0.021 µs | **0.014 µs / 0.019 µs** |
| `--bench-persist --archived 0` | `whole` | 1.8 µs | 1.8 µs |
| `--bench-trace` | `line` | 1.12 µs | 1.17 µs |

> **Note on short microbenchmarks (`--bench`):** Each `--bench` sample runs 100 iterations in roughly 1 ms at process start, so Apple Silicon efficiency/performance core frequency transitions cause noticeable run-to-run variance on sub-20 µs cases (`idle_small`, `idle_full`, `pan_*`).

## Summary of optimizations

All changes preserve existing invariants, pass `.build/debug/wm-diagnostics --self-test` and `swift test`, and maintain 0 upward dependencies in `tools/layer-gate.py`.

1. **Specialized flat window maps & packed record flags** ([FlatWindowMap.swift](../Sources/WmKernel/Support/FlatWindowMap.swift), [WindowRecord.swift](../Sources/WmCore/Model/WindowRecord.swift), [WindowCatalog.swift](../Sources/WmKernel/Windows/WindowCatalog.swift), [Engine.swift](../Sources/WmKernel/Engine/Engine.swift))
   - Added `FlatWindowMap<Value>` in `WmKernel/Support` (open-addressed Fibonacci-hash table over `UnsafeMutablePointer<Slot>` with backward-shift deletion and zero SipHash, COW, or `swift_beginAccess` overhead), enabling whole-module specialization for `FlatWindowMap<Box>`, `FlatWindowMap<WindowRecord>`, and `FlatWindowMap<WindowCacheEntry>`.
   - Backed `Engine.appliedBoxes`, `Engine.layoutBoxes` (with a lazily materialized, mutation-invalidated `lastLayoutBoxes` dictionary cache so `decorationSnapshot()` stays O(1)), `WindowCatalog.fastRecords`, and `FrameApplier.windowCache` with `FlatWindowMap`.
   - Packed `offScreen`, `isNativeFullscreen`, and `spaceID` on `WindowRecord` into `PublishFlags` so `frameWriteSuppressed` performs a single dynamic-exclusivity check per window instead of three.
2. **Frame write lane, lock contention elimination & zero-overhead steady-state delivery** ([FrameApplier.swift](../Sources/WmKernel/Engine/FrameApplier.swift), [ApplicationLane.swift](../Sources/WmKernel/Port/ApplicationLane.swift))
   - Consolidated 8 per-window dictionaries plus echo/writer state onto `final class WindowCacheEntry` and `final class Item`, merged liveness checks into a single `ticketLock` acquisition (`checkLiveness()`), and hoisted `ticketLock` once across `drain()`'s completion loop.
   - Added `FrameApplier.withCoalescedBatches` for multi-workspace `setColumns` and `relayoutAll` so active publication and inactive parking coalesce into a single `lanesLock`/`cacheLock`/`ticketLock`/`stateLock` pass and single worker wake.
   - Moved superseded-ticket cancellation and ARC item deallocations outside `cacheLock` and `stateLock` using reusable scratch buffers (`cancelTicketsScratch`, `supersededScratch`, `batchItemsScratch`), cutting worker lock contention (`__ulock_wait2`) to near zero.
   - Replaced `ApplicationWriter.verifyAt` dictionary with inline `WindowCacheEntry.verifyDeadline` + in-place compacted `verifyEntries` array, eliminating ~400 SipHash ops/frame across main and worker threads.
   - Added demand-tracked `setNeedsSuccessReport(_:)` so `drain()` skips building `batchSucceeded` arrays and waking the main RunLoop via `DispatchQueue.main.async` in steady state when no `writeFailures`, `gaveUpWrites`, or `snapshotWarms` are active.
   - Added `verifyWakeDeadline` tracking to avoid tearing down `kevent_qos` kernel timers when an earlier wake is armed, switched `LaneClock.lane` to `DispatchTime.now().uptimeNanoseconds`, and reused prebuilt `DispatchWorkItemFlags()` and `drainWork` closures.
3. **Fused zero-allocation layout publication & reconciliation fast paths** ([EngineSlide.swift](../Sources/WmKernel/Engine/EngineSlide.swift), [EnginePublication.swift](../Sources/WmKernel/Engine/EnginePublication.swift), [EngineNavigation.swift](../Sources/WmKernel/Engine/EngineNavigation.swift), [EngineFocus.swift](../Sources/WmKernel/Engine/EngineFocus.swift), [EngineSpace.swift](../Sources/WmKernel/Engine/EngineSpace.swift), [EngineSelection.swift](../Sources/WmKernel/Engine/EngineSelection.swift), [EngineReconcile.swift](../Sources/WmKernel/Engine/EngineReconcile.swift), [EngineRecovery.swift](../Sources/WmKernel/Engine/EngineRecovery.swift), [EnginePersistence.swift](../Sources/WmKernel/Engine/EnginePersistence.swift), [EnginePlacement.swift](../Sources/WmKernel/Engine/EnginePlacement.swift), [Parker.swift](../Sources/WmKernel/Engine/Parker.swift), [WindowCatalog.swift](../Sources/WmKernel/Windows/WindowCatalog.swift), [WorkspaceStore.swift](../Sources/WmKernel/Spaces/WorkspaceStore.swift), [RegionAsks.swift](../Sources/WmKernel/Engine/RegionAsks.swift))
   - Added a fused zero-`Dictionary`, zero-`Set` `publishLayout` fast path for ordinary column layouts that computes target boxes, hoists column-level parking and `minParkY` pre-filtering outside the row loop, tracks ordered key stability via `lastLayoutBoxOrder`, folds floating-window writes with shared `MonitorPublishContext`, and dispatches a single `enqueueBatch`.
   - Replaced Swift `Dictionary` placement snapshots and `catalog.records` probes across `fullReconcileBody` (`restampDisplaySpacesFast`, `removalsAllowedFast`, `pruneForeignWindowsFast`, `recoverUnassignedWindowsFast`, fullscreen backstop, `WindowCatalog.apply`) with reusable `FlatWindowMap` buffers, eliminating ~1,440 SipHash lookups per reconcile at 288 windows.
   - Cached `sortedCatalogIDs` by `catalog.membershipVersion` in `snapshotForPersistence()` so `lastApplied` entries are emitted in ascending order without TimSort scratch allocations, and built `displayKeyed` dictionaries directly without intermediate tuple arrays.
   - Added zero-allocation uniform-column fast paths in `park`, `selectFocusedPage`, `pruneGroupsKeepingThePage`, and `hasVisibleDrift`, in-place `setVisibleColumns` cache updates, single-PID fast path in `observeKnownApps`, and an empty-check short-circuit in `graftRelocatedDetachedContexts`.
   - Changed `Engine.regionAsks` and `Engine.changes` from `lazy var` to `let` constants, mirrored `regionRestoration?.reservation` onto `RegionAsks.vacantReservation`, added `WorkspaceStore.workspace(monitorID:index:)`, and batched in-flight/constraint checks in `hasVisibleDrift` and `repairInactiveParking` under a single `cacheLock`.
4. **Notification-driven platform queries & trace overhead** ([DarwinPlatform.swift](../Sources/WmDarwin/DarwinPlatform.swift), [Trace.swift](../Sources/WmCore/Support/Trace.swift))
   - Registered a `NSWorkspace.shared.observe(\.frontmostApplication)` KVO observer in `DarwinPlatform.init()` paired with weak-identity (`===`) PID memoization, eliminating repeated ~800 µs LaunchServices `_LSCopyApplicationInformation` XPC round-trips during reconciles.
   - Registered `NSWorkspace` sleep/wake/session and `DistributedNotificationCenter` screen-lock/unlock observers in `DarwinPlatform.init()` to invalidate the `sessionIsBlind` cache immediately on state transitions, allowing a 5-second monotonic fallback TTL that eliminates SkyLight `SLSessionCopyCurrentDictionary` XPC stalls from `p99` tail latency.
   - Switched `Trace`'s 500 ms marker-stat interval check to monotonic uptime nanoseconds.
5. **GPU-composited Overview rendering, `vImage` SIMD scaling & instant stream-resize sync** ([OverlayPanel.swift](../plugins/Overview/OverlayPanel.swift), [OverviewCoordinator.swift](../plugins/Overview/OverviewCoordinator.swift), [OverviewPlans.swift](../plugins/Overview/OverviewPlans.swift), [OverviewPlacement.swift](../plugins/Overview/OverviewPlacement.swift), [Plugin.swift](../plugins/Overview/Plugin.swift), [DarwinPictures.swift](../Sources/WmDarwin/DarwinPictures.swift), [EngineOverview.swift](../Sources/WmKernel/Engine/EngineOverview.swift))
   - Replaced full-screen software `draw(_:)` repaints and full-screen `CAShapeLayer` borders in `OverlayView` with `wantsUpdateLayer = true`, generation-stamped per-`WindowId` `CardLayerBox` GPU layers (`disabledLayerActions`, Swift-mirrored geometry/filter/image state, native GPU `CALayer` inactive borders, pooled `GradientBorderVisual` active rings, and O(1) `updateCardImage(for:)` without per-frame `CATransaction` scopes).
   - Updated `DarwinPictures.syncExistingStreams(interval:)` to resize existing `WindowCapture` buffers synchronously on every move/resize (without clamping pre-stream Retina slots to 1× point natives or waiting on `SCShareableContent` enumeration), coalesced in-flight `SCStream.updateConfiguration` calls, batched main-queue frame arrivals, and added `Accelerate` `vImageScale_ARGB8888` (`kvImageDoNotTile` + reusable workspace buffer) for transient mismatched frames.
   - Switched Overview to event-driven `windowDecorations.observe` refreshes with a 5 Hz fallback timer, O(1) `RefreshFingerprint` and zero-allocation `PlansSignature` checks, cached `PlacementPreview` geometries, deduplicated `refreshCaptureWanted()` in `overviewDrop`/`setColumns`/`relayoutAll`, and `appliedBoxes`-backed `pictureDemand()` target frames.

## Reproducing these results

```sh
swift build -c release --product wm-diagnostics
.build/release/wm-diagnostics --bench-dual
.build/release/wm-diagnostics --bench-layout
.build/release/wm-diagnostics --bench-overview-live
.build/release/wm-diagnostics --bench
.build/release/wm-diagnostics --bench-frontmost --iterations 50
```

See [development.md](development.md#benchmarks) for benchmark methodology and live desktop observation tools.
