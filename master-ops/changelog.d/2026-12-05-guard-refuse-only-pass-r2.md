# Refuse worker-mode product writes admitted by the main parser

Public installers now refuse these worker-mode forms: `> "$OUT"`, `mkdir -p "$PWD/build"`, and `cp a "${DEST:-./b}"`.
