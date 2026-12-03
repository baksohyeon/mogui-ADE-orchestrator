- Product-path guard now closes the legacy-mode bypass where xargs writes hidden
  behind command-position wrappers were admitted, including `ls P | timeout 5
  xargs touch`; wrapper parsing fails closed for unparseable forms while
  read-only wrapper cases remain admitted.
- Wrapper operands stay out of nested command arguments, `taskset -c` keeps its
  CPU-list mode, and `sudo -e` or `sudo --edit` file operands are classified as
  writes.
- Function-body analysis resolves known shell-variable bindings in `GIT_*`
  assignments, including `GIT_DIR`, `GIT_WORK_TREE`, and `GIT_INDEX_FILE`.
- Braced shell-variable destinations such as `${r}/f` are resolved across
  bare and wrapped `cp` and `install` commands before write targets are
  classified.
- The Bash guard now runs its isolated parser from a shipped Python module,
  rejects incomplete or ambiguous parser verdicts, resolves symlinked hooks,
  and closes wrapped `time` output and piped `find` to `rg` to `xargs` writes.
