# Boot survives one failed read after the retirement request

`master-succeed boot` no longer stops when a single orca read fails after the retirement request has been sent. A failed screen read in step 5 only means the FIN is not on the screen at that poll, so polling continues to the same `--fin-timeout`. In step 6 a failed measurement (screen read, terminal list or transcript read) drops a running quiet window and can neither start one nor count as quiet, so it can only delay the close. A close still needs `--quiet` seconds of successful, equal measurements. Printing the answer is best-effort: a failed `--cursor` read prints an `answer not printed` note and never changes the exit code or the close. If every read keeps failing, boot still exits 45 (step 5) or 46 (step 6) and names the last failure. The step 7 gates are unchanged.

The re-print fact now reads "in turns with no other answer text", and the tail-only report names both causes of a missing age.
