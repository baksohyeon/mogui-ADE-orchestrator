# dispatch stops on the claude cloud-memory dialog

`dispatch` now recognizes Claude Code's first-run dialog "Turn on cloud memory for local sessions?". It stops before inject with exit 3, cancels the task, releases the tracker claim and leaves the pane open; choose "Not now" there, then dispatch again with `--terminal <handle>` and the original card choice (a card already opened under `--parent` is named with `--card`). A failed pre-inject pane read warns and continues, and a dialog that appears after inject is reported by name.
