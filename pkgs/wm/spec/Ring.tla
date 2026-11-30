---- MODULE Ring ----
EXTENDS Integers, TLC

CONSTANTS W, FIX_CancelReplyOnStop

NoWin == "none"
WinDomain == W \union {NoWin}

VARIABLES
  phase,
  envTarget,
  trackable,
  slideProxy,
  retreat,
  hasLayout,
  lastObserved,
  inFlight,
  queryFor,
  shown,
  quiet

vars == <<phase, envTarget, trackable, slideProxy, retreat, hasLayout,
  lastObserved, inFlight, queryFor, shown, quiet>>

TypeOK ==
  /\ phase \in {"running", "stopped"}
  /\ envTarget \in WinDomain
  /\ trackable \in BOOLEAN
  /\ slideProxy \in BOOLEAN
  /\ retreat \in BOOLEAN
  /\ hasLayout \in BOOLEAN
  /\ lastObserved \in WinDomain
  /\ inFlight \in BOOLEAN
  /\ queryFor \in WinDomain
  /\ shown \in WinDomain
  /\ quiet \in BOOLEAN

ApplyGuard(id) == envTarget = id /\ trackable /\ ~slideProxy /\ ~retreat

Init ==
  /\ phase = "running"
  /\ envTarget \in W
  /\ trackable = TRUE
  /\ slideProxy = FALSE
  /\ retreat = FALSE
  /\ hasLayout = TRUE
  /\ lastObserved = NoWin
  /\ inFlight = FALSE
  /\ queryFor = NoWin
  /\ shown = NoWin
  /\ quiet = FALSE

EnvMove ==
  /\ ~quiet
  /\ envTarget' \in WinDomain
  /\ trackable' \in (IF envTarget' = NoWin THEN {FALSE} ELSE BOOLEAN)
  /\ slideProxy' \in BOOLEAN
  /\ retreat' \in BOOLEAN
  /\ hasLayout' \in BOOLEAN
  /\ UNCHANGED <<phase, lastObserved, inFlight, queryFor, shown, quiet>>

SetQuiet ==
  /\ quiet' = TRUE
  /\ UNCHANGED <<phase, envTarget, trackable, slideProxy, retreat,
      hasLayout, lastObserved, inFlight, queryFor, shown>>

TickQuiet ==
  /\ phase = "running"
  /\ IF envTarget # NoWin /\ retreat
       THEN /\ shown' = NoWin
            /\ lastObserved' = lastObserved
       ELSE /\ lastObserved' = envTarget
            /\ IF ~trackable \/ slideProxy \/ envTarget = NoWin
                 THEN shown' = NoWin
                 ELSE IF envTarget # lastObserved /\ hasLayout
                       THEN shown' = envTarget
                       ELSE shown' = shown
  /\ UNCHANGED <<envTarget, trackable, slideProxy, retreat, hasLayout,
      inFlight, queryFor, phase, quiet>>

TickEngineOwned ==
  /\ phase = "running"
  /\ envTarget # NoWin
  /\ ~retreat
  /\ trackable
  /\ ~slideProxy
  /\ ~inFlight
  /\ lastObserved' = envTarget
  /\ shown' = envTarget
  /\ queryFor' = NoWin
  /\ UNCHANGED <<envTarget, trackable, slideProxy, retreat, hasLayout,
      inFlight, phase, quiet>>

TickDispatch ==
  /\ phase = "running"
  /\ envTarget # NoWin
  /\ ~retreat
  /\ trackable
  /\ ~slideProxy
  /\ ~inFlight
  /\ lastObserved' = envTarget
  /\ IF envTarget # lastObserved /\ hasLayout
       THEN shown' = envTarget
       ELSE shown' = shown
  /\ inFlight' = TRUE
  /\ queryFor' = envTarget
  /\ UNCHANGED <<envTarget, trackable, slideProxy, retreat, hasLayout,
      phase, quiet>>

QueryReply ==
  /\ inFlight
  /\ inFlight' = FALSE
  /\ queryFor' = NoWin
  /\ IF phase = "stopped" /\ FIX_CancelReplyOnStop
       THEN shown' = NoWin
       ELSE IF ApplyGuard(queryFor)
             THEN shown' = queryFor
             ELSE shown' = NoWin
  /\ UNCHANGED <<phase, envTarget, trackable, slideProxy, retreat,
      hasLayout, lastObserved, quiet>>

Stop ==
  /\ phase = "running"
  /\ ~quiet
  /\ phase' = "stopped"
  /\ shown' = NoWin
  /\ UNCHANGED <<envTarget, trackable, slideProxy, retreat, hasLayout,
      lastObserved, inFlight, queryFor, quiet>>

HideNow ==
  /\ phase = "running"
  /\ shown # NoWin
  /\ shown' = NoWin
  /\ UNCHANGED <<envTarget, trackable, slideProxy, retreat, hasLayout,
      lastObserved, inFlight, queryFor, phase, quiet>>

Next ==
  \/ EnvMove
  \/ SetQuiet
  \/ TickQuiet
  \/ TickEngineOwned
  \/ TickDispatch
  \/ QueryReply
  \/ Stop
  \/ HideNow

Spec ==
  /\ Init
  /\ [][Next]_vars
  /\ WF_vars(TickEngineOwned)
  /\ WF_vars(TickDispatch)
  /\ WF_vars(QueryReply)

StoppedStaysHidden == phase = "stopped" => shown = NoWin

SingleFlight == inFlight => queryFor # NoWin

TrackableImpliesTarget == trackable => envTarget # NoWin

StableTrackable(w) ==
  phase = "running" /\ envTarget = w
  /\ trackable /\ ~slideProxy /\ ~retreat

Live == \A w \in W : (StableTrackable(w) /\ quiet) ~> shown = w

====
