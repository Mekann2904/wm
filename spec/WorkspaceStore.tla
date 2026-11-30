---- MODULE WorkspaceStore ----
EXTENDS Integers, Sequences, TLC

CONSTANTS IdMax, FIX_PruneOnEmpty, FIX_PruneOnSettleDrop, FIX_PruneOnPersist

Ids == 1..IdMax

VARIABLES
  ids,
  cnt,
  active,
  nextID,
  settleDue,
  snapIds,
  snapCnt,
  snapActive,
  hasSnap

vars == <<ids, cnt, active, nextID, settleDue,
  snapIds, snapCnt, snapActive, hasSnap>>

Max(a, b) == IF a > b THEN a ELSE b
Has(s, w) == \E i \in 1..Len(s) : s[i] = w
PosOf(s, w) == CHOOSE i \in 1..Len(s) : s[i] = w

SortedInsert(s, w) ==
  SelectSeq(s, LAMBDA x: x < w) \o <<w>> \o SelectSeq(s, LAMBDA x: x > w)

PruneIdsOf(s, c, a) == SelectSeq(s, LAMBDA x: x = s[a] \/ c[x] > 0)
PruneActiveOf(s, c, a) == PosOf(PruneIdsOf(s, c, a), s[a])

SwitchCore(w, c, anim) ==
  /\ Has(ids, w) \/ w \in Ids
  /\ LET s1 == IF settleDue THEN PruneIdsOf(ids, c, active) ELSE ids
          a1 == IF settleDue THEN PruneActiveOf(ids, c, active) ELSE active
          s2 == IF Has(s1, w) THEN s1 ELSE SortedInsert(s1, w)
          a2 == PosOf(s2, s1[a1])
          n2 == IF Has(s1, w) THEN nextID ELSE Max(nextID, w)
          a3 == PosOf(s2, w)
          emptyEntries == c[s1[a1]] = 0 /\ c[w] = 0
          s3 == PruneIdsOf(s2, c, a3)
          a4 == PruneActiveOf(s2, c, a3)
     IN /\ (   \/ /\ a3 = a2
                 /\ ids' = s2 /\ active' = a2 /\ nextID' = n2
                 /\ settleDue' = FALSE /\ cnt' = c
            \/ /\ a3 # a2 /\ anim /\ ~emptyEntries
                 /\ ids' = s2 /\ active' = a3 /\ nextID' = n2
                 /\ settleDue' = TRUE /\ cnt' = c
            \/ /\ a3 # a2 /\ (~anim \/ emptyEntries)
                 /\ ids' = s3 /\ active' = a4 /\ nextID' = n2
                 /\ settleDue' = FALSE /\ cnt' = c)
        /\ UNCHANGED <<snapIds, snapCnt, snapActive, hasSnap>>

MinOf(S) == CHOOSE x \in S : \A y \in S : x <= y
MaxOf(S) == CHOOSE x \in S : \A y \in S : x >= y
NearestBeyond(s, from, d) ==
  LET cands == {x \in {s[i] : i \in 1..Len(s)} :
        (d > 0 /\ x > from) \/ (d < 0 /\ x < from)}
  IN IF cands = {} THEN 0
     ELSE IF d > 0 THEN MinOf(cands) ELSE MaxOf(cands)

SwitchRel(d) ==
  /\ d \in {-1, 1}
  /\ LET nearest == NearestBeyond(ids, ids[active], d)
          wanted == IF nearest # 0 THEN nearest ELSE ids[active] + d
          exists == Has(ids, wanted)
          blocked == ~exists /\ cnt[ids[active]] = 0 /\ (IF d > 0 THEN active = Len(ids) ELSE active = 1)
     IN /\ ~blocked
        /\ exists \/ wanted \in Ids
        /\ \E anim \in BOOLEAN : SwitchCore(wanted, cnt, anim)

SwitchId(w) ==
  /\ w \in Ids
  /\ \E anim \in BOOLEAN : SwitchCore(w, cnt, anim)

WheelRel(d) ==
  /\ d \in {-1, 1}
  /\ active + d \in 1..Len(ids)
  /\ \E anim \in BOOLEAN : SwitchCore(ids[active + d], cnt, anim)

MoveNode(src, dst) ==
  /\ src # dst
  /\ Has(ids, src) /\ cnt[src] > 0 /\ cnt[dst] < 2
  /\ Has(ids, dst) \/ dst \in Ids
  /\ LET c1 == [cnt EXCEPT ![src] = cnt[src] - 1, ![dst] = cnt[dst] + 1]
         s2 == IF Has(ids, dst) THEN ids ELSE SortedInsert(ids, dst)
         a2 == IF Has(ids, dst) THEN active ELSE PosOf(s2, ids[active])
         n2 == IF Has(ids, dst) THEN nextID ELSE Max(nextID, dst)
     IN (  \/ /\ a2 = PosOf(s2, dst)
             /\ cnt' = c1 /\ nextID' = n2 /\ settleDue' = settleDue
             /\ (IF FIX_PruneOnEmpty
                  THEN /\ ids' = PruneIdsOf(s2, c1, a2)
                       /\ active' = PruneActiveOf(s2, c1, a2)
                  ELSE /\ ids' = s2 /\ active' = a2)
             /\ UNCHANGED <<snapIds, snapCnt, snapActive, hasSnap>>
           \/ /\ a2 # PosOf(s2, dst)
             /\ \E follow \in BOOLEAN, anim \in BOOLEAN :
                  (  \/ /\ follow
                         /\ SwitchCore(dst, c1, anim)
                  \/ /\ ~follow
                         /\ LET s3 == IF FIX_PruneOnEmpty THEN PruneIdsOf(s2, c1, a2) ELSE s2
                                 a3 == IF FIX_PruneOnEmpty THEN PruneActiveOf(s2, c1, a2) ELSE a2
                            IN /\ cnt' = c1 /\ ids' = s3 /\ active' = a3 /\ nextID' = n2
                               /\ settleDue' = settleDue
                               /\ UNCHANGED <<snapIds, snapCnt, snapActive, hasSnap>> )
         )

OverviewDropMove(src, dst) ==
  /\ src # dst
  /\ Has(ids, src) /\ Has(ids, dst) /\ cnt[src] > 0 /\ cnt[dst] < 2
  /\ LET c1 == [cnt EXCEPT ![src] = cnt[src] - 1, ![dst] = cnt[dst] + 1]
     IN /\ cnt' = c1
        /\ (IF FIX_PruneOnEmpty
             THEN /\ ids' = PruneIdsOf(ids, c1, active)
                  /\ active' = PruneActiveOf(ids, c1, active)
             ELSE /\ ids' = ids /\ active' = active)
        /\ UNCHANGED <<nextID, settleDue, snapIds, snapCnt, snapActive, hasSnap>>

CloseWin(w) ==
  /\ Has(ids, w) /\ cnt[w] > 0
  /\ LET c1 == [cnt EXCEPT ![w] = cnt[w] - 1]
     IN /\ cnt' = c1
        /\ (IF FIX_PruneOnEmpty
             THEN /\ ids' = PruneIdsOf(ids, c1, active)
                  /\ active' = PruneActiveOf(ids, c1, active)
             ELSE /\ ids' = ids /\ active' = active)
        /\ UNCHANGED <<nextID, settleDue, snapIds, snapCnt, snapActive, hasSnap>>

OpenWin ==
  /\ cnt[ids[active]] = 0
  /\ cnt' = [cnt EXCEPT ![ids[active]] = 1]
  /\ UNCHANGED <<ids, active, nextID, settleDue, snapIds, snapCnt, snapActive, hasSnap>>

Settle ==
  /\ settleDue
  /\ ids' = PruneIdsOf(ids, cnt, active)
  /\ active' = PruneActiveOf(ids, cnt, active)
  /\ settleDue' = FALSE
  /\ UNCHANGED <<cnt, nextID, snapIds, snapCnt, snapActive, hasSnap>>

DropSettle ==
  /\ settleDue
  /\ (IF FIX_PruneOnSettleDrop
       THEN /\ ids' = PruneIdsOf(ids, cnt, active)
            /\ active' = PruneActiveOf(ids, cnt, active)
       ELSE /\ ids' = ids /\ active' = active)
  /\ settleDue' = FALSE
  /\ UNCHANGED <<cnt, nextID, snapIds, snapCnt, snapActive, hasSnap>>

Persist ==
  /\ snapIds' = IF FIX_PruneOnPersist THEN PruneIdsOf(ids, cnt, active) ELSE ids
  /\ snapActive' = IF FIX_PruneOnPersist THEN PruneActiveOf(ids, cnt, active) ELSE active
  /\ snapCnt' = cnt
  /\ hasSnap' = TRUE
  /\ UNCHANGED <<ids, cnt, active, nextID, settleDue>>

Restart ==
  /\ hasSnap
  /\ ids' = IF FIX_PruneOnPersist THEN PruneIdsOf(snapIds, snapCnt, snapActive) ELSE snapIds
  /\ active' = IF FIX_PruneOnPersist THEN PruneActiveOf(snapIds, snapCnt, snapActive) ELSE snapActive
  /\ cnt' = snapCnt
  /\ nextID' = snapIds[Len(snapIds)]
  /\ settleDue' = FALSE
  /\ UNCHANGED <<snapIds, snapCnt, snapActive, hasSnap>>

Init ==
  /\ ids = <<1>>
  /\ cnt = [w \in Ids |-> IF w = 1 THEN 1 ELSE 0]
  /\ active = 1
  /\ nextID = 1
  /\ settleDue = FALSE
  /\ snapIds = <<1>> /\ snapCnt = cnt /\ snapActive = 1 /\ hasSnap = FALSE

Next ==
  \/ \E d \in {-1, 1} : SwitchRel(d)
  \/ \E w \in Ids : SwitchId(w)
  \/ \E d \in {-1, 1} : WheelRel(d)
  \/ \E src \in Ids, dst \in Ids : MoveNode(src, dst)
  \/ \E src \in Ids, dst \in Ids : OverviewDropMove(src, dst)
  \/ \E w \in Ids : CloseWin(w)
  \/ OpenWin
  \/ Settle
  \/ DropSettle
  \/ Persist
  \/ Restart

Spec == Init /\ [][Next]_vars

TypeOK ==
  /\ Len(ids) >= 1 /\ Len(ids) <= IdMax
  /\ \A i \in 1..Len(ids) : ids[i] \in Ids
  /\ \A i, j \in 1..Len(ids) : i < j => ids[i] < ids[j]
  /\ active \in 1..Len(ids)
  /\ nextID \in 1..IdMax + 1
  /\ cnt \in [Ids -> 0..2]
  /\ settleDue \in BOOLEAN
  /\ hasSnap \in BOOLEAN
  /\ snapCnt \in [Ids -> 0..2]
  /\ \A w \in Ids : Has(ids, w) \/ cnt[w] = 0
  /\ hasSnap =>
       /\ Len(snapIds) >= 1 /\ Len(snapIds) <= IdMax
       /\ \A i \in 1..Len(snapIds) : snapIds[i] \in Ids
       /\ \A i, j \in 1..Len(snapIds) : i < j => snapIds[i] < snapIds[j]
       /\ snapActive \in 1..Len(snapIds)
       /\ \A w \in Ids : Has(snapIds, w) \/ snapCnt[w] = 0

StoreShape == \A i \in 1..Len(ids) : ids[i] <= nextID

NoGhost ==
  \/ settleDue
  \/ \A i \in 1..Len(ids) : cnt[ids[i]] > 0 \/ i = active

SnapshotClean ==
  \/ ~hasSnap
  \/ \A i \in 1..Len(snapIds) : snapCnt[snapIds[i]] > 0 \/ i = snapActive

====
