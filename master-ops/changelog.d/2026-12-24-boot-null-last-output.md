# Boot step 6 treats a null lastOutputAt as a value

`master-succeed boot` no longer stops at step 6 when the predecessor's pane reports `lastOutputAt` as null. A null now makes the raw screen, compared exactly as read, the pane part of the quiet measure; a failed or empty screen read counts as a change and restarts the window. The step 6 line names the deciding mode (`value`, or `screen` with a short hash). A property test covers the window rule.
