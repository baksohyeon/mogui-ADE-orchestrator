- Product-path guard fixes for #394 and #396 now ship in the template, covering
  mutating Git push forms, shell expansion writes, function and environment
  indirection, function-body writes, `find` write actions, and guarded Git
  directory targets while
  preserving the template's `{{OPS_REPO}}` runtime-config stamping.
