# dispatch cleans up after a model the CLI rejects

`dispatch` now cancels the Orca task it created, and closes the pane it created, when a failure happens before a successful inject. When the pane read after inject shows cursor, claude or grok rejecting the model in a pane this run created, it also cancels the task, closes that pane, releases the tracker claim and exits 5. An unoffered model still only warns.
