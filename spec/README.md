# TLA+ models

Model-checked from the repository root with
`nix-shell --run 'cd spec && tlc -config <cfg> -deadlock <Module>.tla'`: the repository's `shell.nix`
supplies `tlc` from nixpkgs `tlaplus` (TLC 2.19, its own JDK), so the host needs no Java.
The flake's `spec` check runs every configuration below on every revision, on any system
(`tests/nix-spec.nix`): a `-fix` configuration ends with no error, a `-bug` configuration violates
the property named under it.

## GraftOrigin.tla

Three displays each start with one nonempty workspace. When a display
disconnects, any remaining display can host its workspaces. Reconnecting
a display reclaims the workspaces tagged with its identity.

- `graft-bug.cfg` violates `HomeWhenOnline`. Display 2 disconnects and
  display 1 takes its workspace. When display 1 also disconnects, it
  replaces the origin with 1. Display 2 returns but its workspace stays on 3.
- `graft-fix.cfg` preserves the first origin, as
  `WorkspaceStore.graftContext` does. Every workspace has an online host
  and returns home when its display reconnects.

- `graft-page-bug.cfg` violates `PageFits` on transfer to a narrower
  display. Display IDs double as column limits (1–3). A page width of
  zero means no selected page. Any workspace can select a valid page
  before disconnect or reconnect. The model omits slot geometry.
  `SelfTestPropertyEngine.engineProperty` replays creation, selecting
  three columns, and disconnecting the source display.

The Swift tests in
`SelfTestRestart.swift` also check workspace numbers, Space tags and focus.

## FocusCompletion.tla

`Sources/WmKernel/Engine/FocusController.swift` coalesces focus requests before
they start. Once a write starts, another request or a cancellation can
invalidate it while the application is responding. The model allows three
generation changes and independent replies from different application lanes.

- `focus-bug.cfg` violates `NoStaleCompletion`. A second request or cancellation
  between Start and Reply lets an obsolete write trigger window stacking.
- `focus-fix.cfg` checks the generation when the writer returns. Only the
  current request can notify the stacking callback.

The check covers the decision to notify. It cannot undo an OS write or
cancel work already dispatched to the main queue.

## Ring.tla

The ActiveBorderController lifecycle (the focused window's highlight
ring in `plugins/ActiveBorder/`, behind the `WmCore` decoration port): the display-rate tick's branch order, the layout stand-in on a
target change, query single-flight, the engine-owned dispatch
shortcut, the main-queue reply's apply guard, stop()/hideNow(), and
the environment the guards read (pointer/focus target, the
shouldTrack gates, proxy slide, retreat).

Run matrix:

- `ring-bug.cfg` (`FIX_CancelReplyOnStop = FALSE`, the pre-fix code,
  kept as the bug's proof): TLC violates `StoppedStaysHidden` in 4
  states — TickDispatch (query in flight) → Stop → QueryReply. The
  reply's guard reads engine state only, which stop() never changed,
  so it places and shows the panel at `phase = "stopped"`; with the
  ticker stopped nothing ever hides it again. This is the
  model-checked proof of the resurrected ring after daemon shutdown
  (fixed by the `stopped` flag in `replyPlacesRing` — this
  cfg now documents the shipped behavior's negative space).
- `ring-fix.cfg` (`FIX_CancelReplyOnStop = TRUE`, stop() invalidates
  pending replies — matches the shipped code since the fix): 59,386
  states, no error, `Live` intact.

Properties:

- `StoppedStaysHidden` — once stopped, the ring never appears again
  (violated pre-fix; the bug).
- `SingleFlight`, `TrackableImpliesTarget` — structural.
- `Live` (`(StableTrackable(w) /\ quiet) ~> shown = w`) — the repair's
  negative control: while running with the environment frozen on a
  trackable target, the ring shows that target (hideNow and
closed-gate ticks are transient). Fairness: the two tick actions and
  the reply are not starvable. `Stop` is disabled under `quiet` (the
  shutdown race is `StoppedStaysHidden`'s safety question, not
  liveness').

Abstracted: frames and rects (presence, not position); the fast/6-tick
stride poll gate as one nondeterministic gate; shouldTrack's seven
inputs as one boolean; the place()-time visibility gates fold into
trackable (they can only hide).

## WindowStrand.tla

The anti-strand model: can a window of a NON-active workspace end up
visible behind the active view? "Hidden" in this engine is geometry —
a corner park frame with a 1 pt sliver (`Parker`) — so a
leak is a foreign window whose real frame still sits in the tiling
area. The module models the park obligation's whole life (deferred
append at switch start, the applyRealFrames drain under the cover,
the settle drain, finishNow landings, the instant publication's
obligation inheritance, closeContextWork's outright drop on native
Space changes, Space-return restores, app frame reassertions, the
write lane's retry ladder to demote+minimize) and the 2 s reconcile
backstop with CG's occlusion conflation and the AX isMinimized
second opinion. Successor of the retired Strand.tla (2026-11-12
session workspace), re-homed and widened to every interruption path.

Run matrix (one monitor, two workspaces, two windows, R = 2, F = 2):

- `strand-fix.cfg` (both FIX TRUE, the shipped code): 194,353 states
  generated, 32,416 distinct, depth 27, no error. `Live` holds —
  every interleaving converges: once the environment freezes, each
  foreign window ends parked, demoted, or OS-hidden, and
  `ActiveVisible` rules out the inverse leak (a stale park landing on
  an active window) — the last-write-wins lane makes it structural.
- `strand-bug.cfg` (both FIX FALSE, the pre-fix pipeline kept as the
  proof): `Live` violated. Witness class 1 — SwitchAnim → Scan →
  SwitchInst → WriteLost ladder → AppRestore/Scan → quiet: the
  occlusion conflation strands the foreign window behind the active
  page forever (no healing action is even enabled). Witness class 2 —
  SwitchAnim → ContextClose → SpaceReturn → Scan → quiet: the Space
  return restores the outgoing workspace's windows at their on-screen
  slots and the dropped park obligation leaves only the reconcile.
- Attribution (scratch cfgs, not kept): FIX_Inherit = FALSE with
  FIX_Verify = TRUE still converges (66,016 distinct, no error) — the
  reconcile backstop repairs the dropped obligation within a tick;
  FIX_Inherit = TRUE with FIX_Verify = FALSE violates `Live`. So the
  occlusion second opinion is the fix that is load-bearing against
  PERMANENT stranding; the ownership transfer's value is removing the
  multi-second visible window and the settle dependency, not
  convergence itself.

Properties:

- `Live` (`quiet ~> Converged`) — the anti-strand convergence: once
  the environment freezes, every foreign-workspace window reaches a
  hidden state. Off-Space states are exempt (macOS hides the Space;
  the daemon has nothing to converge).
- `ActiveVisible` — at rest, no window of the ACTIVE workspace is
  parked or has a park write pending (the inverse leak).
- `TypeOK` — structural.

Fairness: the slide pipeline (Present/RealFrames/Complete), the write
lane (WriteLand/WriteLost), and the heal pair (HealTick/
VerifyOcclusion) are not starvable.

Abstracted: frames as on/parked/off/hidden tokens; the write lane as
a last-write-wins desired slot; the catalog scan as direct read of
window-server truth (the scan refreshes every tick); pan columns,
adoptions, prunes and publication generations belong to
WorkspaceStore.tla and FramePipeline.tla; daemon restart restore folds
into SpaceReturn's publish-active shape; a permanently stuck cover
(slide deadline never firing) is outside the model — in code the
panel carries its own deadline and the reconcile is gated only while
slides actually run.

## FramePipeline.tla

The frame-delivery pipeline behind every window animation: the
animator's per-tick dispatches, the per-application writer lane's
coherent-snapshot drains, bounded write retries, verified publication
(rewrite budget then accept), the post-animation settle, and the
failure ladder's endgame — lane surrender, engine heal re-arm, and
demotion after F final reports.

Run matrix:

- `frame.cfg` (two windows, `FS = FALSE`, the fullscreen machinery
  off): 408,461 states generated, 84,500 distinct, no error. The count
  dropped from the original 163,805 by a fidelity gate this change
  also carries: `Verify` no longer fires for demoted windows — the
  header's own "receives no further dispatches" rule the action was
  quietly violating. `Live` holds with and without those behaviors.
- `frame-fs.cfg` (one window, `FS = TRUE`, ladder budgets collapsed to
  R = V = F = 1 — the fs flips multiply the graph's interleaving depth
  and the full budgets exceed any practical bound): 694 states, 310
  distinct, no error. Checks the fullscreen constraints:

  - `NoWriteWhileFullscreen` — while `fs`, the engine holds no pending
    target (`applied` mutates only in `Drain`, which requires
    `desired # 0`). Mutation-proven: removing FsEnter's lane clear
    violates it in 3 states.
  - `ExitHeals` — `Live` with the fs exemption in
    `DeliveredAndSettled`: a flagged window owes no delivery; FsExit
    re-arms the retained slot and convergence resumes. Dual-covered
    with Settle's backfill (matching the code's two converging
    restores — the 0.6 s relayout and the reconcile), so the
    FsExit-re-arm mutation alone survives: each mechanism heals the
    other's absence.

Properties checked (both configs):

- `MonotoneDelivery` — the lane never applies an older frame after a
  newer one (the coherent snapshot plus ticket cancellation own this).
- `NoSettleUnderMotion` — the settle never runs underneath a live
  animation.
- `Live` (`Quiesced ~> DeliveredAndSettled`) — once the gesture ends,
  every window reaches its last dispatched frame and the publication
  settles, or is demoted out of the tiling after F final failure
  reports. Fairness: the settle and the animation completion are not
  starvable by lane churn.

Fullscreen modeling notes: FsEnter/FsExit are gated
`~quiet` like every other user action — an unbounded flip toggle at
quiet satisfies `WF(Next)` forever while a pending drain starves (the
Ring spec's stop-under-quiet precedent). FsEnter clears
desired/retry/verify (cancelPending); FsExit re-arms the slot target
and folds the 0.6 s restore timer into the step (the spec carries no
clocks). FsExit never re-arms a demoted window (the exit relayout
writes model members only).

Documented assumption: an app that fights placement either stops
(`stable`) or fails enough to be demoted; the probe loop against a
permanently adversarial app is bounded-rate by design (the
young-window policy).

The failure endgame is modeled because the first version of this spec
got it wrong in a way TLC accepted: `WriteFail`'s exhaustion branch
conjuncted an unconditional `retryCt` increment with a reset of the
same slot — an unsatisfiable successor that TLC prunes silently, so
the modeled "budget exhausted" transition was unreachable and `Live`
passed vacuously over exactly the failure path it claimed to cover
(found by restructuring the IF and observing a genuine counterexample
under the intended encoding). The committed action is now a real IF
over the successor, the lane's surrender reports to the engine, and
F reports demote the window — matching `scheduleRetryOrFail` +
`demoteUnlessMinimized` in the Swift sources.

Mutation checks (the invariants have teeth):

- mut1 (drain applies superseded older targets) violates `Live`.
- mut2 (settle without the motion gate) violates `NoSettleUnderMotion`.

## ScanLifetime.tla

`WindowCatalog.refreshAsync` takes a snapshot, then applies the latest
reply on the main queue. `Begin` replaces any older pending scan. For two
IDs, TLC explores all starting memberships, observations and interleavings
of register, forget and delivery. The independent `retired` set records
which IDs must stay absent. Delivery must also admit unrelated discoveries.
This model excludes rule filtering, missing-window eviction, frame contents
and queue progress. It assumes serialized catalog mutations.

The bug trace is Begin → Register → Forget → Deliver. The window is absent
both before and after the two notifications, so comparing snapshots misses
the change. `SelfTestNotifications.scanReplyRespectsWindowLifetimes` replays
this trace with a second discovery and verifies that a new scan can admit
the ID again. The test uses the real scan queue and a scripted platform.

Run `bash tests/verify-safety.sh` on macOS with Swift and Nix. Use
`--deep` to run the sanitizer and strict concurrency builds as well.
The normal build checks process footprint without instrumentation. ASan
uses a 1 MiB quarantine because its default retained allocations exceed
the footprint test's 2 MB limit. This reduces detection of delayed
use-after-free. Set `ASAN_OPTIONS` to override the default.

## Randomized Swift checks

Run `bash tests/verify-safety.sh --random` for 1,000 consecutive seeds
starting at a random UInt64. The runner prints the start and case count.
Each seed generates 150 model operations and 60 engine operations.
The model checks membership, duplicate inserts and geometry after each
operation. The engine audits each transition, including disconnects and
reconnections on scripted displays.

Set `WM_PROPERTY_CASES` and `WM_PROPERTY_SEED` to repeat a batch. To replay
one seed, use `WM_PROPERTY_CASES=1 WM_PROPERTY_SEED=42 bash tests/verify-safety.sh --random`.
The last seed printed before a crash identifies the running sequence.
Only returned invariant failures can be shrunk. A seed reproduces the same
input sequence with the same generator version, not OS scheduling.

## Reconcile.tla

`Model.reconcile` takes a complete list of wanted IDs, not a partial OS scan.
For IDs 1–3, `copies[i]` counts slots containing ID i across all columns.
The 27 input layouts by count and eight wanted sets give 216 initial states.
After one call each wanted ID must occur once, all others zero times.
Repeating the call must preserve these counts. The bug configuration keeps
existing duplicates: two copies of ID 3 survive when only ID 3 is wanted.

Run `swift test` for the same input domain in
`SelfTestModel.reconcileAndGeometry`. Swift also checks duplicate input IDs,
added IDs, repeat calls on the entire workspace, and a mixed stack with
three copies. The model abstracts away slot order, groups, page anchors,
and OS events. These are separate checks, not a proof of Swift refinement.

## WorkspaceStore.tla

The workspace management side: `WorkspaceStore`'s own operations
(ensure/select/adjacent/prune, the door rule) plus the engine
navigation that drives them — `switchWorkspace`'s instant prune vs the
animated path's deferred settle, `overviewDrop`,
`moveNodeToWorkspace`, window close, the settle chain's kill sites
(`stopTransitions`, the instant `publishBoxes` reset), and the
persist/restore cycle.

Question: can the list the overview draws cards from (and next/prev
walks) retain an EMPTY INACTIVE workspace — a ghost — after the
event that should have destroyed it? This is the one-empty
invariant the sources name ("an empty workspace still disappears
once it is left", `extractGraftedWorkspaces`' "one-empty
invariant").

Run matrix:

- `store-bug.cfg` (all FIX_* FALSE, the pre-fix code, kept as the
  bug's proof): TLC violates
  `NoGhost` in 3 states — `workspace 2` (create + select), then a
  move that empties workspace 1 without following — and `SnapshotClean`
  via a persist taken while the deferred prune is still pending. The
  full graph (39,733 distinct states) violates both invariants from
  every mechanism below. The live-store witnesses, each with no
  pending settle ever coming:
  - overview drop / move-node emptying a non-active source card
    (no prune call exists on either path; follow onto the ACTIVE
    workspace no-ops `switchWorkspace`'s index guard, so even
    follow=true never prunes there),
  - a parked window closing on an inactive workspace
    (`removeWindow` prunes nothing),
  - the animated switch's landing settle killed by `stopTransitions`
    (reloadConfig, shutdownRestore, monitor prune) or the instant
    `publishBoxes` reset — parks are inherited on these paths, the
    prune explicitly is not.
  `SnapshotClean` witnesses add the restart resurrection:
  `persistState` snapshots the store verbatim (even mid-slide), and
  `store.install` reinstalls any positive-unique id list — the ghost
  survives daemon restarts via state.json.
- `store-fix.cfg` (all FIX_* TRUE, the shipped code since the
  fix landed in the Swift sources): 806,724 states generated (TLC 2.19),
  16,343 distinct, no error, all four invariants hold. The repairs, each
  named by its constant:
  - `FIX_PruneOnEmpty` — the emptying sites (overview drop,
    move-without-follow and follow-onto-active, window close, the
    reconcile removal sweep) end in the landing prune.
  - `FIX_PruneOnSettleDrop` — a killed settle chain inherits the
    prune through `deferred.prunes` (switchWorkspace records the
    obligation; settle drains it; stopTransitions and publishBoxes'
    instant reset inherit it alongside the park transfer).
  - `FIX_PruneOnPersist` — `snapshotForPersistence` filters live and
    dormant sections to the pruned projection, so a restore can never
    resurrect a ghost.
  Attribution (each constant alone, others FALSE, still violates
  `NoGhost`): no single-site fix closes it; the three sites are
  independent leak points.

Pinned in the self-test suite (`SelfTestSpace.workspaceGhostLandingPrune`):
  the move-onto-active prune (follow and no-follow), the destroy-funnel
  prune, the instant-publication inheritance, and the snapshot filter
  each have a check that fails when its site is mutated off.

  Follow-up (same issue, after the fix landed): relative navigation
  also stopped FILLING id gaps — `resolveWorkspace` now targets the
  nearest existing id (`adjacentWorkspaceID`) and only creates past
  the stack's end. The user's store held 1,2,4 (3 pruned away after
  emptying), and "previous" from 4 manufactured a fresh EMPTY 3 that
  slid in from above — a phantom the overview (correctly) never
  listed, because the landing prune destroyed it again on leaving.
  `SwitchRel` models the skip; the fix config stays clean and the bug
  config keeps its 3-state witness.

Properties:

- `NoGhost` — outside the mid-switch window (no settle pending),
  every empty workspace is the active one.
- `SnapshotClean` — the persisted projection satisfies the same.
- `TypeOK`/`StoreShape` — sorted unique positive ids, valid active
  index, `nextWorkspaceID` never below a live id. These hold in BOTH
  configs: the store's own operators are sound; the leaks are the
  engine's missing prune calls.

Abstracted: one monitor; windows as a 0..2 count (only emptiness
moves the invariant); frames/parking/focus; graft/reclaim
and native-Space contexts — the ghost question never
reaches them. Liveness is out of scope: the ghost is a safety bug,
and the 2 s reconcile deliberately defers to navigation for
pruning, so no fairness property claims a bound.

Not yet modeled (each hides a bug class no invariant here can catch):
kind exclusivity between glide and workspace slide, per-PID lanes
(one lane for both windows today), lane retirement on app exit, the
constrained-frame enqueue skip, and the shutdown flush.

## StatePipeline.tla

The persistence/restore pipeline around the store: what `StateWriter`
arms and lands on `state.json`, what a restart restores, and what a
blind session (screen lock / fast-user-switch) may do to the file
across a daemon stop. `EnginePersistence.swift`'s writer queue
(content-equality dedup, pending replace, drain-and-save, the exit
paths' synchronous flush), `StatePersistence.save` (unique tmp, fsync,
rename — torn files unreachable), `restore`'s per-context routing
(live install / hibernate archive / drop), the failed restore's
reset-and-rebuild, and `graftRelocatedDetachedContexts`' archive merge
are the machines; `WorkspaceStore.tla` owns the store content itself.

Run matrix:

- `state-fix.cfg` (all FIX TRUE, the shipped code): no error with
  `-deadlock`; 381,583 states generated, 29,712 distinct, depth 24.
  Enqueue skips a duplicate of the last completed save only when the
  queue has no pending snapshot and the writer is idle. If B is being
  saved after A and the user returns to A, the writer must save A again.
- `state-bug.cfg` (all FIX FALSE, the pre-fix pipeline): TLC's first
  counterexample is `BlindSafe`. Per-switch attribution (each constant
  alone, others TRUE — verified twice, delegate run and review run):
  - `FIX_BlindWriteSkip` FALSE alone violates `BlindSafe` AND
    `BlindRestartKeepsDisk`. Witness: a sighted start writes `{w1}`,
    the session locks, a blind exit flush is armed, the daemon stops
    (lastGood `{w1}`), logout changes the WindowServer session, the
    blind restart's restore drops every context, and the blind flush
    buries disk under the empty model — `DaemonMain`'s
    prepare-restart-while-locked scenario.
  - `FIX_GraftVacatesArchive` FALSE alone violates `NoDoubleHome`:
    unplug archives `live[d]`, graft copies the archive into the
    survivor without `removeValue` — `w1` in `live[s]` AND `archive`.
  - `FIX_BlindRebuildSkip` FALSE alone: NO violation. A blind
    `rebuildFromWindows` reconstructs from a startup catalog that
    blindness has emptied — the default store at set granularity — and
    its persist rides the same blind-guarded `persistState` arm. The
    guard is defense-in-depth behind the write skip in today's code
    (the model's measurement; the in-memory protection it adds is
    real, so this is not a license to remove it).

Properties:

- `NoDoubleHome` — every window lives in at most one home (the two
  live contexts and the archive). `isValid` enforces the disk side;
  this checks the engine side across restore routing and graft.
- `BlindSafe` — no write is ARMED while blind (a sighted-armed
  snapshot may still drain after the lock; that one is good).
- `BlindRestartKeepsDisk` — a restart that ran blind from stop to
  load finds disk exactly as the stop left it.
- `RestoreKeepsLiveWindows` — a restore never drops a live window of
  a live context: installed, archived, or grafted, it stays somewhere
  in the engine at commit.

Abstracted: ONE window (a two-window universe explodes to 13.9M
distinct states — 16x budget — while every violation class survives
the fallback: `NoDoubleHome` fires as `w1` in `live[s]` AND
`archive`); two contexts (the survivor and one detachable display);
membership sets per context; the restore exploded into routing steps
with the environment frozen (one synchronous main-thread block in
the code); windows frozen while blind (no input flows during a
dwell); `d`'s re-attach reclaim (`updateDisplayContexts` reinstalling
an archived context) is out of scope — the archive drains only via
graft here; the sighted reconcile's adoption is an environment
constraint, not a modeled machine.

Earlier models: `Overflow.tla` (display topology) lives in the
2026-11-12 session workspace. `Strand.tla` (workspace-switch park
pipeline) is superseded by `WindowStrand.tla` above, re-homed here
and widened to every interruption path.
