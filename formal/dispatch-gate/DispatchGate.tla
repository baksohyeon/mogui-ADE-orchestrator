------------------------------ MODULE DispatchGate ------------------------------
(***************************************************************************)
(* Dispatch gate + wrapper model. See README.md for the code mapping.      *)
(* Four independent switches model the audit's fixes. All FALSE is the    *)
(* code at cd9b1fa9; all TRUE is the proposed fix.                         *)
(*   LockFix        hold the ledger lock across read and append in check() *)
(*   UniqueJob      register_job() denies a job_id that already has a row  *)
(*   SettleAll      settle_usage() marks every row of the job, not the first *)
(*   NoUnclaimLive  the wrapper never unclaims a card while its worker lives *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS N, Cap, LockFix, UniqueJob, SettleAll, NoUnclaimLive

Disps == 1..N

VARIABLES
    pc,            \* wrapper step of each dispatch
    card,          \* tracker card of each dispatch: none | claimed | released
    worker,        \* worker of each dispatch: none | live | done
    allows,        \* ALLOW rows in the ledger inside the window
    snap,          \* what an unlocked check() read from the ledger
    regRows,       \* ledger rows carrying this dispatch's job_id
    settledRows    \* of those rows, how many settle_usage marked settled

vars == <<pc, card, worker, allows, snap, regRows, settledRows>>

RECURSIVE SumOf(_, _)
SumOf(f, s) == IF s = {} THEN 0
               ELSE LET x == CHOOSE x \in s : TRUE IN f[x] + SumOf(f, s \ {x})

\* ALLOW rows with no job_id yet (_pending_dispatches)
Pending == allows - SumOf(regRows, Disps)

Init == /\ pc = [d \in Disps |-> "start"]
        /\ card = [d \in Disps |-> "none"]
        /\ worker = [d \in Disps |-> "none"]
        /\ allows = 0
        /\ snap = [d \in Disps |-> 0]
        /\ regRows = [d \in Disps |-> 0]
        /\ settledRows = [d \in Disps |-> 0]

Set(f, d, v) == [f EXCEPT ![d] = v]

(* The wrapper runs the recording check() first and exits 2 on DENY before
   resolve_tracker_card, so a denied dispatch never holds a card.
   check(): the cap test and the ledger append, dispatch_gate.py:516-529, 700 *)
Admit(d, seen) ==
    IF seen + 1 <= Cap
    THEN /\ allows' = allows + 1
         /\ pc' = Set(pc, d, "allowed")
    ELSE /\ allows' = allows
         /\ pc' = Set(pc, d, "denied")

(* LockFix: read, test and append under one _ledger_lock hold *)
CheckLocked(d) == /\ LockFix
                  /\ pc[d] = "start"
                  /\ Admit(d, allows)
                  /\ UNCHANGED <<card, worker, snap, regRows, settledRows>>

(* unpatched: _tier_window_agents() reads with no lock, :516 *)
CheckRead(d) == /\ ~LockFix
                /\ pc[d] = "start"
                /\ snap' = Set(snap, d, allows)
                /\ pc' = Set(pc, d, "read")
                /\ UNCHANGED <<card, worker, allows, regRows, settledRows>>

(* unpatched: _append_decision() takes the lock only now, :1550 *)
CheckAppend(d) == /\ ~LockFix
                  /\ pc[d] = "read"
                  /\ Admit(d, snap[d])
                  /\ UNCHANGED <<card, worker, snap, regRows, settledRows>>

(* tracker_write update --claim, after an ALLOW: the wrapper calls
   resolve_tracker_card, which claims the card *)
Claim(d) == /\ pc[d] = "allowed"
            /\ pc' = Set(pc, d, "claimed")
            /\ card' = Set(card, d, "claimed")
            /\ UNCHANGED <<worker, allows, snap, regRows, settledRows>>

(* orca orchestration dispatch --inject: the worker runs *)
Inject(d) == /\ pc[d] = "claimed"
             /\ pc' = Set(pc, d, "injected")
             /\ worker' = Set(worker, d, "live")
             /\ UNCHANGED <<card, allows, snap, regRows, settledRows>>

(* register_job() appends the job_id row, dispatch_gate.py:774-884 *)
Register(d) == /\ pc[d] = "injected"
               /\ Pending > 0
               /\ (UniqueJob => regRows[d] = 0)
               /\ regRows' = Set(regRows, d, regRows[d] + 1)
               /\ pc' = Set(pc, d, "registered")
               /\ UNCHANGED <<card, worker, allows, snap, settledRows>>

(* register denied or a later record_* step fails: fail_after_tracker_claim.
   Unpatched it unclaims although the worker is live. *)
PostInjectFail(d) ==
    /\ pc[d] \in {"injected", "registered"}
    /\ pc' = Set(pc, d, "failed")
    /\ card' = IF NoUnclaimLive /\ worker[d] = "live"
               THEN card ELSE Set(card, d, "released")
    /\ UNCHANGED <<worker, allows, snap, regRows, settledRows>>

(* worker_done: settle_usage() then the card closes, dispatch_gate.py:932-949
   (the first matching row only, unless SettleAll) *)
Settle(d) == /\ pc[d] = "registered"
             /\ settledRows[d] = 0
             /\ settledRows' = Set(settledRows, d,
                                   IF SettleAll THEN regRows[d] ELSE 1)
             /\ worker' = Set(worker, d, "done")
             /\ card' = Set(card, d, "released")
             /\ pc' = Set(pc, d, "settled")
             /\ UNCHANGED <<allows, snap, regRows>>

(* The wrapper dies between any two steps; what it already did persists. *)
Crash(d) == /\ pc[d] \in {"read", "allowed", "claimed", "injected", "registered"}
            /\ pc' = Set(pc, d, IF pc[d] \in {"injected", "registered"}
                                THEN "dead_post" ELSE "dead_pre")
            /\ UNCHANGED <<card, worker, allows, snap, regRows, settledRows>>

(* operator reruns register for the same dispatch id after a post-inject crash *)
Retry(d) == /\ pc[d] = "dead_post"
            /\ pc' = Set(pc, d, "injected")
            /\ UNCHANGED <<card, worker, allows, snap, regRows, settledRows>>

Next == \E d \in Disps : \/ CheckLocked(d) \/ CheckRead(d) \/ CheckAppend(d)
                         \/ Claim(d) \/ Inject(d) \/ Register(d)
                         \/ PostInjectFail(d) \/ Settle(d) \/ Crash(d)
                         \/ Retry(d)

Spec == Init /\ [][Next]_vars

(* No dispatches, retries or crashes exceed the tier cap. *)
FanoutCap == allows <= Cap

(* No live worker runs on an unclaimed tracker card. *)
NoLiveWorkerUnclaimed == \A d \in Disps : worker[d] = "live" => card[d] = "claimed"

(* A job id has one ledger row. *)
SingleRegistration == \A d \in Disps : regRows[d] <= 1

(* Settlement marks every row its job registered. *)
NoSplitSettlement == \A d \in Disps :
    settledRows[d] > 0 => settledRows[d] = regRows[d]
=============================================================================
