- Product-path guard coverage now classifies xargs writes hidden behind common
  execution wrappers, including option-consuming and unknown-option forms,
  while retaining read-only wrapper cases.
- Product-path guard function-body analysis now classifies prefixed `GIT_*`
  writes, including `GIT_DIR`, `GIT_WORK_TREE`, and `GIT_INDEX_FILE` targets.
