# Make worker reap safer and serialise the work ledger

The reaper now refuses a worktree on a protected branch before either removal path runs. A refused or failed reap is recorded as `reap_attempt` under the ledger lock, so only a completed reap hides a settled lease. When a later main commit edits a path a squash touched, the merged-PR proof now decides landing. The work ledger serialises mutations with a file lock and `update_track` no longer accepts status `CLOSED`; `close_track` is the one way to close a track.
