# Stall check, in-place proposer restore, digest quarantine minors

`check_stall` with a progress predicate that matches no line now reports MISSING with reason NO_PROGRESS_LINE instead of reading the log's mtime. An in-place proposer that returns no candidate now triggers the restore hook before the loop ends, so the final scorecard measures the restored tree. The digest baseline quarantine no longer reuses a name that already has a reported file, matches baseline names with glob characters, and lets overlapping ticks name one file once.
