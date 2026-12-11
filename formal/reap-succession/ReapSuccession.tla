------------------------- MODULE ReapSuccession -------------------------
(***************************************************************************)
(* Property: within the interleavings modeled here, handle recycling,     *)
(* reaping, and concurrent worker-wait lock recovery cannot close an      *)
(* unrelated session, delete a protected branch, or give two waiters one  *)
(* Run lock. Retire lists and closes in ONE step, so a recycle between    *)
(* the list (succession.py:404) and the close (:439) is not covered.      *)
(* Patched = FALSE models the code at cd9b1fa9; TRUE models the audit fix.*)
(***************************************************************************)
EXTENDS FiniteSets
CONSTANT Patched

Handles   == {"hSelf", "hPred"}
Protected == {"main", "master"}
Waiters   == {"w1", "w2"}

VARIABLES term,        \* handle -> session id currently bound to it
          recycled,    \* predecessor handle was rebound to an unrelated session
          retired,     \* retire_predecessor already ran
          closed,      \* set of session ids closed by retirement
          dispatchBr,  \* branch of the dispatch's worktree_selector
          deleted,     \* set of branches deleted by `orca worktree rm --delete-branch`
          lock,        \* lockfile content: "none", "dead" (stale pid), or a waiter
          pc           \* waiter -> program counter of _acquire_lock

vars == <<term, recycled, retired, closed, dispatchBr, deleted, lock, pc>>

Init ==
  /\ term = [h \in Handles |-> IF h = "hSelf" THEN "sSelf" ELSE "sPred"]
  /\ recycled = FALSE /\ retired = FALSE /\ closed = {}
  /\ dispatchBr \in {"feat"} \cup Protected
  /\ deleted = {}
  /\ lock = "dead"
  /\ pc = [w \in Waiters |-> "start"]

(* ---- succession.py: handle recycling and retire_predecessor ---- *)

\* The predecessor exits and its handle is rebound to an unrelated worker.
Recycle ==
  /\ ~recycled /\ ~retired
  /\ term' = [term EXCEPT !["hPred"] = "sWorker"]
  /\ recycled' = TRUE
  /\ UNCHANGED <<retired, closed, dispatchBr, deleted, lock, pc>>

\* Caller pins target_handle = hPred AND target_session_id = sPred.
\* _retirement_candidates (succession.py:1530) keeps a session when ANY
\* criterion matched (OR); the fix requires ALL exact criteria (AND).
Matches(h) ==
  IF Patched THEN (h = "hPred" /\ term[h] = "sPred")
             ELSE (h = "hPred" \/ term[h] = "sPred")

Retire ==
  LET cands == {h \in Handles : Matches(h)} IN
  /\ ~retired
  /\ retired' = TRUE
  /\ closed' = IF Cardinality(cands) = 1 /\ "hSelf" \notin cands
                 THEN closed \cup {term[CHOOSE h \in cands : TRUE]}
                 ELSE closed
  /\ UNCHANGED <<term, recycled, dispatchBr, deleted, lock, pc>>

(* ---- worker_reap.py: selector path removes the worktree and branch ---- *)

\* worker_reap.py:412 -> _remove_worktree:1550 passes --delete-branch with no
\* protected-branch check; the non-selector path checks it at :596.
Reap ==
  /\ IF Patched /\ dispatchBr \in Protected
       THEN deleted' = deleted
       ELSE deleted' = deleted \cup {dispatchBr}
  /\ UNCHANGED <<term, recycled, retired, closed, dispatchBr, lock, pc>>

(* master-tick only reads (reap_blocker); it has no mutating action. *)

(* ---- worker-wait: _acquire_lock (lines 767-805) ---- *)

Create1(w) ==
  /\ pc[w] = "start"
  /\ \/ /\ lock = "none"
        /\ lock' = w /\ pc' = [pc EXCEPT ![w] = "holding"]
     \/ /\ lock = "dead"
        /\ lock' = lock /\ pc' = [pc EXCEPT ![w] = "sawDead"]
     \/ /\ lock \notin {"none", "dead"}
        /\ lock' = lock /\ pc' = [pc EXCEPT ![w] = "refused"]
  /\ UNCHANGED <<term, recycled, retired, closed, dispatchBr, deleted>>

\* Unpatched: lock_path.unlink() (:797) removes whatever file is there now.
\* Patched: takeover only if the file still holds the pid that was read.
Unlink(w) ==
  /\ pc[w] = "sawDead"
  /\ IF Patched /\ lock # "dead"
       THEN lock' = lock /\ pc' = [pc EXCEPT ![w] = "refused"]
       ELSE lock' = "none" /\ pc' = [pc EXCEPT ![w] = "unlinked"]
  /\ UNCHANGED <<term, recycled, retired, closed, dispatchBr, deleted>>

Create2(w) ==
  /\ pc[w] = "unlinked"
  /\ IF lock = "none"
       THEN lock' = w /\ pc' = [pc EXCEPT ![w] = "holding"]
       ELSE lock' = lock /\ pc' = [pc EXCEPT ![w] = "refused"]
  /\ UNCHANGED <<term, recycled, retired, closed, dispatchBr, deleted>>

Release(w) ==
  /\ pc[w] = "holding"
  /\ lock' = IF lock = w THEN "none" ELSE lock
  /\ pc' = [pc EXCEPT ![w] = "done"]
  /\ UNCHANGED <<term, recycled, retired, closed, dispatchBr, deleted>>

Done == \A w \in Waiters : pc[w] \in {"refused", "done"}

Next ==
  \/ Recycle \/ Retire \/ Reap
  \/ \E w \in Waiters : Create1(w) \/ Unlink(w) \/ Create2(w) \/ Release(w)
  \/ (retired /\ deleted # {} /\ Done /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

(* ---- invariants ---- *)

\* BUG-07: only the predecessor session may ever be closed.
NoUnrelatedClose == closed \subseteq {"sPred"}
\* BUG-09: a protected branch is never deleted.
NoProtectedBranchDeleted == deleted \cap Protected = {}
\* BUG-14: two waiters never hold the Run lock at once.
LockMutex == ~(pc["w1"] = "holding" /\ pc["w2"] = "holding")
=========================================================================
