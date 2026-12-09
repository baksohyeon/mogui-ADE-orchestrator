# Fail unverified dispatches when no turn is shown

Dispatch now exits 5 and releases its tracker claim when delivery stays unverified and Orca shows no started turn or cannot report activity. The delivery line and ledger finding include the reason, and the pane stays open for inspection before any re-dispatch. The prompt is sent once to avoid duplicate delivery when the first inject arrives late; `working` and `done` activity keep the existing warning and exit 0.
