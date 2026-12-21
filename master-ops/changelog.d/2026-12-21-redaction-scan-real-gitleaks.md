# redaction-scan calls a real gitleaks binary

`scripts/redaction-scan.sh` now resolves gitleaks once at start to a real executable, skipping any PATH entry under a mise shims directory and falling back to `mise which gitleaks` when only a shim exists. Every engine call uses that one path. A mise shim resolves the global mise config and can spawn rustup first, which stalled a one-commit scan for about 25 minutes on a loaded host. No executable found is the same fail-closed error as before.
