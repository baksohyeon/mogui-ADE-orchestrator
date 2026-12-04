PR #94 shipped issue #327 items 1 to 3: no-op gate rejection, local `main` preservation after
post-push fetch failure, and an explicit `refs/heads/main` refspec. This branch switches the
remaining `scripts/test-land.sh` search checks to `rg`.
