------------------------- MODULE GraftOrigin -------------------------
EXTENDS Naturals

CONSTANT PreserveOrigin
Displays == 1..3
VARIABLES online, host, origin
vars == <<online, host, origin>>

Init == /\ online = Displays
        /\ host = [d \in Displays |-> d]
        /\ origin = [d \in Displays |-> 0]

Disconnect(d, survivor) ==
    /\ d # survivor
    /\ online' = online \ {d}
    /\ host' = [w \in Displays |-> IF host[w] = d THEN survivor ELSE host[w]]
    /\ origin' = [w \in Displays |->
         IF host[w] = d /\ (~PreserveOrigin \/ origin[w] = 0)
         THEN d ELSE origin[w]]

Reconnect(d) ==
    /\ online' = online \cup {d}
    /\ host' = [w \in Displays |-> IF origin[w] = d THEN d ELSE host[w]]
    /\ origin' = [w \in Displays |-> IF origin[w] = d THEN 0 ELSE origin[w]]

Next == \/ \E d, survivor \in online : Disconnect(d, survivor)
        \/ \E d \in Displays \ online : Reconnect(d)

Spec == Init /\ [][Next]_vars
HomeWhenOnline == \A w \in Displays : host[w] \in online /\ (w \in online => host[w] = w)
======================================================================
