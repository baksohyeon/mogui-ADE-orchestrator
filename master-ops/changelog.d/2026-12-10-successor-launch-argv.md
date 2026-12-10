# Remove kickoff text from successor argv

Fixed successor launches carrying the full kickoff body in the agent process argv. Text-only kickoffs are now persisted under `<successor root>/.orca/successor-kickoffs/`, and every host starts with a short instruction that names the absolute file path. Added a `pgrep -f` regression using a harmless dummy process and recorded the audit of other task and contract launch paths.
