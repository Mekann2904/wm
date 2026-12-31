--------------------------- MODULE Reconcile ---------------------------
EXTENDS Naturals
CONSTANT Repair
VARIABLES copies, wanted, done
Ids == 1..3
Init == /\ copies \in [Ids -> 0..2]
        /\ wanted \in SUBSET Ids
        /\ done = FALSE
Apply(c) == [i \in Ids |-> IF i \notin wanted THEN 0
                            ELSE IF Repair \/ c[i] = 0 THEN 1 ELSE c[i]]
Next == /\ copies' = Apply(copies)
        /\ done' = TRUE
        /\ UNCHANGED wanted
Membership == done => copies = [i \in Ids |-> IF i \in wanted THEN 1 ELSE 0]
Stable == done => Apply(copies) = copies
=============================================================================
