## release-runbook-fetch-state

At `docs/internal/release-runbook.md:125`, the flow now says that local refs and `FETCH_HEAD` may be updated, matching `git fetch origin main --tags` at line 133. The concrete replacement is the revised paragraph beginning “For a checkout where local refs and `FETCH_HEAD` may be updated,” so the runbook accurately describes the fetch-based sync and does not claim that the checkout remains read-only.

## release-runbook-temp-notes

At `docs/internal/release-runbook.md:161`, the flow now creates the notes path with `mktemp "${TMPDIR:-/tmp}/release-notes-${tag}.XXXXXX"` before the redirections at lines 162 and 166. This replacement gives each release a fresh notes file before the extracted sections are written and passed as the API release body.
