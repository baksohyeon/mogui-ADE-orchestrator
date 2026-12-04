# Codex rollout snapshots deduplicate symlink aliases

Codex rollout snapshots now resolve physical paths before counting candidates, so account homes that share one sessions directory no longer make one worker appear as multiple rollouts. The dispatch runtime regression suite covers shared symlinked homes, pre-existing rollouts, and genuinely ambiguous new rollouts.
