# Derive PTY signal budgets from scratch-home timing

`master-ops/scripts/test-with-scratch-home.sh` derives its PTY signal budgets
from `STOP_GRACE_TENTHS` and `INT_WINDOW_TENTHS` in the helper. The INT row
allows the helper's signal window plus bounded slack, while TERM and HUP stay
below the TERM grace so a wrapper that waits through cleanup still fails.
