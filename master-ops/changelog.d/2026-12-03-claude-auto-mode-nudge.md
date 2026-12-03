- `scripts/dispatch` declines claude's "Make auto mode your default permission mode?" start-screen
  question with Esc before injecting the spec, through the new
  `scripts/claude-auto-mode-nudge-answer`. Measured on claude 2.1.335, Esc closes the question and
  keeps bypass permissions whichever option the cursor is on; the answerer sends no other key, so
  it cannot choose "Yes". When the question cannot be declined, or the tool is missing, dispatch
  exits 3 without injecting.
- The answerer judges only from the rendered screen (`orca terminal read --screen`). It sends Esc
  only after two reads in a row show the question as the bottom of the screen (its title, description
  and both options, matched across the rows a narrow pane wraps them onto, with nothing below), and
  reports the question absent only after two reads in a row show claude's input box at the bottom. A screen showing neither, such as a claude that has not drawn yet, is
  re-read for about 23 s and then stops dispatch instead of letting the spec land on a late
  question. With claude's prompt on screen the step takes about 1.1 s.
- The question's title, description, "Yes" and "No, keep" lines now classify as `hook-trust`, so a
  copy still open after inject is reported as an unconsumed spec. Measured, the accumulated output
  of a pane with the question open keeps only the "Yes" line and sometimes the description.
