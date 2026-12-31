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

- **Process CPU utilization** dropped from **34.41% to 5.34%** (**6.44×** reduction, −84.5%).
- **Estimated process power** dropped from **33.32 mW to 4.41 mW** (**7.56×** reduction, −86.8%).
- **Synchronous median tick latency (p50)** dropped from **1,048.8 µs to 298.0 µs** (**3.52×** faster, −71.6%).
- **Tail tick latency (p95, including reconcile)** dropped from **3,168.9 µs to 946.1 µs** (**3.35×** faster, −70.1%; up to **5.46×** faster at 36 windows).
- **Column-switch burst throughput (`--bench-layout` burst, 150,000 commands)** improved from **469.7 ms to 160.6 ms** (**2.92×** faster, −65.8%; p50 **3.04 µs → 1.08 µs**, p95 **3.46 µs → 1.08 µs**).
- **Memory footprint at 288 windows** dropped from **5.64 MiB to 5.20 MiB** (−7.8%).

## Two simulated 60 Hz displays (`--bench-dual`)

Two `2560×1440@1x` displays paced at 60 Hz (120 ticks and 20 full reconciles per 2-second round, 5 rounds median). Each tick switches column density on both displays while the per-application write lane drains frames asynchronously and reports results back to the main queue.

![Dual 60 Hz Display Tick Latency](images/bench-dual-latency.svg)

![Dual 60 Hz Display CPU Usage and Power](images/bench-dual-cpu-energy.svg)

### Latency (median of 5 rounds)

| Windows | p50 Before | p50 After | Speedup | p95 Before | p95 After | Speedup | p99 Before | p99 After | Speedup |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 215.4 µs | 75.7 µs | **2.84×** | 1,696.5 µs | 310.7 µs | **5.46×** | 1,775.3 µs | 1,116.0 µs | **1.59×** |
| 72 | 468.8 µs | 111.7 µs | **4.20×** | 1,983.9 µs | 416.7 µs | **4.76×** | 2,031.2 µs | 1,247.8 µs | **1.63×** |
| 144 | 606.5 µs | 167.4 µs | **3.62×** | 2,362.0 µs | 580.9 µs | **4.07×** | 2,471.1 µs | 1,432.0 µs | **1.73×** |
| 288 | 1,048.8 µs | 298.0 µs | **3.52×** | 3,168.9 µs | 946.1 µs | **3.35×** | 3,240.5 µs | 1,834.4 µs | **1.77×** |

### CPU, power, and memory (median of 5 rounds)

| Windows | CPU Before | CPU After | Reduction | Power Before | Power After | Reduction | Footprint Before | Footprint After |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 8.14% | 2.47% | **3.30×** (−69.7%) | 6.65 mW | 1.77 mW | **3.76×** (−73.4%) | 3.53 MiB | 3.56 MiB |
| 72 | 12.23% | 2.99% | **4.09×** (−75.6%) | 10.28 mW | 2.21 mW | **4.65×** (−78.5%) | 4.05 MiB | 4.00 MiB |
| 144 | 20.16% | 3.80% | **5.31×** (−81.2%) | 17.57 mW | 3.04 mW | **5.78×** (−82.7%) | 4.66 MiB | 4.42 MiB |
| 288 | 34.41% | 5.34% | **6.44×** (−84.5%) | 33.32 mW | 4.41 mW | **7.56×** (−86.8%) | 5.64 MiB | 5.20 MiB |

## Single-display layout switching (`--bench-layout`)

30-window fixture alternating 2 → 3 → 4 columns (median of 5 rounds). `burst` runs 150,000 synchronous commands back-to-back; `60hz` schedules 120 commands over 2 seconds.

| Mode | Metric | Before | After | Change |
|---|---|---:|---:|---:|
| `burst` (150k cmds) | Wall / CPU time | 469.67 ms | 160.63 ms | **2.92×** (−65.8%) |
| `burst` (150k cmds) | p50 latency | 3.04 µs | 1.08 µs | **2.81×** (−64.5%) |
| `burst` (150k cmds) | p95 latency | 3.46 µs | 1.08 µs | **3.20×** (−68.8%) |
| `burst` (150k cmds) | p99 latency | 3.50 µs | 1.25 µs | **2.80×** (−64.3%) |
| `burst` (150k cmds) | Total energy | 2,536.3 mJ | 985.0 mJ | **2.57×** (−61.2%) |
| `60hz` (120 cmds / 2s) | p50 latency | 39.71 µs | 20.12 µs | **1.97×** (−49.3%) |
| `60hz` (120 cmds / 2s) | p95 latency | 74.21 µs | 43.29 µs | **1.71×** (−41.7%) |
| `60hz` (120 cmds / 2s) | CPU utilization | 0.34% | 0.22% | **1.55×** (−35.3%) |
| `60hz` (120 cmds / 2s) | Estimated power | 0.23 mW | 0.12 mW | **1.92×** (−47.8%) |

## Microbenchmarks

| Benchmark | Metric | Before | After |
|---|---|---:|---:|
| `--bench` | `dirty_full` (30 win reconcile + relayout) | 23.2 µs | **14.9 µs** (12.0 µs warm) |
| `--bench-frontmost --iterations 50` | `engine` p99 / mean / cold | 7.000 ms / 0.266 ms / 498.4 ms | **6.542 ms / 0.241 ms / 86.1 ms** |
| `--bench-status` | `json` / `preflight` | 20.1 µs / 604.2 µs | **16.6 µs / 580.6 µs** |
| `--bench-forget` | `forget-window` p50 / p99 | 0.25 µs / 0.71 µs | **0.25 µs / 0.58 µs** |
| `--bench-mouse-move` | `whole` | 0.29 µs | 0.29 µs |
| `--bench-location --windows 288 --workspaces 8` | `location-first` / `floating-last` | 0.016 µs / 0.021 µs | 0.016 µs / **0.019 µs** |
| `--bench-persist --archived 4` | `whole` | 6.2 µs | **6.1 µs** |
| `--bench-trace` | `line` | 1.12 µs | 1.17 µs |

> **Note on short microbenchmarks (`--bench`):** Each `--bench` sample runs 100 iterations in roughly 1 ms at process start, so Apple Silicon efficiency/performance core frequency transitions cause noticeable run-to-run variance on sub-20 µs cases (`idle_small`, `idle_full`, `pan_*`). Warm repeats on the same binary measured `idle_small=5.4 µs` and `dirty_full=12.0 µs`.

## Summary of optimizations

All changes preserve existing invariants, pass `.build/debug/wm-diagnostics --self-test` and `swift test`, and maintain 0 upward dependencies in `tools/layer-gate.py`.

1. **Frame write lane & per-window cache consolidation** ([FrameApplier.swift](../Sources/WmKernel/Engine/FrameApplier.swift), [ApplicationLane.swift](../Sources/WmKernel/Port/ApplicationLane.swift))
   - Converted `FrameApplier.Item` and `WindowCacheEntry` into `final class` reference types, consolidating 8 per-window dictionaries (`windowPids`, `pendingFrames`, `writeTickets`, `writeLifetimes`, `lastWritten`, `lastWrittenAt`, `lastWrittenByStream`, `constraints`) plus `pendingEchoes` and `ApplicationWriter`'s `desired`/`latest` maps directly onto `WindowCacheEntry`. Each `Item` holds a direct reference to its `WindowCacheEntry`, reducing per-window hash lookups in `enqueueBatch`, `drain`, `recordLastWrittenBatch`, and `clearPending` to a single lookup.
   - Merged `Item` and `WriteLifetime` liveness checks into a single `ticketLock` acquisition (`checkLiveness()`), decoupled ticket cancellation in `enqueueBatch` into a tight post-loop pass to eliminate worker `ticketLock` contention, and added a `hasVerify` flag on `WindowCacheEntry` to skip `verifyAt` hash deletions for non-verifiable parked windows.
   - Replaced per-window `DispatchQueue.main.async` callbacks with batched `reportBatch(succeeded:failed:)` delivery, reused scratch arrays across serial `drain()` calls (swapped into locals to eliminate Swift dynamic exclusivity checks), cached the `drainWork` closure on `ApplicationWriter`, and sorted foreground/background `OrderKey` partitions with inline insertion sort for `n <= 32`.
   - Added `verifyWakeDeadline` tracking to avoid tearing down and recreating `kevent_qos` kernel timers when an earlier wake is already armed, replaced `ProcessInfo.processInfo.systemUptime` with monotonic `DispatchTime.now().uptimeNanoseconds`, and passed prebuilt `DispatchWorkItemFlags()` to avoid `SetAlgebra.init` generic metadata lookups on every `async` and timer arm.
2. **Fused zero-allocation layout publication & exclusivity elimination** ([EngineSlide.swift](../Sources/WmKernel/Engine/EngineSlide.swift), [EnginePublication.swift](../Sources/WmKernel/Engine/EnginePublication.swift), [Engine.swift](../Sources/WmKernel/Engine/Engine.swift), [EngineFocus.swift](../Sources/WmKernel/Engine/EngineFocus.swift), [EngineSpace.swift](../Sources/WmKernel/Engine/EngineSpace.swift), [EngineSelection.swift](../Sources/WmKernel/Engine/EngineSelection.swift), [WorkspaceStore.swift](../Sources/WmKernel/Spaces/WorkspaceStore.swift), [RegionAsks.swift](../Sources/WmKernel/Engine/RegionAsks.swift), [WindowChangeInterpreter.swift](../Sources/WmKernel/Engine/WindowChangeInterpreter.swift))
   - Added a fused zero-`Dictionary`, zero-`Set` `publishLayout` fast path for ordinary column layouts that computes target boxes, tracks ordered key stability via `lastLayoutBoxOrder`, folds floating-window writes with shared `MonitorPublishContext` and `lastApplied` locals, and dispatches a single `enqueueBatch`.
   - Added zero-allocation uniform-column fast paths in `park`, `selectFocusedPage`, `pruneGroupsKeepingThePage`, and `hasVisibleDrift`, and eliminated nested closure captures and repeated `swift_beginAccess` TLS checks by hoisting read-only references and swapping mutated scratch/map storage into locals.
   - Eliminated repeated `String`-keyed `visibleColumnsByDisplay` hash lookups via a routing-invalidated per-`MonitorId` cache, added `WorkspaceStore.workspace(monitorID:index:)` to avoid copying `MonitorInfo` tuples on hot paths, removed the full-store `tiledAssignment` scan in `selectFocusedPage`, and short-circuited `raiseReservedRegionAboveSolitaryPin` when no layout pin providers are registered.
   - Changed `Engine.regionAsks` and `Engine.changes` from `lazy var` to `let` constants and mirrored `regionRestoration?.reservation` onto `RegionAsks.vacantReservation`, removing `lazy` getters and `unowned` ARC slow-path traffic from `tilingArea` and publication loops.
   - Batched in-flight/constraint checks in `hasVisibleDrift` and `repairInactiveParking` under a single `cacheLock` via `withReadOnlyWriteState` with hoisted `MonitorPublishContext` suppression checks ([EngineReconcile.swift](../Sources/WmKernel/Engine/EngineReconcile.swift), [EngineRecovery.swift](../Sources/WmKernel/Engine/EngineRecovery.swift)).
3. **Platform query & trace overhead** ([DarwinPlatform.swift](../Sources/WmDarwin/DarwinPlatform.swift), [WindowCatalog.swift](../Sources/WmKernel/Windows/WindowCatalog.swift), [Trace.swift](../Sources/WmCore/Support/Trace.swift))
   - Registered a `NSWorkspace.shared.observe(\.frontmostApplication)` KVO observer in `DarwinPlatform.init()` paired with weak-identity (`===`) PID memoization, allowing AppKit's `NSWorkspaceApplicationKVOHelper` to reuse the live `NSRunningApplication` instance across RunLoop turns and eliminating repeated ~800 µs LaunchServices `_LSCopyApplicationInformation` XPC round-trips during reconciles.
   - Extended the notification-invalidated `sessionIsBlind` cache TTL from 50 ms to 500 ms using monotonic uptime nanoseconds (`DispatchTime.now().uptimeNanoseconds`), avoiding repeated SkyLight `SLSessionCopyCurrentDictionary` XPC calls between reconciles while still invalidating immediately on all lock/sleep/wake/session notifications.
   - Avoided empty `ownerPIDs` dictionary lookups in `WindowCatalog.apply(_:)` and switched `Trace`'s 500 ms marker-stat interval check to monotonic uptime nanoseconds.

## Reproducing these results

```sh
swift build -c release --product wm-diagnostics
.build/release/wm-diagnostics --bench-dual
.build/release/wm-diagnostics --bench-layout
.build/release/wm-diagnostics --bench
.build/release/wm-diagnostics --bench-frontmost --iterations 50
```

See [development.md](development.md#benchmarks) for benchmark methodology and live desktop observation tools.
