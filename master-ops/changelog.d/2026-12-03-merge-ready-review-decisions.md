- `scripts/merge-ready` now measures every reviewer's latest APPROVED, CHANGES_REQUESTED,
  or DISMISSED decision across all commits and blocks while any reviewer still requests
  changes. COMMENTED and PENDING reviews leave that decision unchanged, malformed review
  data is unmeasurable with exit 2, and the summary names the reviewer and commit.
