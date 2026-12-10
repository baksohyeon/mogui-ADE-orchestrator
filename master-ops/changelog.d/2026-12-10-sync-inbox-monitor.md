# Keep successful waits with stray stderr

`inbox-monitor` keeps a wait successful when it delivers its result alongside a
stray non-JSON stderr line.
