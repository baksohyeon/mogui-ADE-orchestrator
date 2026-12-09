# Fail unverified dispatches when no turn is shown

Dispatch now exits 5 and releases its tracker claim when delivery stays unverified and Orca shows no started turn or cannot report activity. The delivery line and ledger finding include the reason, and the pane stays open for inspection before any re-dispatch. The prompt is sent once to avoid duplicate delivery when the first inject arrives late; `working` and `done` activity keep the existing warning and exit 0.

The delivery regression runs its mutants under the invoking Bash, including macOS Bash 3.2, and requires each mutant run to reach the delivery check. All four rows verify the dispatch count. The smoke-test runbook describes the unknown-delivery exit statuses.
