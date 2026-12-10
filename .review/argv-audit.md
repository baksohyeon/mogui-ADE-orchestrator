# Task and contract text argv audit

This audit covers the launch paths in `scripts/`, `master-ops/scripts/`, and the
runtime code that starts the other supported hosts. “Agent argv” means the argv
visible to the vendor agent process after Orca creates the terminal.

| Path | Text source and transport | Agent argv |
| --- | --- | --- |
| `scripts/master-succeed:94-112` -> `src/master_runtime/core/succession.py:700-774` | `--kickoff-text` or `--kickoff-file` becomes kickoff file content. Text-only content is persisted under `<successor root>/.orca/successor-kickoffs/`; the command receives the file path. | No body. The argv contains one fixed instruction naming the absolute kickoff path. |
| `src/master_runtime/core/succession.py:1324-1380` | Claude, Grok, Codex, Cursor Agent, Agy, and the measured fallback all share the fixed kickoff instruction while retaining their host-specific flags. | No body. The path reference reaches argv. |
| `src/master_runtime/core/acceptance/loop.py:168-178` -> `src/master_runtime/core/acceptance/proposer.py:62-85` | The acceptance loop reads `TASK_FILENAME` and passes the complete text as `ProposerRequest.prompt`; `build_proposer_argv` appends it to the vendor argv. | Yes. This is a separate one-shot proposer path and remains unchanged by this PR. |
| `src/master_runtime/core/adapter/profile.py:36-66` | Claude `-p`, Codex `exec`, and Cursor Agent `-p` profiles each append the proposer prompt as one argv element. | Yes. The acceptance audit identifies this as the other direct task-text path. |
| `master-ops/scripts/dispatch:4275-4277,4317-4318,4405-4407` | Contract and brief text are assembled in `SPEC` and passed to `orca orchestration task-create --spec`; terminal creation receives only `runtime_command`; injection receives only the task id and terminal handle. | No direct agent argv. Text reaches Orca's task-create argv and then the Orca injection channel. |
| `master-ops/scripts/spawn-test:478-485` | The installer prompt is sent with `orca terminal send --text` after the terminal is created. | No. The prompt uses the Orca terminal input channel. |

## Measurement

The source sweep used:

```console
$ rg -n '(orca (agent launch|worktree create|terminal create)|--prompt|--command|orchestration task-create|orchestration dispatch|runtime_command)' scripts master-ops/scripts src
```

The runtime relationship check found `scripts/master-succeed:104` as the only
non-test caller of `spawn_successor`. The regression test starts a harmless
dummy process for the old inline command and the new file-reference command,
then runs `pgrep -f` with a bracketed unique-word pattern. On the baseline, the
old inline command was found and the new-shape assertion failed with `pgrep -f
found the kickoff body in the new argv`; after the change the same test reported
`2 passed` for the startup-shape and pgrep cases.
