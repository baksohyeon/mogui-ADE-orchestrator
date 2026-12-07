# PR #463 round-nine review drafts

These drafts correspond to the six unresolved cubic threads at the round-nine review head. The master posts replies and resolves threads after the final verification pass.

## PRRT_kwDOTaJ-eM7Akf27

File: `master-ops/onboarding/02-workspace-facts.md:76`

The heading now says `product_repositories` is required and `transcript_globs` is optional. This matches the body, which requires an owner-confirmed product repository and leaves an unmeasured transcript glob unset.

## PRRT_kwDOTaJ-eM7Akf3G

File: `master-ops/scripts/test-memory-curate-i4-hook.sh:202`

The workflow fixture now trims the Beads ownership keys to the twelve copied bodies and regenerates `MEMORY.md` from those bodies. The check asserts exit 0, the INFO I4 truncation message, and no WARN I4 line, so the row isolates the informational finding.

## PRRT_kwDOTaJ-eM7Akf3O

File: `master-ops/scripts/test-memory-curate-i4-hook.sh:170`

The workflow fixture now invokes the configured `"$PY"` interpreter, including the apply row. This keeps the regression portable when the test selects an interpreter other than `python3`.

## PRRT_kwDOTaJ-eM7Akf3e

File: `master-ops/scripts/worker-pane-sweep:71`

The finished-row matcher now retains `Worked`, `Baked`, `Cooked`, and `Finished` for glyphless and `•` summaries. Regression rows cover glyphless `Baked` and bulleted `Cooked` summaries so stale live scrollback cannot keep a completed pane classified as working.

## PRRT_kwDOTaJ-eM7Akf3j

File: `master-ops/onboarding/06-tracker.md:27`

The text now separates the 12,000-byte `bd prime` cap from the measured 5,897-character host inline limit. It identifies output above the character limit as an informational warning and keeps the compact `.beads/PRIME.md` remedy.

## PRRT_kwDOTaJ-eM7Akf3r

File: `master-ops/scripts/test-land.sh:154`

The CRLF probe now runs after a known runtime config is installed and requires the expected `land: <fixture> is not a git repository` validation error. The test also continues to reject the prior interpreter diagnostic, proving that the `allowed` probe result was accepted first.
