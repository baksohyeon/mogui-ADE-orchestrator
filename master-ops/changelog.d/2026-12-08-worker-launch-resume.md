# Harden worker launch and resume paths

Worker dispatch now restores the Claude write-root guard when a recorded resume command omits `--settings`, checks declared master-side tools before pre-trust and check-only completion, resolves `id:` and `folder:` worktree selectors for pre-trust and downstream probes, and reports Codex hooks-review prompts without closing the owner's pane. Regression coverage exercises command-shape refusals, required-tool declarations, selector resolution, hook reporting, and the resume settings re-attachment.
