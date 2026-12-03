- `scripts/dispatch` answers claude's "Make auto mode your default permission mode?" start-screen
  question with "No, keep bypass permissions" before injecting the spec, through the new
  `scripts/claude-auto-mode-nudge-answer`. It moves the cursor by arrow keys, sends Enter only
  after a re-read shows the cursor on the "No, keep" line, and never chooses "Yes". When the
  question cannot be answered, dispatch exits 3 without injecting.
- The question and its "No, keep" option now classify as `hook-trust`, so a copy that appears
  after inject is reported as an unconsumed spec.
