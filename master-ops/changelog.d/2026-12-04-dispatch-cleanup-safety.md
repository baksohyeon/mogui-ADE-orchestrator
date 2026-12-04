# Dispatch cleanup safety

Dispatch cleanup now handles invalid UTF-8 ledgers as readable errors, isolates path-based Git calls from inherited Git environment, verifies repository identity and branch safety before deletion, and documents explicit no-card reasons. Branch removal uses compare-and-delete `update-ref` semantics with explicit post-removal race reporting, and the regression harness preserves failures when the real Beads CLI is unavailable. The Beads stub scan requires its own file as a sentinel, so an empty or failed scan cannot be mistaken for a clean inventory.
