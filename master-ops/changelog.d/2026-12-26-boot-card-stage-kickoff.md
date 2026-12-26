# The boot card stages a tracked kickoff with the retirement note

Step 3 of `docs/runbooks/succession-boot-card.md` now says to commit the retirement note together with the kickoff file when the kickoff is tracked: `master-succeed spawn` appends its spawn line to the kickoff, so a note committed alone leaves that line unstaged and the next `git pull --rebase` refuses.
