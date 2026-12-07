## Digest collection and a non-executable probe binary

This call site's crash is prevented at the shared runner, not at this line. `run_process` in `src/master_runtime/core/acceptance/process.py` now catches `PermissionError` and reports the result as not launched, with return code 126; `_collect_processes` here already only inspects the returncode, so a non-executable `pgrep` comes back as an unavailable process observation instead of propagating past this call.

The fix landed in commit 6aa20d0, with a regression row in `tests/test_acceptance_process.py::test_run_process_maps_a_permission_error_onto_an_exit_code`. A second pass in commit d8600cf narrowed the catch from a bare `OSError` to `PermissionError` specifically, so an unrelated resource error (for example too many open files) no longer gets the same "permission denied" label; that narrowing is covered by `test_run_process_does_not_mislabel_an_unrelated_os_error_as_permission_denied` in the same file.
