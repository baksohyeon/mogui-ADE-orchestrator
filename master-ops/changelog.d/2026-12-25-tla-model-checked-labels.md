# Label the TLA+ models as model-checked and say where the boot session id comes from

- The two models under `formal/` now say they are model-checked at stated
  bounds, not proven, with the run date, tool versions, each configuration's
  constants and result, and whether the code they abstract changed since.
- The succession boot card says that `<own session id>` is the file name,
  without `.jsonl`, of this session's own transcript in the seat's project
  folder.
