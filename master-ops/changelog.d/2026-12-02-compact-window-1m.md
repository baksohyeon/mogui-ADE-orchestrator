Pin the auto-compact window (2026-12-02):

- Onboarding and upgrades write `CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000` so the succession monitor's 70-90% band stays aligned with the 1M window.
- Add a CI-safe context threshold check that skips when the GSD monitor hook is unavailable.
