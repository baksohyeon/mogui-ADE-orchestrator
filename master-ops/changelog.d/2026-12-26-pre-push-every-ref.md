# Scan what each pushed ref adds to the remote it is pushed to

The template `hooks/pre-push` now scans, for every pushed ref, each commit reachable from the pushed sha that no remote-tracking ref of the pushed-to remote reaches, and never scans the working tree in place of a pushed commit. A push by URL or to an unfetched remote scans the ref's whole history through the new `scripts/redaction-scan.sh --history REV` mode, which includes the root commit.
