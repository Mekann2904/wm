---- MODULE FramePipeline ----
EXTENDS Integers, TLC

CONSTANTS W, R, V, F, FS

VARIABLES
  disp,
  desired,
  applied,
  retryCt,
  verCt,
  accepted,
  stable,
  failReports,
  demoted,
  fs,
  animRun,
  settleDone,
  quiet

vars == <<disp, desired, applied, retryCt, verCt, accepted, stable, failReports, demoted, fs, animRun, settleDone, quiet>>

Init ==
  /\ disp = [w \in W |-> 0]
  /\ desired = [w \in W |-> 0]
  /\ applied = [w \in W |-> 0]
  /\ retryCt = [w \in W |-> 0]
  /\ verCt = [w \in W |-> 0]
  /\ accepted = [w \in W |-> FALSE]
  /\ stable = [w \in W |-> FALSE]
  /\ failReports = [w \in W |-> 0]
  /\ demoted = [w \in W |-> FALSE]
  /\ fs = [w \in W |-> FALSE]
  /\ animRun = FALSE
  /\ settleDone = FALSE
  /\ quiet = FALSE

Dispatch(w) ==
  /\ ~quiet
  /\ animRun
  /\ ~demoted[w]
  /\ ~fs[w]
  /\ disp[w] < 3
  /\ disp' = [disp EXCEPT ![w] = @ + 1]
  /\ desired' = [desired EXCEPT ![w] = disp'[w]]
  /\ retryCt' = [retryCt EXCEPT ![w] = 0]
  /\ verCt' = [verCt EXCEPT ![w] = 0]
  /\ accepted' = [accepted EXCEPT ![w] = FALSE]
  /\ stable' = [stable EXCEPT ![w] = FALSE]
  /\ failReports' = failReports
  /\ demoted' = demoted
  /\ UNCHANGED <<applied, fs, animRun, settleDone, quiet>>

AnimComplete ==
  /\ animRun
  /\ animRun' = FALSE
  /\ settleDone' = settleDone
  /\ UNCHANGED <<disp, desired, applied, retryCt, verCt, accepted, stable, failReports, demoted, fs, quiet>>

Settle ==
  /\ ~animRun
  /\ ~settleDone
  /\ quiet
  /\ desired' = [w \in W |-> IF ~demoted[w] /\ ~fs[w] /\ desired[w] = 0 /\ applied[w] # disp[w]
                       THEN disp[w] ELSE desired[w]]
  /\ settleDone' = TRUE
  /\ UNCHANGED <<disp, applied, retryCt, verCt, accepted, stable, failReports, demoted, fs, animRun, quiet>>

Snap(w) ==
  /\ ~quiet
  /\ animRun
  /\ ~demoted[w]
  /\ ~fs[w]
  /\ disp[w] < 3
  /\ disp' = [disp EXCEPT ![w] = disp[w] + 1]
  /\ desired' = [desired EXCEPT ![w] = disp'[w]]
  /\ retryCt' = [retryCt EXCEPT ![w] = 0]
  /\ verCt' = [verCt EXCEPT ![w] = 0]
  /\ accepted' = [accepted EXCEPT ![w] = FALSE]
  /\ stable' = [stable EXCEPT ![w] = FALSE]
  /\ failReports' = failReports
  /\ demoted' = demoted
  /\ UNCHANGED <<applied, fs, animRun, settleDone, quiet>>

StartAnimation ==
  /\ ~quiet
  /\ ~animRun
  /\ animRun' = TRUE
  /\ UNCHANGED <<disp, desired, applied, retryCt, verCt, accepted, stable, failReports, demoted, fs, settleDone, quiet>>

Drain(w) ==
  /\ desired[w] # 0
  /\ applied' = [applied EXCEPT ![w] = desired[w]]
  /\ desired' = [desired EXCEPT ![w] = 0]
  /\ retryCt' = [retryCt EXCEPT ![w] = 0]
  /\ failReports' = failReports
  /\ demoted' = demoted
  /\ UNCHANGED <<disp, verCt, accepted, stable, fs, animRun, settleDone, quiet>>

WriteFail(w) ==
  /\ desired[w] # 0
  /\ IF retryCt[w] + 1 >= R
     THEN /\ failReports' = [failReports EXCEPT ![w] = @ + 1]
          /\ ( IF failReports'[w] >= F
               THEN /\ demoted' = [demoted EXCEPT ![w] = TRUE]
                    /\ desired' = [desired EXCEPT ![w] = 0]
               ELSE /\ demoted' = demoted
                    /\ desired' = desired )
          /\ retryCt' = [retryCt EXCEPT ![w] = 0]
     ELSE /\ desired' = desired
          /\ retryCt' = [retryCt EXCEPT ![w] = @ + 1]
          /\ failReports' = failReports
          /\ demoted' = demoted
  /\ UNCHANGED <<disp, applied, verCt, accepted, stable, fs, animRun, settleDone, quiet>>

Verify(w) ==
  /\ desired[w] = 0
  /\ applied[w] # 0
  /\ ~accepted[w]
  /\ ~fs[w]
  /\ ~demoted[w]
  /\ ( \/ /\ verCt' = [verCt EXCEPT ![w] = 0]
            /\ desired' = desired
            /\ accepted' = accepted
            /\ stable' = [stable EXCEPT ![w] = TRUE]
       \/ /\ ~stable[w]
            /\ verCt' = [verCt EXCEPT ![w] = @ + 1]
            /\ ( IF verCt'[w] =< V
                 THEN /\ desired' = [desired EXCEPT ![w] = disp[w]]
                      /\ accepted' = accepted
                 ELSE /\ desired' = desired
                      /\ accepted' = [accepted EXCEPT ![w] = TRUE] )
            /\ stable' = stable )
  /\ retryCt' = [retryCt EXCEPT ![w] = 0]
  /\ failReports' = failReports
  /\ demoted' = demoted
  /\ UNCHANGED <<disp, applied, fs, animRun, settleDone, quiet>>

FsEnter(w) ==
  /\ FS
  /\ ~quiet
  /\ ~fs[w]
  /\ fs' = [fs EXCEPT ![w] = TRUE]
  /\ desired' = [desired EXCEPT ![w] = 0]
  /\ retryCt' = [retryCt EXCEPT ![w] = 0]
  /\ verCt' = [verCt EXCEPT ![w] = 0]
  /\ UNCHANGED <<disp, applied, accepted, stable, failReports, demoted, animRun, settleDone, quiet>>

FsExit(w) ==
  /\ FS
  /\ ~quiet
  /\ fs[w]
  /\ fs' = [fs EXCEPT ![w] = FALSE]
  /\ desired' = [desired EXCEPT ![w] = IF ~demoted[w] /\ applied[w] # disp[w] THEN disp[w] ELSE 0]
  /\ retryCt' = [retryCt EXCEPT ![w] = 0]
  /\ verCt' = [verCt EXCEPT ![w] = 0]
  /\ UNCHANGED <<disp, applied, accepted, stable, failReports, demoted, animRun, settleDone, quiet>>

Quiesce ==
  /\ ~quiet
  /\ quiet' = TRUE
  /\ UNCHANGED <<disp, desired, applied, retryCt, verCt, accepted, stable, failReports, demoted, fs, animRun, settleDone>>

Next ==
  \/ \E w \in W : Dispatch(w)
  \/ \E w \in W : Snap(w)
  \/ \E w \in W : Drain(w)
  \/ \E w \in W : WriteFail(w)
  \/ \E w \in W : Verify(w)
  \/ \E w \in W : FsEnter(w)
  \/ \E w \in W : FsExit(w)
  \/ AnimComplete
  \/ Settle
  \/ StartAnimation
  \/ Quiesce

TypeOK ==
  /\ \A w \in W :
       disp[w] >= 0 /\ desired[w] >= 0 /\ applied[w] >= 0
       /\ retryCt[w] >= 0 /\ verCt[w] >= 0 /\ failReports[w] >= 0
       /\ (demoted[w] => failReports[w] >= F)
  /\ animRun \in BOOLEAN /\ settleDone \in BOOLEAN /\ quiet \in BOOLEAN
  /\ fs \in [W -> BOOLEAN]

MonotoneDelivery ==
  \A w \in W : applied[w] =< disp[w]

NoSettleUnderMotion ==
  settleDone => ~animRun

NoWriteWhileFullscreen ==
  \A w \in W : fs[w] => desired[w] = 0

Quiesced ==
  /\ quiet
  /\ animRun = FALSE
DeliveredAndSettled ==
  \A w \in W : (demoted[w] \/ fs[w] \/ (applied[w] = disp[w] /\ desired[w] = 0))
  /\ settleDone = TRUE

Spec == Init /\ [][Next]_vars /\ WF_vars(Next) /\ WF_vars(Settle) /\ WF_vars(AnimComplete)
Live == []<>(~Quiesced \/ DeliveredAndSettled)

==== 
