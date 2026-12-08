# Parse tracker output, bound launch-env lookup, and extend pane sweep

Dispatch now parses tracker JSON from stdout while reporting stderr separately, refuses a parent with a missing or non-string status, and records a measured pane worktree path or an empty value in card notes. The dispatch-card tests cover pane-card reuse, warning-bearing tracker responses, retry status, and worktree measurement. Close-reason tests now require the complete merge SHA.

The launch-env plugin bounds its workspace lookup at 500 ms, and the plugin runbooks describe activation checks, approval-command replay, cleanup, and the meaning of a failed workspace lookup. The pane sweep recognizes indented frame-top status rows, promptless live turns, indented prepared prompts, and multibyte markers under the POSIX locale. The self-check documentation records its cache writes. Existing installations should re-run `template-apply` to receive these changes.
