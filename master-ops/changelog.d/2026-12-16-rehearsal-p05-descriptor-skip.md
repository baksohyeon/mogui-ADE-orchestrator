# Skip rehearsal check P05 when no workspace descriptor exists (ops #264)

Onboarding rehearsal check P05 reports SKIP ("no workspace descriptor; the template ships only the example") when `config/workspace-descriptor.json` is absent, and keeps validating the file when it is present, so an invalid present descriptor still FAILs. A SKIP no longer fails the run's exit code. `scripts/test-onboarding-rehearsal.sh` has one row each for absent, valid, invalid and unparsable.
