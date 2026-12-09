# Isolate release metadata and measure caller context

Self-check and release-check tests own their scratch home, state, and report
paths. The self-check stores its version record in the same configurable state
root as its release files. Both template shell-test jobs inspect only their own
scratch homes for default-path release writes and name the responsible test.
Selector errors without a terminal handle and missing-Run errors leave the smoke unmeasured;
changed watched commands remain R5 until they can be measured with context.
The product-path guard regression also uses a scratch home for default hook event-log writes.
Release smoke classification matches the emitted Run error code; composite
internal-error messages remain broken when their detail mentions that code.
