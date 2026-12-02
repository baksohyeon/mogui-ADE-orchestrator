Pin the auto-compact window (2026-12-02):

- Onboarding and upgrades write `CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000`; the succession monitor's 70-90% band uses the statusline bridge's effective `threshold_tokens` denominator of 967000 after its 33K reserve, so 70% is about 677K and 90% about 870K, with configured monitor thresholds required for warning and critical states.
- Add a CI-safe context threshold check for the 650K, 680K, and 880K boundaries that uses 30% warning and 10% critical thresholds, isolates session files, and skips when the GSD monitor hook is unavailable.
