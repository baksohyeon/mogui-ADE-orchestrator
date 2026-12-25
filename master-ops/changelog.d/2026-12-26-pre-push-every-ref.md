# Scan what each pushed ref adds to the destination it is pushed to

The template `hooks/pre-push` now treats as already pushed only what the destination advertises: the remote sha from stdin and the tips `git ls-remote "$2"` lists, when their objects are present locally. A ref is scanned with `--range` from that set, or with the new `scripts/redaction-scan.sh --history REV` (every commit reachable from `REV`, root included) when nothing is known. If `ls-remote` fails the hook exits 2, a tag of a blob or tree exits 2, and the working tree never stands in for a pushed commit.
