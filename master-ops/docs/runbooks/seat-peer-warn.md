---
status: active
summary: warns at prompt submission when another claude process sits at this seat's root
---

# Seat-peer alert hook (`scripts/hooks/seat-peer-warn.sh`)

Why: a retired master can come back. Its session is resumed with `claude --resume <id>` in a new Orca tab that Orca creates when the workspace is activated in the sidebar, and it runs as a second master in the same seat. In the case that prompted this hook it ran 36 minutes before the owner noticed. The template checks for duplicate sessions only in the succession boot comparison (`master-succeed check-duplicates`), so a session that comes back mid-run goes unseen. This hook covers each later prompt.

## The hook

A `UserPromptSubmit` hook (logic in `scripts/hooks/seat_peer_warn.py`). The seat root is `CLAUDE_PROJECT_DIR`, else the working directory, resolved to its real path. A peer is a process whose command, as `ps` shows it, starts with a path ending in `claude` (an absolute path with spaces in it still counts, and so does `/usr/bin/vim docs/claude`, because `ps` cannot show where argv[0] ends; a later argument such as `python3 ./claude --help` does not, and does not change what `--resume` reads), whose cwd is exactly the seat root, and which is not in this session's own process tree. Alert only: it always exits 0.

| State | Output | Fire-log verdict |
| --- | --- | --- |
| no other `claude` at the seat root | nothing | `pass` |
| one or more | one line per peer | `warn` |
| `ps` or `lsof` failed, or the helper crashed | one line saying the seat was not measured | `warn` |

The peer line is facts only:

```
[seat-peer] pid <pid> tty <tty> started <lstart> <resume text> at <root>; this session pid <pid> started <lstart>
```

`<resume text>` is what `ps` shows about `--resume`, one of `resume <id>`, `--resume (no id)`, `no --resume`, `no --resume before -p` or `no arguments shown by ps`.

Each session prints the corresponding fact line about the other, so the line carries no instruction. A predecessor answering its FIN sees it, and so does a revived session on its first turn.

How peers are found, and why:

- argv[0], not the executable file name. A native install runs a versioned binary whose file name looks like `2.1.348` while argv[0] stays `claude`. When this was measured, `lsof -c claude` found 3 of the 10 claude processes on the machine.
- The own-tree judgment is `scripts/lib/process_tree.py` (`process_table`, `own_session_pids`, `AGENT_PROCESS_RE`), loaded by path. The master, its ancestors and everything under the master are excluded, so a `claude -p` the master runs from a tool shell is not a peer.
- One `ps` for the process table. The cwds of the candidate claude pids come from `/proc/<pid>/cwd` where `/proc` is readable; where it is not (macOS, or a `/proc` that answers for no pid), one `lsof -a -p <claude pids> -d cwd -Fpn` over the candidate pids only. Start times come from a second `ps -o pid=,lstart= -p <pids>` over the peers and this session's master. A claude in a worktree below the root has a different cwd and is not counted.

## Expected firing during a succession handshake

The predecessor and the successor share the root until boot closes the predecessor's pane. Each sees one line about the other for the prompts in that window. That is the handshake, not a fault.

## What the master does with a line

1. Compare the two start times. Which pid is this session, and which started first?
2. Read the other pane (its tty and pid are in the line) to see what it is doing.
3. If it is a retired master that came back, run `master-succeed retire` for it.

## Latency bound

The hook runs only when a turn starts: an owner prompt, an inbox message the monitor prints, or a harness notification such as the expiry of the master's 30-minute Monitor (the inbox-monitor script's own wait expiry prints nothing). An idle master that has re-armed its Monitor therefore learns of a peer within about 30 minutes; with no Monitor and no messages there is no bound.

## Cost

Measured on 2026-12-22 with 10 claude processes, 10 runs of the whole hook: median 367 ms (range 350 to 503 ms). The time is the process table: `ps -axo pid=,ppid=,tty=,command=` alone takes about 187 ms because it reads the arguments of every process, an empty `python3` start about 110 ms, and the one `lsof` over claude pids about 59 ms. Loading the process-tree module adds about 3 ms. The `lsof -a -c claude` variant measured 0.755 s.

## Wiring

Append this entry to the existing `UserPromptSubmit` array in the workspace `.claude/settings.json`; `onboarding/08-settings-and-skills.md` carries it in the fresh-install fragment:

```json
{
  "matcher": "",
  "hooks": [
    {
      "type": "command",
      "command": "bash \"{{OPS_REPO}}/scripts/hooks/seat-peer-warn.sh\""
    }
  ]
}
```

To turn it off, remove that entry.

## Tests

`scripts/test-seat-peer-warn.sh` puts a fake `ps` and `lsof` on PATH and checks: no peer; a peer with `--resume`; a peer without; a version-named binary with argv[0] `claude`; own claude and an ancestor excluded; a descendant `claude -p` excluded; a claude in a worktree below the root not counted; two peers; a root path with a space; one `lsof` call over candidate pids only; every `--resume` spelling; claude as PID 1; cwd from `/proc` with no `lsof` call; an unreadable `/proc` falling back to `lsof`; argv[0]-only matching; a real exit 127 versus a tool that did not start; `lsof` exit 1 with partial rows and with none; `ps` failing and stalling; `lsof` failing and stalling (the line must print in under 20 s); python missing (an interpreter path that does not exist); a helper that raises; the fire log's session kind read from `$PWD`.

Every row runs against a fake `/proc` root, never the host's: `PROC_MODE=absent` (default), `empty` (a `/proc` where no read works) or `populated` (a `/proc` holding the fake pids) all pass, so a Linux host gives the same result. `HOOK_OVERRIDE`, `PY_OVERRIDE` and `TREE_OVERRIDE` run the same rows against a mutated copy.

Out of scope: other runtimes (codex, agy) as seat peers, and the Orca resume-without-`--model` point.
