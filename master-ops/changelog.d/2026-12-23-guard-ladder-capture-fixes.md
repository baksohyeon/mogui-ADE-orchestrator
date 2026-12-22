# guard ladder keys: linear session_id capture, no assignment logged after a bare cd

`scripts/lib/hook-fire-keys.sh` reads `session_id` with one regex match, so a large payload with `session_id` after it no longer stalls a hook (200k characters took 19 s; now under 1 s), and a `null` session_id reads as empty instead of the next key; `bash-bare-cd-warn` logs `env-assignment` instead of a target that holds `=`, so an assignment on the line after a bare `cd` never reaches the fire log or the ladder state (card mgm-6ou5, found by the template #558 review).
