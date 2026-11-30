---- MODULE WindowStrand ----
EXTENDS Integers, TLC

CONSTANTS W1, W2, R, F, FIX_InheritParksOnInstantPublish, FIX_VerifyOcclusion

WS == {1, 2}
W == {W1, W2}
wsOf == [x \in W |-> IF x = W1 THEN 1 ELSE 2]

OnScr == "on"
Prk   == "parked"
Off   == "off"
Hid   == "hidden"

NoneK == "none"
ParkK == "park"
ShowK == "show"

VARIABLES
  active,
  screen,
  parkObl,
  slide,
  coverUp,
  onSpace,
  wrKind,
  retryCt,
  failCt,
  presMin,
  quiet

vars == <<active, screen, parkObl, slide, coverUp, onSpace, wrKind,
  retryCt, failCt, presMin, quiet>>

TypeOK ==
  /\ active \in WS
  /\ screen \in [W -> {OnScr, Prk, Off, Hid}]
  /\ parkObl \subseteq WS
  /\ slide \in {"idle", "cap", "cover", "fly"}
  /\ coverUp \in BOOLEAN
  /\ onSpace \in BOOLEAN
  /\ wrKind \in [W -> {NoneK, ParkK, ShowK}]
  /\ retryCt \in [W -> 0..R]
  /\ failCt \in [W -> 0..F]
  /\ presMin \in [W -> BOOLEAN]
  /\ quiet \in BOOLEAN

Init ==
  /\ active = 1
  /\ screen = [x \in W |-> IF wsOf[x] = active THEN OnScr ELSE Prk]
  /\ parkObl = {}
  /\ slide = "idle"
  /\ coverUp = FALSE
  /\ onSpace = TRUE
  /\ wrKind = [x \in W |-> NoneK]
  /\ retryCt = [x \in W |-> 0]
  /\ failCt = [x \in W |-> 0]
  /\ presMin = [x \in W |-> FALSE]
  /\ quiet = FALSE

SwitchInst(t) ==
  /\ ~quiet /\ onSpace /\ t # active
  /\ LET old == active
         drained == slide # "idle" \/ FIX_InheritParksOnInstantPublish
     IN /\ parkObl' = IF drained THEN {} ELSE parkObl
        /\ active' = t
        /\ slide' = "idle" /\ coverUp' = FALSE
        /\ wrKind' = [w \in W |-> IF wsOf[w] = t THEN ShowK
                       ELSE IF wsOf[w] = old THEN ParkK
                       ELSE IF slide # "idle" /\ wsOf[w] \in parkObl THEN ParkK
                       ELSE IF FIX_InheritParksOnInstantPublish /\ wsOf[w] \in parkObl /\ wsOf[w] # t THEN ParkK
                       ELSE wrKind[w]]
        /\ UNCHANGED <<screen, onSpace, retryCt, failCt, presMin, quiet>>

SwitchAnim(t) ==
  /\ ~quiet /\ onSpace /\ t # active
  /\ LET old == active
         landed == slide # "idle"
     IN /\ parkObl' = (IF landed THEN {} ELSE parkObl) \cup {old}
        /\ active' = t
        /\ slide' = "cap" /\ coverUp' = FALSE
        /\ wrKind' = [w \in W |-> IF landed /\ wsOf[w] \in parkObl /\ wsOf[w] # old
                       THEN ParkK ELSE wrKind[w]]
        /\ UNCHANGED <<screen, onSpace, retryCt, failCt, presMin, quiet>>

Present ==
  /\ slide = "cap"
  /\ slide' = "cover" /\ coverUp' = TRUE
  /\ UNCHANGED <<active, screen, parkObl, wrKind, onSpace, retryCt, failCt, presMin, quiet>>

RealFrames ==
  /\ slide = "cover"
  /\ parkObl' = {}
  /\ slide' = "fly"
  /\ wrKind' = [w \in W |-> IF wsOf[w] = active THEN ShowK
                 ELSE IF wsOf[w] \in parkObl THEN ParkK
                 ELSE wrKind[w]]
  /\ UNCHANGED <<active, screen, coverUp, onSpace, retryCt, failCt, presMin, quiet>>

Complete ==
  /\ slide = "fly"
  /\ parkObl' = {}
  /\ slide' = "idle" /\ coverUp' = FALSE
  /\ wrKind' = [w \in W |-> IF wsOf[w] \in parkObl /\ wsOf[w] # active
                 THEN ParkK ELSE wrKind[w]]
  /\ UNCHANGED <<active, screen, onSpace, retryCt, failCt, presMin, quiet>>

InstantPublish ==
  /\ ~quiet /\ onSpace
  /\ slide' = "idle" /\ coverUp' = FALSE
  /\ IF FIX_InheritParksOnInstantPublish
       THEN /\ parkObl' = {}
            /\ wrKind' = [w \in W |-> IF wsOf[w] = active THEN ShowK
                           ELSE IF wsOf[w] \in parkObl THEN ParkK
                           ELSE wrKind[w]]
       ELSE /\ parkObl' = parkObl
            /\ wrKind' = [w \in W |-> IF wsOf[w] = active THEN ShowK ELSE wrKind[w]]
  /\ UNCHANGED <<active, screen, onSpace, retryCt, failCt, presMin, quiet>>

ContextClose ==
  /\ ~quiet /\ onSpace
  /\ slide' = "idle" /\ coverUp' = FALSE
  /\ parkObl' = {}
  /\ wrKind' = [x \in W |-> NoneK]
  /\ screen' = [x \in W |-> IF screen[x] = OnScr THEN Hid ELSE screen[x]]
  /\ onSpace' = FALSE
  /\ UNCHANGED <<active, retryCt, failCt, presMin, quiet>>

SpaceReturn ==
  /\ ~quiet /\ ~onSpace
  /\ onSpace' = TRUE
  /\ screen' = [x \in W |-> IF screen[x] = Hid THEN OnScr ELSE screen[x]]
  /\ slide' = "idle" /\ coverUp' = FALSE
  /\ parkObl' = {}
  /\ wrKind' = [w \in W |-> IF wsOf[w] = active THEN ShowK ELSE NoneK]
  /\ UNCHANGED <<active, retryCt, failCt, presMin, quiet>>

AppRestore(w) ==
  /\ ~quiet
  /\ screen[w] = Prk /\ wsOf[w] # active
  /\ screen' = [screen EXCEPT ![w] = OnScr]
  /\ UNCHANGED <<active, parkObl, slide, coverUp, wrKind, onSpace, retryCt, failCt, presMin, quiet>>

Scan(w) ==
  /\ ~quiet
  /\ screen[w] = OnScr /\ wsOf[w] # active
  /\ presMin' = [presMin EXCEPT ![w] = TRUE]
  /\ UNCHANGED <<active, screen, parkObl, slide, coverUp, wrKind, onSpace, retryCt, failCt, quiet>>

HealTick(w) ==
  /\ onSpace /\ slide = "idle" /\ coverUp = FALSE
  /\ screen[w] = OnScr /\ wsOf[w] # active
  /\ wrKind[w] = NoneK
  /\ ~presMin[w]
  /\ wrKind' = [wrKind EXCEPT ![w] = ParkK]
  /\ UNCHANGED <<active, screen, parkObl, slide, coverUp, onSpace, retryCt, failCt, presMin, quiet>>

VerifyOcclusion(w) ==
  /\ onSpace /\ slide = "idle" /\ coverUp = FALSE
  /\ screen[w] = OnScr /\ wsOf[w] # active
  /\ wrKind[w] = NoneK
  /\ presMin[w]
  /\ FIX_VerifyOcclusion
  /\ presMin' = [presMin EXCEPT ![w] = FALSE]
  /\ wrKind' = [wrKind EXCEPT ![w] = ParkK]
  /\ UNCHANGED <<active, screen, parkObl, slide, coverUp, onSpace, retryCt, failCt, quiet>>

WriteLand(w) ==
  /\ wrKind[w] # NoneK
  /\ screen' = [screen EXCEPT ![w] = IF wrKind[w] = ParkK THEN Prk ELSE OnScr]
  /\ wrKind' = [wrKind EXCEPT ![w] = NoneK]
  /\ retryCt' = [retryCt EXCEPT ![w] = 0]
  /\ failCt' = [failCt EXCEPT ![w] = 0]
  /\ UNCHANGED <<active, parkObl, slide, coverUp, onSpace, presMin, quiet>>

WriteLost(w) ==
  /\ wrKind[w] # NoneK
  /\ IF retryCt[w] + 1 >= R
       THEN /\ retryCt' = [retryCt EXCEPT ![w] = 0]
            /\ IF failCt[w] + 1 >= F
                 THEN /\ failCt' = [failCt EXCEPT ![w] = 0]
                      /\ wrKind' = [wrKind EXCEPT ![w] = NoneK]
                      /\ screen' = [screen EXCEPT ![w] = Off]
                 ELSE /\ failCt' = [failCt EXCEPT ![w] = @ + 1]
                      /\ wrKind' = wrKind /\ screen' = screen
       ELSE /\ retryCt' = [retryCt EXCEPT ![w] = @ + 1]
            /\ failCt' = failCt /\ wrKind' = wrKind /\ screen' = screen
  /\ UNCHANGED <<active, parkObl, slide, coverUp, onSpace, presMin, quiet>>

SetQuiet ==
  /\ ~quiet
  /\ quiet' = TRUE
  /\ UNCHANGED <<active, screen, parkObl, slide, coverUp, wrKind, onSpace, retryCt, failCt, presMin>>

Next ==
  \/ \E t \in WS : SwitchInst(t)
  \/ \E t \in WS : SwitchAnim(t)
  \/ Present
  \/ RealFrames
  \/ Complete
  \/ InstantPublish
  \/ ContextClose
  \/ SpaceReturn
  \/ \E w \in W : AppRestore(w)
  \/ \E w \in W : Scan(w)
  \/ \E w \in W : HealTick(w)
  \/ \E w \in W : VerifyOcclusion(w)
  \/ \E w \in W : WriteLand(w)
  \/ \E w \in W : WriteLost(w)
  \/ SetQuiet

Spec ==
  /\ Init
  /\ [][Next]_vars
  /\ WF_vars(Present)
  /\ WF_vars(RealFrames)
  /\ WF_vars(Complete)
  /\ \A w \in W :
       WF_vars(WriteLand(w)) /\ WF_vars(WriteLost(w))
       /\ WF_vars(HealTick(w)) /\ WF_vars(VerifyOcclusion(w))

ActiveVisible ==
  (slide = "idle" /\ ~coverUp /\ onSpace) =>
    \A w \in W :
      wsOf[w] = active =>
        (screen[w] = OnScr \/ screen[w] = Off \/ wrKind[w] = ShowK)

Converged ==
  \/ ~onSpace
  \/ \A w \in W :
       IF wsOf[w] = active
         THEN screen[w] = OnScr \/ screen[w] = Off
         ELSE screen[w] = Prk \/ screen[w] = Off \/ screen[w] = Hid

Live == quiet ~> Converged

====
