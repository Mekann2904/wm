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

- **Process CPU utilization** dropped from **34.41% to 3.60%** (**9.56×** reduction, −89.5%).
- **Estimated process power** dropped from **33.32 mW to 3.17 mW** (**10.51×** reduction, −90.5%).
- **Synchronous median tick latency (p50)** dropped from **1,048.8 µs to 209.0 µs** (**5.02×** faster, −80.1%).
- **Tail tick latency (p95, including reconcile)** dropped from **3,168.9 µs to 711.6 µs** (**4.45×** faster, −77.5%; up to **7.36×** faster at 36 windows).
- **99th-percentile tick latency (p99)** dropped from **3,240.5 µs to 746.6 µs** (**4.34×** faster, −77.0%; up to **6.96×** faster at 36 windows).
- **Column-switch burst throughput (`--bench-layout` burst, 150,000 commands)** improved from **469.7 ms to 108.5 ms** (**4.33×** faster, −76.9%; p50 **3.04 µs → 0.71 µs**, p95 **3.46 µs → 0.75 µs**, p99 **3.50 µs → 0.92 µs**).

## Two simulated 60 Hz displays (`--bench-dual`)

Two `2560×1440@1x` displays paced at 60 Hz (120 ticks and 20 full reconciles per 2-second round, 5 rounds median). Each tick switches column density on both displays while the per-application write lane drains frames asynchronously and reports results back to the main queue.

![Dual 60 Hz Display Tick Latency](images/bench-dual-latency.svg)

![Dual 60 Hz Display CPU Usage and Power](images/bench-dual-cpu-energy.svg)

### Latency (median of 5 rounds)

| Windows | p50 Before | p50 After | Speedup | p95 Before | p95 After | Speedup | p99 Before | p99 After | Speedup |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 215.4 µs | 47.0 µs | **4.58×** | 1,696.5 µs | 230.5 µs | **7.36×** | 1,775.3 µs | 255.1 µs | **6.96×** |
| 72 | 468.8 µs | 81.1 µs | **5.78×** | 1,983.9 µs | 315.0 µs | **6.30×** | 2,031.2 µs | 365.9 µs | **5.55×** |
| 144 | 606.5 µs | 120.2 µs | **5.05×** | 2,362.0 µs | 444.3 µs | **5.32×** | 2,471.1 µs | 495.4 µs | **4.99×** |
| 288 | 1,048.8 µs | 209.0 µs | **5.02×** | 3,168.9 µs | 711.6 µs | **4.45×** | 3,240.5 µs | 746.6 µs | **4.34×** |

### CPU, power, and memory (median of 5 rounds)

| Windows | CPU Before | CPU After | Reduction | Power Before | Power After | Reduction | Footprint Before | Footprint After |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 8.14% | 1.51% | **5.39×** (−81.4%) | 6.65 mW | 1.15 mW | **5.78×** (−82.7%) | 3.53 MiB | 4.02 MiB |
| 72 | 12.23% | 1.84% | **6.65×** (−85.0%) | 10.28 mW | 1.52 mW | **6.76×** (−85.2%) | 4.05 MiB | 4.55 MiB |
| 144 | 20.16% | 2.51% | **8.03×** (−87.5%) | 17.57 mW | 2.19 mW | **8.02×** (−87.5%) | 4.66 MiB | 5.08 MiB |
| 288 | 34.41% | 3.60% | **9.56×** (−89.5%) | 33.32 mW | 3.17 mW | **10.51×** (−90.5%) | 5.64 MiB | 5.83 MiB |

## Single-display layout switching (`--bench-layout`)

30-window fixture alternating 2 → 3 → 4 columns (median of 5 rounds). `burst` runs 150,000 synchronous commands back-to-back; `60hz` schedules 120 commands over 2 seconds.

| Mode | Metric | Before | After | Change |
|---|---|---:|---:|---:|
| `burst` (150k cmds) | Wall / CPU time | 469.67 ms | 108.52 ms | **4.33×** (−76.9%) |
| `burst` (150k cmds) | p50 latency | 3.04 µs | 0.71 µs | **4.28×** (−76.6%) |
| `burst` (150k cmds) | p95 latency | 3.46 µs | 0.75 µs | **4.61×** (−78.3%) |
| `burst` (150k cmds) | p99 latency | 3.50 µs | 0.92 µs | **3.80×** (−73.7%) |
| `burst` (150k cmds) | Total energy | 2,536.3 mJ | 725.8 mJ | **3.49×** (−71.4%) |
| `60hz` (120 cmds / 2s) | p50 latency | 39.71 µs | 16.50 µs | **2.41×** (−58.4%) |
| `60hz` (120 cmds / 2s) | p95 latency | 74.21 µs | 37.75 µs | **1.97×** (−49.1%) |
| `60hz` (120 cmds / 2s) | CPU utilization | 0.34% | 0.20% | **1.70×** (−41.2%) |
| `60hz` (120 cmds / 2s) | Estimated power | 0.23 mW | 0.12 mW | **1.92×** (−47.8%) |

## Microbenchmarks

| Benchmark | Metric | Before | After |
|---|---|---:|---:|
| `--bench` | `dirty_full` (30 win reconcile + relayout) | 23.2 µs | **10.8 µs** (**2.15×**) |
| `--bench` | `idle_small` (5 win reconcile) | 8.3 µs | **5.8 µs** (**1.43×**) |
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
3. **Fused zero-allocation layout publication & reconciliation fast paths** ([EngineSlide.swift](../Sources/WmKernel/Engine/EngineSlide.swift), [EnginePublication.swift](../Sources/WmKernel/Engine/EnginePublication.swift), [EngineNavigation.swift](../Sources/WmKernel/Engine/EngineNavigation.swift), [EngineFocus.swift](../Sources/WmKernel/Engine/EngineFocus.swift), [EngineSpace.swift](../Sources/WmKernel/Engine/EngineSpace.swift), [EngineSelection.swift](../Sources/WmKernel/Engine/EngineSelection.swift), [EngineReconcile.swift](../Sources/WmKernel/Engine/EngineReconcile.swift), [EngineRecovery.swift](../Sources/WmKernel/Engine/EngineRecovery.swift), [EnginePersistence.swift](../Sources/WmKernel/Engine/EnginePersistence.swift), [WorkspaceStore.swift](../Sources/WmKernel/Spaces/WorkspaceStore.swift), [RegionAsks.swift](../Sources/WmKernel/Engine/RegionAsks.swift))
   - Added a fused zero-`Dictionary`, zero-`Set` `publishLayout` fast path for ordinary column layouts that computes target boxes, tracks ordered key stability via `lastLayoutBoxOrder`, folds floating-window writes with shared `MonitorPublishContext`, and dispatches a single `enqueueBatch`.
   - Added zero-allocation uniform-column fast paths in `park`, `selectFocusedPage`, `pruneGroupsKeepingThePage`, and `hasVisibleDrift`, in-place `setVisibleColumns` cache updates, single-PID fast path in `observeKnownApps`, and an empty-check short-circuit in `graftRelocatedDetachedContexts`.
   - Changed `Engine.regionAsks` and `Engine.changes` from `lazy var` to `let` constants, mirrored `regionRestoration?.reservation` onto `RegionAsks.vacantReservation`, added `WorkspaceStore.workspace(monitorID:index:)`, and batched in-flight/constraint checks in `hasVisibleDrift` and `repairInactiveParking` under a single `cacheLock`.
4. **Notification-driven platform queries & trace overhead** ([DarwinPlatform.swift](../Sources/WmDarwin/DarwinPlatform.swift), [Trace.swift](../Sources/WmCore/Support/Trace.swift))
   - Registered a `NSWorkspace.shared.observe(\.frontmostApplication)` KVO observer in `DarwinPlatform.init()` paired with weak-identity (`===`) PID memoization, eliminating repeated ~800 µs LaunchServices `_LSCopyApplicationInformation` XPC round-trips during reconciles.
   - Registered `NSWorkspace` sleep/wake/session and `DistributedNotificationCenter` screen-lock/unlock observers in `DarwinPlatform.init()` to invalidate the `sessionIsBlind` cache immediately on state transitions, allowing a 5-second monotonic fallback TTL that eliminates SkyLight `SLSessionCopyCurrentDictionary` XPC stalls from `p99` tail latency.
   - Switched `Trace`'s 500 ms marker-stat interval check to monotonic uptime nanoseconds.

## Reproducing these results

```sh
swift build -c release --product wm-diagnostics
.build/release/wm-diagnostics --bench-dual
.build/release/wm-diagnostics --bench-layout
.build/release/wm-diagnostics --bench
.build/release/wm-diagnostics --bench-frontmost --iterations 50
```

See [development.md](development.md#benchmarks) for benchmark methodology and live desktop observation tools.
