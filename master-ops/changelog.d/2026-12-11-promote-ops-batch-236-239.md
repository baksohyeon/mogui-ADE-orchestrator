# Promote ops monitor, scratch-home, model-tier, and redaction fixes

Promotes ops PRs #236, #242, #240, and #239 into the template. The monitor now wakes on `status` and proves print-before-record ordering; scratch-home dispatches through Bash with validated signal budgets; efficient Claude defaults lead with Sonnet while Haiku remains explicitly selectable; and range scans use combined merge diffs so unchanged files brought in by a merge are not charged to that merge.
