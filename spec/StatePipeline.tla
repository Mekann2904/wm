---- MODULE StatePipeline ----
EXTENDS Integers, TLC

CONSTANTS W, FIX_BlindWriteSkip, FIX_BlindRebuildSkip, FIX_GraftVacatesArchive

Ctx == {"s", "d"}
NoVal == [c \in Ctx |-> W]
NoSnap == NoVal
NoRest == NoVal
Absent == NoVal
RouteMarks == {"none", "live", "archive", "drop"}

Snap == {f \in [Ctx -> SUBSET W] : f["s"] \cap f["d"] = {}}

EmptyLive == [c \in Ctx |-> {}]

VARIABLES
  phase,
  blind,
  dAttached,
  session,
  compositedOn,
  live,
  archive,
  disk,
  pending,
  pendingBlind,
  lastWritten,
  lane,
  laneSnap,
  laneBlind,
  debris,
  loaded,
  rest,
  routed,
  staged,
  lastX,
  blindWin,
  lastGood

vars == <<phase, blind, dAttached, session, compositedOn, live, archive,
  disk, pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris,
  loaded, rest, routed, staged, blindWin, lastGood>>

TypeOK ==
  /\ phase \in {"running", "stopped"}
  /\ blind \in BOOLEAN
  /\ dAttached \in BOOLEAN
  /\ session \in {"same", "changed"}
  /\ compositedOn \in SUBSET W
  /\ live \in Snap
  /\ archive \in SUBSET W
  /\ disk \in {Absent} \cup Snap
  /\ pending \in {NoSnap} \cup Snap
  /\ lastWritten \in {NoSnap} \cup Snap
  /\ lane \in {"idle", "staged"}
  /\ (lane = "idle") <=> (laneSnap = NoSnap)
  /\ (lane = "staged") => laneSnap \in Snap
  /\ debris \in BOOLEAN
  /\ loaded \in BOOLEAN
  /\ rest \in {NoRest} \cup Snap
  /\ routed \in [Ctx -> RouteMarks]
  /\ staged \in [Ctx -> SUBSET W]
  /\ lastX \in {NoSnap} \cup Snap
  /\ blindWin \in BOOLEAN
  /\ lastGood \in {NoSnap} \cup Snap
  /\ pendingBlind \in BOOLEAN /\ laneBlind \in BOOLEAN
  /\ blindWin => blind
  /\ pendingBlind => pending # NoSnap
  /\ laneBlind => lane # "idle"
  /\ ~dAttached => live["d"] = {}
  /\ (routed["s"] = "none") => staged["s"] = {}
  /\ (routed["d"] = "none") => staged["d"] = {}

Init ==
  /\ phase = "running"
  /\ blind = FALSE
  /\ dAttached = TRUE
  /\ session = "same"
  /\ compositedOn = {}
  /\ live = EmptyLive
  /\ archive = {}
  /\ disk = Absent
  /\ pending = NoSnap /\ pendingBlind = FALSE
  /\ lastWritten = NoSnap
  /\ lane = "idle" /\ laneSnap = NoSnap /\ laneBlind = FALSE
  /\ debris = FALSE
  /\ loaded = FALSE
  /\ rest = NoRest
  /\ routed = [c \in Ctx |-> "none"]
  /\ staged = [c \in Ctx |-> {}]
  /\ lastX = NoSnap
  /\ blindWin = FALSE
  /\ lastGood = NoSnap

EnvSight ==
  /\ lastX' = NoSnap
  /\ rest = NoRest
  /\ blind' \in BOOLEAN
  /\ blindWin' = IF blind' THEN blindWin ELSE FALSE
  /\ UNCHANGED <<phase, dAttached, session, compositedOn, live, archive,
      disk, pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris,
      loaded, rest, routed, staged, lastGood>>

EnvTopology ==
  /\ lastX' = NoSnap
  /\ rest = NoRest
  /\ dAttached' \in BOOLEAN
  /\ IF dAttached' = FALSE
     THEN /\ archive' = archive \cup live["d"]
          /\ live' = [live EXCEPT !["d"] = {}]
     ELSE /\ archive' = archive
          /\ live' = live
  /\ UNCHANGED <<phase, blind, session, compositedOn, disk, pending,
      pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris, loaded, rest,
      routed, staged, blindWin, lastGood>>

EnvSession ==
  /\ lastX' = NoSnap
  /\ rest = NoRest
  /\ session' \in {"same", "changed"}
  /\ UNCHANGED <<phase, blind, dAttached, compositedOn, live, archive,
      disk, pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris,
      loaded, rest, routed, staged, blindWin, lastGood>>

EnvChange ==
  /\ lastX' = NoSnap
  /\ rest = NoRest
  /\ ~blind
  /\ compositedOn' \in SUBSET W
  /\ IF phase = "running" /\ loaded
     THEN /\ live' \in Snap
          /\ dAttached \/ live'["d"] = {}
          /\ (live'["s"] \cup live'["d"]) \cap archive = {}
          /\ (compositedOn' \cap ((live["s"] \cup live["d"] \cup archive)
                \cup (IF lastX = NoSnap THEN {} ELSE lastX["s"] \cup lastX["d"])))
             \subseteq (live'["s"] \cup live'["d"] \cup archive)
     ELSE live' = live
  /\ UNCHANGED <<phase, blind, dAttached, session, archive, disk, pending,
      pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris, loaded, rest,
      routed, staged, blindWin, lastGood>>

Enqueue ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ loaded /\ rest = NoRest
  /\ ~FIX_BlindWriteSkip \/ ~blind
  /\ ~(pending = NoSnap /\ lane = "idle" /\ lastWritten = live)
  /\ pending' = live
  /\ pendingBlind' = blind
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, disk, lastWritten, lane, laneSnap, laneBlind, debris, loaded, rest,
      routed, staged, blindWin, lastGood>>

TmpWrite ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ loaded /\ rest = NoRest
  /\ lane = "idle"
  /\ pending # NoSnap
  /\ lane' = "staged"
  /\ laneSnap' = pending
  /\ laneBlind' = pendingBlind
  /\ pending' = NoSnap
  /\ pendingBlind' = FALSE
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, disk, lastWritten, debris, loaded, rest, routed, staged,
      blindWin, lastGood>>

FailTmp ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ loaded /\ rest = NoRest
  /\ lane = "idle"
  /\ pending # NoSnap
  /\ lane' = "idle" /\ laneSnap' = NoSnap /\ laneBlind' = FALSE
  /\ pending' = NoSnap /\ pendingBlind' = FALSE
  /\ debris' = TRUE
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, disk, lastWritten, loaded, rest, routed, staged,
      blindWin, lastGood>>

RenameOk ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ lane = "staged"
  /\ disk' = laneSnap
  /\ lastWritten' = laneSnap
  /\ lane' = "idle" /\ laneSnap' = NoSnap /\ laneBlind' = FALSE
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, pending, pendingBlind, debris, loaded, rest, routed,
      staged, blindWin, lastGood>>

RenameFail ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ lane = "staged"
  /\ lane' = "idle" /\ laneSnap' = NoSnap /\ laneBlind' = FALSE
  /\ debris' = TRUE
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, disk, lastWritten, pending, pendingBlind, loaded, rest,
      routed, staged, blindWin, lastGood>>

FlushNowOk ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ loaded /\ rest = NoRest
  /\ ~FIX_BlindWriteSkip \/ ~blind
  /\ pending' = NoSnap /\ pendingBlind' = FALSE
  /\ lane' = "idle" /\ laneSnap' = NoSnap /\ laneBlind' = FALSE
  /\ disk' = live
  /\ lastWritten' = live
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, debris, loaded, rest, routed, staged, blindWin,
      lastGood>>

FlushNowFail ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ loaded /\ rest = NoRest
  /\ ~FIX_BlindWriteSkip \/ ~blind
  /\ pending' = NoSnap /\ pendingBlind' = FALSE
  /\ lane' = "idle" /\ laneSnap' = NoSnap /\ laneBlind' = FALSE
  /\ debris' = TRUE
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, disk, lastWritten, loaded, rest, routed, staged,
      blindWin, lastGood>>

Stop ==
  /\ phase = "running"
  /\ phase' = "stopped"
  /\ live' = EmptyLive
  /\ archive' = {}
  /\ pending' = NoSnap /\ pendingBlind' = FALSE
  /\ lastWritten' = NoSnap
  /\ lane' = "idle" /\ laneSnap' = NoSnap /\ laneBlind' = FALSE
  /\ debris' = (debris \/ (lane = "staged"))
  /\ loaded' = FALSE
  /\ rest' = NoRest
  /\ routed' = [c \in Ctx |-> "none"]
  /\ staged' = [c \in Ctx |-> {}]
  /\ lastX' = NoSnap
  /\ lastGood' = disk
  /\ blindWin' = blind /\ disk # Absent
  /\ UNCHANGED <<blind, dAttached, session, compositedOn, disk>>

Restart ==
  /\ lastX' = NoSnap
  /\ phase = "stopped"
  /\ phase' = "running"
  /\ loaded' = FALSE
  /\ UNCHANGED <<blind, dAttached, session, compositedOn, live, archive,
      disk, pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris,
      rest, routed, staged, blindWin, lastGood>>

LoadEmpty ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ ~loaded /\ rest = NoRest
  /\ disk = Absent
  /\ loaded' = TRUE
  /\ live' = IF ~blind
             THEN [c \in Ctx |-> IF c = "s" THEN compositedOn ELSE {}]
             ELSE live
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, archive,
      disk, pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris,
      rest, routed, staged, blindWin, lastGood>>

LoadSnapshot ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ ~loaded /\ rest = NoRest
  /\ disk # Absent
  /\ loaded' = TRUE
  /\ rest' = disk
  /\ routed' = [c \in Ctx |-> "none"]
  /\ staged' = [c \in Ctx |-> {}]
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, disk, pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind,
      debris, blindWin, lastGood>>

RouteCtx(c) ==
  /\ lastX' = NoSnap
  /\ rest # NoRest
  /\ routed[c] = "none"
  /\ LET x == rest
         r == IF session = "changed" THEN "drop"
              ELSE IF c = "s" \/ dAttached THEN "live"
              ELSE "archive"
     IN /\ routed' = [routed EXCEPT ![c] = r]
        /\ staged' = [staged EXCEPT ![c] =
             IF r = "live"
             THEN IF blind THEN x[c] ELSE x[c] \cap compositedOn
             ELSE IF r = "archive" THEN x[c]
             ELSE {}]
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, live,
      archive, disk, pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind,
      debris, loaded, rest, blindWin, lastGood>>

RestoreCommit ==
  /\ rest # NoRest
  /\ \A c \in Ctx : routed[c] # "none"
  /\ \E c \in Ctx : routed[c] # "drop"
  /\ live' = [c \in Ctx |-> IF routed[c] = "live" THEN staged[c] ELSE {}]
  /\ archive' = archive \cup (IF routed["d"] = "archive" THEN staged["d"] ELSE {})
  /\ lastX' = rest
  /\ rest' = NoRest
  /\ routed' = [c \in Ctx |-> "none"]
  /\ staged' = [c \in Ctx |-> {}]
  /\ (IF FIX_BlindWriteSkip /\ blind
      THEN /\ pending' = pending /\ pendingBlind' = pendingBlind
      ELSE /\ pending' = live' /\ pendingBlind' = blind)
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, disk,
      lastWritten, lane, laneSnap, laneBlind, debris, loaded, blindWin, lastGood>>

RestoreFail ==
  /\ lastX' = NoSnap
  /\ rest # NoRest
  /\ \A c \in Ctx : routed[c] = "drop"
  /\ live' = IF ~blind
             THEN [c \in Ctx |-> IF c = "s" THEN compositedOn ELSE {}]
             ELSE IF FIX_BlindRebuildSkip
                  THEN EmptyLive
                  ELSE EmptyLive
  /\ rest' = NoRest
  /\ routed' = [c \in Ctx |-> "none"]
  /\ staged' = [c \in Ctx |-> {}]
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, archive,
      disk, pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris,
      loaded, blindWin, lastGood>>

Graft ==
  /\ lastX' = NoSnap
  /\ phase = "running"
  /\ loaded /\ rest = NoRest
  /\ ~blind
  /\ ~dAttached
  /\ archive # {}
  /\ archive \cap compositedOn # {}
  /\ live' = [live EXCEPT !["s"] = live["s"] \cup archive]
  /\ archive' = IF FIX_GraftVacatesArchive THEN {} ELSE archive
  /\ UNCHANGED <<phase, blind, dAttached, session, compositedOn, disk,
      pending, pendingBlind, lastWritten, lane, laneSnap, laneBlind, debris, loaded,
      rest, routed, staged, blindWin, lastGood>>

Next ==
  \/ EnvSight \/ EnvTopology \/ EnvSession \/ EnvChange
  \/ Enqueue \/ TmpWrite \/ FailTmp \/ RenameOk \/ RenameFail
  \/ FlushNowOk \/ FlushNowFail
  \/ Stop \/ Restart
  \/ LoadEmpty \/ LoadSnapshot
  \/ \E c \in Ctx : RouteCtx(c)
  \/ RestoreCommit \/ RestoreFail
  \/ Graft

Spec == Init /\ [][Next]_vars

NoDoubleHome ==
  /\ live["s"] \cap live["d"] = {}
  /\ live["s"] \cap archive = {}
  /\ live["d"] \cap archive = {}

BlindSafe == ~blind \/ (~pendingBlind /\ ~laneBlind)

BlindRestartKeepsDisk == ~blindWin \/ disk = lastGood

RestoreKeepsLiveWindows ==
  lastX = NoSnap
  \/ \A c \in Ctx :
       (lastX[c] \cap compositedOn) \subseteq (live["s"] \cup live["d"] \cup archive)

====
