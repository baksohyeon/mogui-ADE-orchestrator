# Keep successful waits with stray stderr

`inbox-monitor` keeps a wait successful when it delivers its result alongside a
stray non-JSON stderr line.

`inbox-monitor` reads and appends the seen file as UTF-8, preserving non-ASCII
message ids under a C locale.
