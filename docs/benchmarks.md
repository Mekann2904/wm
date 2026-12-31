# Benchmarks

Release-mode performance measurements for `wm` before and after the frame-delivery, layout-publication, and platform-query optimizations.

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

- **Process CPU utilization** dropped from **34.41% to 9.11%** (**3.78×** reduction, −73.5%).
- **Estimated process power** dropped from **33.32 mW to 8.02 mW** (**4.15×** reduction, −75.9%).
- **Synchronous median tick latency (p50)** dropped from **1,048.8 µs to 638.1 µs** (**1.64×** faster, −39.2%).
- **Tail tick latency (p95, including reconcile)** dropped from **3,168.9 µs to 1,742.0 µs** (**1.82×** faster, −45.0%).
- **Column-switch burst throughput (`--bench-layout` burst, 150,000 commands)** improved from **469.7 ms to 306.0 ms** (**1.53×** faster; p50 **3.04 µs → 1.96 µs**).

## Two simulated 60 Hz displays (`--bench-dual`)

Two `2560×1440@1x` displays paced at 60 Hz (120 ticks and 20 full reconciles per 2-second round, 5 rounds median). Each tick switches column density on both displays while the per-application write lane drains frames asynchronously and reports results back to the main queue.

![Dual 60 Hz Display Tick Latency](images/bench-dual-latency.svg)

![Dual 60 Hz Display CPU Usage and Power](images/bench-dual-cpu-energy.svg)

### Latency (median of 5 rounds)

| Windows | p50 Before | p50 After | Speedup | p95 Before | p95 After | Speedup | p99 Before | p99 After | Speedup |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 215.4 µs | 119.0 µs | **1.81×** | 1,696.5 µs | 833.3 µs | **2.04×** | 1,775.3 µs | 1,443.9 µs | **1.23×** |
| 72 | 468.8 µs | 214.6 µs | **2.18×** | 1,983.9 µs | 938.5 µs | **2.11×** | 2,031.2 µs | 1,604.2 µs | **1.27×** |
| 144 | 606.5 µs | 365.6 µs | **1.66×** | 2,362.0 µs | 1,210.2 µs | **1.95×** | 2,471.1 µs | 1,926.9 µs | **1.28×** |
| 288 | 1,048.8 µs | 638.1 µs | **1.64×** | 3,168.9 µs | 1,742.0 µs | **1.82×** | 3,240.5 µs | 2,447.0 µs | **1.32×** |

### CPU, power, and memory (median of 5 rounds)

| Windows | CPU Before | CPU After | Reduction | Power Before | Power After | Reduction | Footprint Before | Footprint After |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 36 | 8.14% | 3.09% | **2.63×** (−62.0%) | 6.65 mW | 2.34 mW | **2.84×** (−64.8%) | 3.53 MiB | 3.61 MiB |
| 72 | 12.23% | 4.14% | **2.95×** (−66.1%) | 10.28 mW | 3.29 mW | **3.12×** (−68.0%) | 4.05 MiB | 4.17 MiB |
| 144 | 20.16% | 5.95% | **3.39×** (−70.5%) | 17.57 mW | 4.93 mW | **3.56×** (−71.9%) | 4.66 MiB | 4.66 MiB |
| 288 | 34.41% | 9.11% | **3.78×** (−73.5%) | 33.32 mW | 8.02 mW | **4.15×** (−75.9%) | 5.64 MiB | 5.41 MiB |

## Single-display layout switching (`--bench-layout`)

30-window fixture alternating 2 → 3 → 4 columns (median of 5 rounds). `burst` runs 150,000 synchronous commands back-to-back; `60hz` schedules 120 commands over 2 seconds.

| Mode | Metric | Before | After | Change |
|---|---|---:|---:|---:|
| `burst` (150k cmds) | Wall / CPU time | 469.67 ms | 306.02 ms | **1.53×** (−34.8%) |
| `burst` (150k cmds) | p50 latency | 3.04 µs | 1.96 µs | **1.55×** (−35.5%) |
| `burst` (150k cmds) | p95 latency | 3.46 µs | 2.33 µs | **1.48×** (−32.7%) |
| `burst` (150k cmds) | p99 latency | 3.50 µs | 2.38 µs | **1.47×** (−32.0%) |
| `60hz` (120 cmds / 2s) | p50 latency | 39.71 µs | 31.96 µs | **1.24×** (−19.5%) |
| `60hz` (120 cmds / 2s) | CPU utilization | 0.34% | 0.31% | **1.10×** (−8.8%) |
| `60hz` (120 cmds / 2s) | Estimated power | 0.23 mW | 0.18 mW | **1.28×** (−21.7%) |

## Microbenchmarks

| Benchmark | Metric | Before | After |
|---|---|---:|---:|
| `--bench` | `dirty_full` (30 win reconcile + relayout) | 23.2 µs | 21.1 µs (15.7 µs warm) |
| `--bench-frontmost --iterations 50` | `engine` p50 / mean | 0.125 ms / 0.266 ms | **0.083 ms / 0.231 ms** |
| `--bench-status` | `json` / `preflight` | 20.1 µs / 604.2 µs | **18.9 µs / 573.7 µs** |
| `--bench-forget` | `forget-window` p50 / p99 | 0.25 µs / 0.71 µs | **0.25 µs / 0.54 µs** |
| `--bench-mouse-move` | `whole` | 0.29 µs | 0.29 µs |
| `--bench-location --windows 288 --workspaces 8` | `location-first` / `floating-last` | 0.016 µs / 0.021 µs | 0.014 µs / 0.019 µs |
| `--bench-persist --archived 4` | `whole` | 6.2 µs | 6.6 µs |
| `--bench-trace` | `line` | 1.12 µs | 1.17 µs |

> **Note on short microbenchmarks (`--bench`):** Each `--bench` sample runs 100 iterations in roughly 1 ms at process start, so Apple Silicon efficiency/performance core frequency transitions cause noticeable run-to-run variance on sub-20 µs cases (`idle_small`, `idle_full`, `pan_*`). Warm repeats on the same binary measured `idle_small=6.8 µs` and `dirty_full=15.7 µs`.

## Summary of optimizations

All changes preserve existing invariants, pass `.build/debug/wm-diagnostics --self-test` and `swift test`, and maintain 0 upward dependencies in `tools/layer-gate.py`.

1. **Frame write lane & cache consolidation** ([FrameApplier.swift](../Sources/WmKernel/Engine/FrameApplier.swift))
   - Converted `FrameApplier.Item` from a ~120-byte struct with four ARC references into a `final class` embedding ticket cancellation state, eliminating `initializeWithCopy`/`destroy` ARC storms and per-write `WriteTicket` allocations.
   - Consolidated 8 per-window dictionaries/sets under `cacheLock` (`windowPids`, `pendingFrames`, `writeTickets`, `writeLifetimes`, `lastWritten`, `lastWrittenAt`, `lastWrittenByStream`, `constraints`) into a single `[WindowId: WindowCacheEntry]` table with O(1) `pendingCount`/`constraintCount` counters, cutting hash lookups per window from up to 9 to 1.
   - Replaced per-window `DispatchQueue.main.async` result callbacks with batched `reportBatch(succeeded:failed:)` delivery (1 main-queue hop per `drain()` instead of up to 256).
   - Batched `drain()` post-write `stateLock`, `cacheLock` (`recordLastWrittenBatch`), `Trace.Metrics`, and `scheduleVerifyWakeLocked()` updates once per drain batch, reused `lastWrittenBoxes(for:)` across ordering and writing, and sorted a value-type `OrderKey` array instead of retaining/releasing `Item` objects during TimSort.
   - Added `verifyWakeDeadline` tracking to avoid tearing down and recreating `kevent_qos` kernel timers when an earlier wake is already scheduled, reduced `queueLandingLocked` dictionary lookups via `updateValue`, and added `withReadOnlyWriteState(now:_:)` for single-lock batch queries.
2. **Batched layout publication & zero-allocation fast paths** ([EngineSlide.swift](../Sources/WmKernel/Engine/EngineSlide.swift), [EnginePublication.swift](../Sources/WmKernel/Engine/EnginePublication.swift), [Engine.swift](../Sources/WmKernel/Engine/Engine.swift), [EngineFocus.swift](../Sources/WmKernel/Engine/EngineFocus.swift), [EngineReconcile.swift](../Sources/WmKernel/Engine/EngineReconcile.swift), [EngineRecovery.swift](../Sources/WmKernel/Engine/EngineRecovery.swift))
   - Folded floating-window writes into `publishBoxes`'s single `enqueueBatch` call and batched inactive workspace `park(monitorID:workspaceIndex:)` writes.
   - Added zero-allocation uniform-column fast paths in `park(monitorID:workspaceIndex:)` and `selectFocusedPage(monitor:workspaceIndex:)` for ordinary column layouts without page groups, layout pins, or size constraints.
   - Merged `notePublishedBoxes` equality checks and map updates into a single `updateValue` pass and pre-sized `parked` sets in `resolveTargets`.
   - Batched in-flight/constraint checks in `hasVisibleDrift` and `repairInactiveParking` under a single `cacheLock` via `withReadOnlyWriteState`.
3. **Platform query & trace overhead** ([DarwinPlatform.swift](../Sources/WmDarwin/DarwinPlatform.swift), [WindowCatalog.swift](../Sources/WmKernel/Windows/WindowCatalog.swift), [Trace.swift](../Sources/WmCore/Support/Trace.swift))
   - Memoized `frontmostPID` by weak `NSRunningApplication` instance identity (`===`) while still reading `NSWorkspace.shared.frontmostApplication` on every call, avoiding repeated synchronous LaunchServices `_LSCopyApplicationInformation` XPC round-trips for the same running application instance.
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
