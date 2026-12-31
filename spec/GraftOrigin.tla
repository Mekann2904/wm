------------------------- MODULE GraftOrigin -------------------------
EXTENDS Naturals

CONSTANTS PreserveOrigin, AdaptPage
Displays == 1..3
VARIABLES online, host, origin, page
vars == <<online, host, origin, page>>
Capacity(d) == d

Init == /\ online = Displays
        /\ page = [w \in Displays |-> Capacity(w)]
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

Topology == /\ (\/ \E d, survivor \in online : Disconnect(d, survivor)
                \/ \E d \in Displays \ online : Reconnect(d))
            /\ page' = [w \in Displays |->
                IF AdaptPage /\ host[w] # host'[w] /\ page[w] > Capacity(host'[w])
                THEN 0 ELSE page[w]]

Select(w) == /\ UNCHANGED <<online, host, origin>>
             /\ \E width \in 1..Capacity(host[w]) : page' = [page EXCEPT ![w] = width]

Next == Topology \/ \E w \in Displays : Select(w)
PageFits == \A w \in Displays : page[w] <= Capacity(host[w])

Spec == Init /\ [][Next]_vars
HomeWhenOnline == \A w \in Displays : host[w] \in online /\ (w \in online => host[w] = w)
======================================================================
