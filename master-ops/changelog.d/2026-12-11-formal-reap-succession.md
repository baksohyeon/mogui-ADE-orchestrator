# Add a TLA+ model of succession retirement, reaping, and the worker-wait lock

`formal/reap-succession/` holds a TLC-checked model with an unpatched and a patched mode. `check.sh` passes only when each unpatched run finds its violation and the patched run finds none.
