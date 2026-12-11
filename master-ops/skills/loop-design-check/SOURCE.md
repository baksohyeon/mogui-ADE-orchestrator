# Source

- Origin: `affaan-m/ECC`, path `skills/loop-design-check/SKILL.md`, `https://raw.githubusercontent.com/affaan-m/ECC/b38be6a7f6350964d59328b52f0624e1d1d552d1/skills/loop-design-check/SKILL.md`
- Commit: `b38be6a7f6350964d59328b52f0624e1d1d552d1`
- Fetched: 2026-11-11
- sha256: `d48c239c8b9ff253d103d7de7b9839c5bf9dbd3c90eddef7c4ac612b28d71bbd`
- License: MIT. See `LICENSE` in this folder, a byte-for-byte copy of the upstream `LICENSE` at the same commit.

## Why this one

A machine-decidable done criterion, a "must not" boundary, a retry cap, and a
hand-to-human condition, all in one place in a contract.

## Vendor-neutral reading

The vendored `SKILL.md` matches the recorded SHA-256; `scripts/test-source-skill-hashes.sh` verifies it. Read Claude-only phrases this way:

| Phrase in `SKILL.md` | Vendor-neutral reading |
|---|---|
| `/loop`, `/goal`, `/schedule` | the same actions written as steps |
| dispatching and waiting on a loop's workers | `scripts/dispatch` and Orca orchestration |
| `autonomous-loops`, `continuous-agent-loop` | other ECC skills, not shipped here (they are vendor-bound to the mechanism layer) |
| "Claude Code sub-agents" | dispatched workers |
| "a main Claude" (loops, dispatching plan/build/judge) | a master or a dispatched worker |
| `CLAUDE.md` (bloated, stale memory) | the workspace card, or an install's own bootstrap file in general |
