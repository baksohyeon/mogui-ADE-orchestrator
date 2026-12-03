- `scripts/dispatch` answers claude's "Make auto mode your default permission mode?" start-screen
  question with "No, keep bypass permissions" before injecting the spec, through the new
  `scripts/claude-auto-mode-nudge-answer`. It moves the cursor by arrow keys, sends Enter only
  after a re-read shows the cursor on the "No, keep" line, and never chooses "Yes". When the
  question cannot be answered, dispatch exits 3 without injecting.
- The answerer judges only from the rendered screen (`orca terminal read --screen`). A blank
  screen, `screen-unavailable`, or a title drawn without readable options is re-read and never
  counted as "question absent"; if no readable screen settles it, dispatch exits 3 without
  injecting. Two reads in a row showing claude's input prompt end the wait: measured about 1.1 s
  on a claude pane showing that prompt, and about 4.6 s on a readable screen showing neither the
  question nor the prompt, which waits all six reads.
- The question and its "No, keep" option now classify as `hook-trust`, so a copy that appears
  after inject is reported as an unconsumed spec.
