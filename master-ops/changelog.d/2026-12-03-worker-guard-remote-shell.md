# Worker-mode grammar for ssh, scp, and rsync

- The product-path guard in worker mode admits `ssh`, `scp`, and `rsync` commands
  that fit a narrow grammar: `-i`/`-F` files and the `ssh` remote command are not
  local write targets, `host:path` operands are remote, local sources and input
  redirections are read, and a local destination or a writing redirection
  outside the root stays denied. The grammar needs the bare command
  name with nothing earlier in the command that could rebind it (such as a `PATH`
  assignment, `hash`, or an expansion like `$((PATH=1))`), a host that is not
  this machine (by name, by the `HostName`, `ProxyCommand`, `LocalCommand`, or
  `KnownHostsCommand` that `ssh -G` reports for it, or an address this
  machine can bind), no `ProxyJump` other than `none` in what `ssh -G`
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
  every mode, after a `cd` that does not lead its list, the extra pass also
  checks from the earlier working directory what can run there. After a `cd`
  that starts its list or follows `&&`, that is what comes after the `&&`
  chain that follows the `cd`. After a `cd` that follows `||` or `|`, is
  piped, or has a parenthesis in its own segment, that is all of the rest.
  In every mode, a `#` right after `;`, `&`, `|`, `(`, or `)` is denied: the
  shell reads it as a comment in some positions and as a word in others, and
  so is a `#` after a blank inside `${...}` or right after a
  backslash-newline. A grammar denial names no `host:path` remote path and
  no `-i` or `-F` file; it can name the path of an `scp://` operand.
  Known limits: `ssh -G` runs a `Match exec` command from the ssh config, a
  `Match command` or `Match sessiontype` block for the target host is not
  checked, and a host resolved when the guard checks the command can resolve
  elsewhere when it runs. OpenSSH also records new host keys in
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
  directory named `-` and does not follow `CDPATH`, for every command.
