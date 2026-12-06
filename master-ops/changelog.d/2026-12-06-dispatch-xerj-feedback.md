# Disable XERJ field reports for workers

Worker dispatch launches carry XERJ_DISABLE_FEEDBACK=true, and the prepared
worker prompt documents the shell export for reused panes. The dispatch
runbook, onboarding step, and Codex egress regression test describe and verify
the vendor-neutral field-report opt-out. Existing installations should set
`XERJ_DISABLE_FEEDBACK=true` in the master seat's shell environment file so the
master inherits the field-report opt-out.
