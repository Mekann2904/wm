------------------------ MODULE FocusCompletion ------------------------
EXTENDS Naturals

CONSTANT CheckReply
VARIABLES generation, queued, writing, stale
vars == <<generation, queued, writing, stale>>

Init == /\ generation = 0
        /\ queued = FALSE
        /\ writing = {}
        /\ stale = FALSE

Request == /\ generation < 3
           /\ generation' = generation + 1
           /\ queued' = TRUE
           /\ UNCHANGED <<writing, stale>>

Cancel == /\ generation < 3
          /\ generation' = generation + 1
          /\ queued' = FALSE
          /\ UNCHANGED <<writing, stale>>

Start == /\ queued
         /\ queued' = FALSE
         /\ writing' = writing \cup {generation}
         /\ UNCHANGED <<generation, stale>>

Reply(g) == /\ writing' = writing \ {g}
            /\ LET notify == ~CheckReply \/ g = generation
               IN stale' = (stale \/ (notify /\ g # generation))
            /\ UNCHANGED <<generation, queued>>

Next == Request \/ Cancel \/ Start \/ (\E g \in writing : Reply(g))
Spec == Init /\ [][Next]_vars
NoStaleCompletion == ~stale
=======================================================================
