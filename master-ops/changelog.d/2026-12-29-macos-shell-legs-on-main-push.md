# Run the macOS shell legs on pushes to main

`shell-tests` and `rendered-shell-tests` build their runner list from the event
name: a pull request runs `ubuntu-latest`, and a push to `main` runs
`ubuntu-latest` and `macos-latest`. macOS arm64 runner capacity left those legs
queued and then `CANCELLED` with 0 steps on pull requests, so the checks a pull
request waits on no longer include a macOS shell leg. Job names and the ubuntu
leg's check names are unchanged, so the required checks still match.
