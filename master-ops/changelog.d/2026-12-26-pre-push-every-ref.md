# Scan every pushed ref on its own range in the pre-push hook

The template `hooks/pre-push` now scans each pushed ref separately, including a ref with no merge base with `origin/main`, and refuses a ref when there is no `origin/main` instead of scanning the working tree.
