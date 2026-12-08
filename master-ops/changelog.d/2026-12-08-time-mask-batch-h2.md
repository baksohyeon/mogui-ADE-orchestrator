# Promote the time-mask warning and workspace card guidance

The template now ships a warn-only time-mask hook for supported tracker writes,
Orca message bodies, and new content under `memory/` or `docs/`. The hook uses one
template-owned pattern module, is wired through onboarding, logs every call, and
keeps the write path unblocked. The workspace cards now record agreement playback
and three-line build intent, and a new runbook documents one contract and dispatch
per repository for periodic multi-repository work plus unregistered repository setup.
The bare-`cd` guidance is included in the promoted hook behavior; existing installations
run `template-apply` to receive these changes.
