# Switch land search checks to rg

Issue #327: switches the remaining `scripts/test-land.sh` search checks to `rg`. Exact `--gate true`, `--gate :`, decorated `true # comment`, `true;`, `: # x`, `exit 0`, blank-line, and comment-only no-op gates now exit 2, and a failed fetch after a push leaves local `main` at the pushed sha while confirmation failure resets to the start sha.
