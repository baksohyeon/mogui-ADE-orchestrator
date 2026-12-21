# Dispatch refuses a model the runtime does not offer

`dispatch` now stops before any task, worktree or pane exists when the chosen or derived model is absent from the runtime's offered list (`orca agent models`, or the host's own list for cursor, agy and grok), or when the vendor map rejects it and no list can be read. The message names the runtime, the model and the offered models, and the exit code is 2. When the offered list cannot be measured, dispatch keeps its warning and proceeds. `model_facts.py` gains an `offered <runtime>` command that prints the ids.
