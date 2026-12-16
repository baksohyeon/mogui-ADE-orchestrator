# Serialize heavy runs across workspaces

`scripts/heavy-lock` serialises one heavy command (a pre-push hook, a test sweep) against every other heavy command on the same machine, across every workspace, through one `mkdir`-based lock under `${MOGUI_STATE_DIR:-$HOME/.mogui}/locks/heavy.lock`; a holder whose pid has died is taken over rather than waited on. See `docs/runbooks/heavy-lock.md`.
