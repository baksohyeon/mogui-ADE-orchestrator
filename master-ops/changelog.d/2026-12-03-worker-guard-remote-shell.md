# Worker-mode grammar for ssh, scp, and rsync

- The product-path guard in worker mode admits `ssh`, `scp`, and `rsync` commands
  that fit a narrow grammar. `sftp`, including `sftp -b` and commands piped
  to it, and `ssh-copy-id` are not parsed by this grammar.
  For covered commands, `-i`/`-F` files and the `ssh` remote command are not
  local write targets, `host:path` operands are remote, local sources and input
  redirections are read, and a local destination or a writing redirection
  outside the root stays denied. The grammar needs the bare command
  name with nothing earlier in the command that could rebind it (such as a `PATH`
  assignment, `hash`, or an expansion like `$((PATH=1))`), a given host name
  and configured `HostName` that pass the local-name checks, resolved addresses
  that pass the address filters and fail a local bind with `EADDRNOTAVAIL`,
  no `ProxyCommand`, `LocalCommand`, or `KnownHostsCommand` from `ssh -G`,
  no `ProxyJump` other than `none` in what `ssh -G`
  reports, and a `-F` file
  spelled `~/.ssh/...` or as the absolute path under `HOME/.ssh/`, whose real
  path stays under `~/.ssh`. Every word, the `ssh` remote command's too,
  must be one the shell leaves unchanged outside quotes, so zsh `=cmd`,
  `=(...)`, and glob qualifiers do not fit.
  An `scp` copy into a directory also checks the name each source, remote or
  local, gets there, `scp -r` is denied when that name is already a directory
  there, and `rsync -K`, `rsync -R`, `scp -T`, a quoted `>`, a spaced file descriptor
  number, a carriage return, a second `rsync` `-e` or `--rsh`, an `-l` or
  `-o User=` after the `ssh` destination, a `host://...` operand other than
  `scp://` in `scp`, and an `scp://` path with `%` or `+` or a `:` in its
  user do not fit.
  An `rsync` into a local destination that keeps links, and an `scp -r` from a
  local source into a local destination, fit only with one plain source, as
  the last segment, and after earlier segments that all end in `;`, `&&`, or
  a newline, and the grammar does not apply after a
  `cd` whose operand bash may look up in `CDPATH` or holds `..`, after `cd -`,
  after a `cd` that does not lead its list (after `&&` or `||`, also on the
  next line, before `||`, in a pipeline, `|&` included, or in the background),
  or after a command an exported bash function takes. In worker mode an
  `ssh`, `scp`, or `rsync` segment outside the grammar is denied, also when a
  wrapper the guard unwraps, such as `env`, `sudo`, or `xargs`, runs it. In
  every mode, a `cd` that does not lead its list makes the extra pass check
  the rest of the command from both working directories the shell may be in.
  In every mode, a `#` right after `;`, `&`, `|`, `(`, or `)` is denied: the
  shell reads it as a comment in some positions and as a word in others, and
  so is a `#` after a blank inside `${...}` or right after a
  backslash-newline. A grammar denial names no `host:path` remote path and
  no `-i` or `-F` file; it can name the path of an `scp://` operand.
  Known limits: this machine's own public or NAT address can pass the bind
  check when it is not assigned locally and can still reach its sshd with a
  usable key. `ssh -G` runs a `Match exec` command from the ssh config.
  Its query includes the remote command and session flags; scp queries
  include the sftp subsystem and legacy transfer commands, and rsync queries
  include both server directions, so `Match command` and `Match sessiontype`
  blocks can select the host being checked. A host resolved when the guard
  checks the command can resolve elsewhere when it runs. OpenSSH also records
  new host keys in
  `~/.ssh/known_hosts`, outside the root. As on `main`, the guard reads a `#`
  after a blank inside `((`, `$[`, zsh `$((`, backquotes, or a `${` with
  nested quotes as a comment to the end of the line, while the shell runs
  what comes after it. An alias or function from the
  user's shell profile can change what a command that fits runs. An `ssh`,
  `scp`, or `rsync` inside a `bash -c` or `sh -c` string, an `eval` body,
  `find -exec`, or git's `core.sshCommand` or `GIT_SSH_COMMAND` gets no
  grammar check, so `-J`, a `ProxyJump` or `ProxyCommand`, and a host that is
  this machine are not denied there, and inside a `-c` string or an `eval`
  body a bare `..` destination is not denied. The guard reads `cd -` as a
  directory named `-` and does not follow `CDPATH`, for every command. A
  `cd` with a `2>&1`, `&>`, or `>&` later in its list, or after `&&`, counts
  as not leading its list, so a write that stays in the root can be denied,
  as in `cd x && touch ../y 2>&1` or `ls && cd x && touch ../y`; end the list
  at the `cd` with `;` or a newline, or put the `cd` first. Fixtures deny
  three ways a narrower check let a write outside the root through.
