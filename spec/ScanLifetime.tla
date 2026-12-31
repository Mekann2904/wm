-------------------------- MODULE ScanLifetime --------------------------
EXTENDS Naturals
CONSTANT TrackChanges
VARIABLES live, observed, pending, changed, start, retired, bad
Ids == 1..2
Init == /\ live \in SUBSET Ids
        /\ pending = FALSE
        /\ observed = {}
        /\ changed = {}
        /\ start = {}
        /\ retired = {}
        /\ bad = FALSE
Begin == /\ observed' \in SUBSET Ids
         /\ start' = live
         /\ pending' = TRUE
         /\ changed' = {}
         /\ retired' = {}
         /\ UNCHANGED <<live, bad>>
Register(i) == /\ i \notin live
               /\ live' = live \cup {i}
               /\ changed' = changed \cup {i}
               /\ retired' = retired \ {i}
               /\ UNCHANGED <<pending, observed, start, bad>>
Forget(i) == /\ i \in live
             /\ live' = live \ {i}
             /\ changed' = changed \cup {i}
             /\ retired' = retired \cup {i}
             /\ UNCHANGED <<pending, observed, start, bad>>
Deliver == /\ pending
           /\ LET discoveries == observed \ start
                  accepted == IF TrackChanges THEN discoveries \ changed ELSE discoveries
              IN /\ live' = live \cup accepted
                 /\ bad' = (live' \cap retired # {}) \/ ~((discoveries \ retired) \subseteq live')
           /\ pending' = FALSE
           /\ UNCHANGED <<changed, observed, start, retired>>
Next == Begin \/ Deliver \/ \E i \in Ids : Register(i) \/ Forget(i)
FreshDiscovery == ~bad
=========================================================================
