---
status: active
summary: guards configured product roots against unauthorized writes
---

# Product Path Guard

`scripts/hooks/product-path-guard.sh` is a `PreToolUse(Edit|Write|NotebookEdit|Bash)`
hook that denies a file-tool write into a configured product root, and denies
a Bash command whose best-effort parse shows it touching one. In legacy mode
(`MOGUI_PRODUCT_GUARD_FAIL_CLOSED` unset or `0`) a command that touches a
product root must also match a known read-only shape or it is denied; in
fail-closed mode (`MOGUI_PRODUCT_GUARD_FAIL_CLOSED=1`) it must be in the
measured allowlist at `scripts/hooks/product-path-guard-readonly-allowlist.txt`
instead. The three shapes below are legacy-mode admissions only: none of them
widen fail-closed mode.

## Heredoc bodies

A heredoc body (`<<WORD`, `<<-WORD`, `<<'WORD'`, `<<"WORD"`, `<<\WORD`) is
stripped, terminator line included, before the command is tokenized. Prose in
the body — an apostrophe, unbalanced quotes, anything — can no longer break
the tokenizer into a fail-closed "unparseable command" denial. Detecting the
operator itself is quote-and-comment-aware (`printf "%s" "use <<EOF"` is not
a heredoc, since the `<<` sits inside a double-quoted string; `echo hi # see
<<EOF below` is not one either, since it follows an unquoted `#` — this one
matters: without it, a real command on the next line could be misread as the
comment's "heredoc body" and silently dropped from the guard's view while
Bash still executes it) and does not require whitespace before `<<`
(`cat<<EOF` is recognized same as `cat << EOF`). A `<<<` here-string is not a
heredoc and is untouched. If a heredoc's terminator is never found, the
command is still treated as unparseable, exactly as before this change.

An operator preceded by an odd run of backslashes (`ls \<<EOF`) is not a
heredoc: bash reads an escaped `<` as a literal plus an input redirection, so
the following lines stay commands. A backslash-newline line continuation
inside the body is removed first, matching bash's own removal, so a `$(` or
backtick split across two lines by one still triggers the check below. When
the delimiter is unquoted (`<<EOF`), bash expands the body, so a body
containing `$(`, a backtick, or a `${...@P}` prompt-expansion transformation
is denied as unparseable (`heredoc body expansion`) instead of stripped; the
guard does not evaluate it. A bare `${...}` parameter expansion without
`@P` runs no code, so it does not trigger this check on its own. Under
`MOGUI_PRODUCT_GUARD_FAIL_CLOSED=1` that check is unconditional; in legacy
mode the body instead gets the same `cd`,
product-root, and redirect-into-root scrutiny already applied to an
interpreter-fed heredoc body below, and is also denied when the hook's own
working directory is itself under a product root, since a relative write
that scrutiny cannot see would still land inside it; otherwise it is
admitted. The legacy-mode root test resolves a body token's path spelling
(an absolute path, a symlinked spelling, `~/...`, `$HOME/...`, a `./`- or
`../`-relative spelling, or a bare relative spelling with a slash) against
the hook's working directory instead of matching the configured root's exact
realpath string, so a spelling that never contains that string still denies.
A bare directory name with no slash at all (`$(cp source product-root)` with
the working directory beside the root) is not resolved by this test and is a
known gap left for a later round.
A quoted delimiter (`<<'EOF'`, `<<"EOF"`, `<<\EOF`) keeps the body
literal and it is stripped as before.

The operator's own line keeps its tokens: a redirect into a product root on
that line (`cat > <root>/file <<'EOF'`) still denies. When the operator line
is a bare interpreter invocation with no `-c` — `bash <<'EOF'`, `python3
<<'EOF'` — the heredoc body is the whole script, exactly as opaque as a `-c`
body, so it gets the same scrutiny before being stripped: a `cd`, the same
path-spelling resolution the legacy-mode unquoted heredoc body uses, or a
redirect into the root denies the command outright (`opaque interpreter
heredoc body may contain an unparsed write`), applied regardless of mode. The interpreter need not be the line's
first token: the operator line is segmented on `;`/`&&`/`||`/`|`/`&`, the
same way the main parser segments a whole command, so `true && bash
<<'EOF'`, `cd /tmp; python3 <<EOF`, and `echo x | sh <<EOF` all get scrutiny
on whichever segment carries the redirect. A heredoc consumed as plain data
by a non-interpreter command, or as stdin data alongside an explicit `-c`
script, is not treated this way — only an interpreter reading its own code
from the heredoc is.

## Comments

An unquoted `#` starts a comment after a blank, a newline, or at the start
of the command. A `#` right after `;`, `&`, `|`, `(`, or `)` is denied as
unparseable, in every mode: the shell reads `true;#x` and `(true)#x` as a
comment, but `x=(a)#x` only in zsh, and `$(( (1)#x ))`, `${x:-a;#b}`, and a
zsh `(#i)` glob as words, so a guard that guessed could hide a `cd` the
shell skips or a write the shell runs. A `#` after a blank inside an unquoted
`${`, counted to its closing `}`, is denied for the same reason
(`echo ${x:- #}; touch y` runs `touch`). A `#` right after a
backslash-newline is denied too: the shell removes the backslash-newline and
then reads the `#` by what comes before it, so `true;\` and a `#` on the next
line count as `true;#`, and `(( 1 \` and a `#` on the next line hide a later
`touch` the shell runs.

Known limits: the guard reads a `#` after a blank as a comment to the end
of the line even where the shell runs what comes after it. Inside `((`,
`$[`, and zsh `$((`, the shell expands the rest (`(( 1 #$(touch y) ))` runs
`touch`), and after `((` it goes on to the next command. Inside backquotes
the comment ends at the closing backquote, and inside a `${` that holds
nested double quotes (`"${x:-" #"}"`) the `#` is text. Each of these hides a
write from the guard, as it does on `main`.

## Interpreter arguments

An interpreter command (`bash`, `sh`, `dash`, `ksh`, `zsh`, `python`,
`python3`, `perl`, `ruby`, `node`) no longer denies merely because some
argument's text contains a product root. A plain argument is a write shape,
and still denies, only when a product path follows `-o`, `--output`, or a
literal `>` inside that same argument token, or when it is inside a `-c` body
that a known writer (`cp`, `mv`, `tee`) would write to. A plain argument with
no such shape is a read: the interpreter is given a path to open, and opening
is not writing. This also means a plain argument naming a product path is no
longer counted as a touch on its own — the command still denies if it touches
the root some other way (cwd under the root, a redirect, a `-o`/`--output`
flag). A `-c` body is otherwise unchanged: it still denies on a `cd`, a root
substring anywhere in the body, or a redirect into the root, and a bare `-c`
run from a cwd under the root is still denied unconditionally, matching the
fail-closed rule.

## Legacy read-only policy

This section covers commands that reach the `legacy_readonly`/
`legacy_git_readonly` gate — that is, a command that touches a product root
some way other than a plain interpreter argument (shape 2 above already
admits that case without reaching this gate at all: `python3
<root>/script.py` from a cwd outside the root is a read regardless of this
section, since the argument alone is never counted as a touch).

`legacy_readonly` gained `diff`, `cmp`, `comm`, `wc`, `sort`, `uniq`, `cut`,
`tr`, `shasum`, `sha256sum`, `md5`, `xxd`, `od`, `less`, `more`, `jq`; `git
blame`, `git cat-file`, `git ls-tree`, `git merge-base`, `git merge-tree`,
`git rev-list`, `git branch --show-current`, `git worktree`, `git fetch`
joined `legacy_git_readonly`. `git worktree` is listed as its raw command
class, but `git worktree add`/`remove`/etc. are still independently caught
and denied as write-capable before this gate is reached — in practice only
`git worktree list` passes. `diff`/`cmp`/`sort` lose the admission if an
`-o`/`--output` flag resolves into the root (`sort -o <root>/out` writes
there, unlike its other listed siblings); `uniq`/`xxd` lose it if their
second positional operand — an optional output file, not an input file —
resolves into the root, after first accounting for each command's own
value-taking options (`-s`, `-f`, `-w` for `uniq`; `-s`, `-l`, `-c`, `-g` for
`xxd`) so a flag's value is never mistaken for that operand.

`sed` and `awk` are admitted through a separate branch, not the
`legacy_readonly` set: without `-i` anywhere in a combined short-flag
cluster (`-ni` disqualifies just as `-i` alone does), without `-f` (an
external script file this guard cannot read the contents of), and without an
unsafe construct in the inspected program text. For `sed` that is a `w`, `W`,
or `e` command — `w`/`W` need not be followed by whitespace (`s/a/b/w/path`
is a valid write with no space before the filename), and `e` (standalone or
as the `s///e` flag) executes its match as a shell command. For `awk` that is
a `system(` call, or a literal `>` or `|` in the program text (`print >
file`, `print | "cmd"`, and `"cmd" | getline` are program-level I/O and
command execution this guard has no other way to see). Any one of these
keeps the denial (an in-place edit is already caught earlier as write-capable
when it touches the root).

`python3` admits, when it reaches this gate (see above — cwd under the root
is the common way), only when it has no `-c` argument and its first
non-flag argument is `-` or resolves outside every product root.

`git branch` admits only the exact `--show-current` invocation; any other
`git branch` invocation (creating, deleting, renaming a branch) is still a
write and is unaffected by this addition.

## Worker mode

A dispatched worker is guarded by the same hook with the territory flipped.
When `MOGUI_WORKER_WRITE_ROOT` is set to an absolute path, everything outside
that root is guarded and `product_repositories` is not read (a worker's
worktree sits under a product root by design, and worker mode does not need
the runtime config at all). A file-tool write whose target resolves outside
the root is denied. A Bash command whose best-effort parse shows a write
target outside the root is denied, with the same legacy read-only admissions
master mode has: `cat`, `git -C <master checkout> status`, and the rest of
that list still pass against a path outside the root, while
`git -C <master checkout> reset --hard` does not. Four device files stay writable, `/dev/null`, `/dev/stdout`,
`/dev/stderr`, and `/dev/tty` (compared resolved), so `2>/dev/null` is not a
denial; any other `/dev` path, `/dev/shm` included, is outside the root. When
the deny rests on a path outside the root (a write target, a redirect
target, or the touching path of a read-only-policy deny), the denial text
names that path and the root; otherwise it carries no path, so a read
operand is never named as the cause. A relative or empty-after-resolution root fails closed.
An empty or unset `MOGUI_WORKER_WRITE_ROOT` is not this failure: it means master mode,
not a refusal, and a newly created Claude pane gets a non-empty, absolute path; reused panes and
other runtimes are not covered by this settings file.

In worker mode, the second pass refuses `> "$OUT"`, `mkdir -p "$PWD/build"`, and `cp a "${DEST:-./b}"`; `scripts/test-product-path-guard.sh` covers all three forms.

What it leaves out, by design or as a known gap:

- `cd` to a directory outside the root is denied by the existing legacy rule
  for entering guarded territory; reach another checkout with `git -C`
  instead. `cd` back into the root is admitted, so a worker whose shell cwd
  drifted outside can recover.
- The raw root-substring heuristics are off in worker mode, since mentioning
  the root is the normal case there. An opaque interpreter body
  (`python3 -c "open('/elsewhere', 'w')"`) is therefore admitted unless it
  carries a redirect or `cd` the parser can see; this is best effort, like
  every Bash parse in this hook.
- Temporary files outside the worktree (a host scratchpad, `/tmp`) are
  outside the root and denied. A worker keeps its temporary files inside its
  worktree, untracked.

### Remote shells: `ssh`, `scp`, `rsync`

A worker may reach a server over `ssh` and copy from it into its root. The
host check applies name and address-class checks, then requires each resolved
address's local bind attempt to fail with `EADDRNOTAVAIL`. This machine's own
public or NAT address can pass when it is not assigned to a local interface,
and can still reach this machine's sshd with a usable key.

The grammar bounds direct `ssh`, `scp`, and `rsync` commands only. Worker
mode refuses `sftp`, including `sftp -b` and commands piped to it, and
`ssh-copy-id` outright, also behind `command`, `exec`, `env`, `nice`, `timeout`,
`sudo`, a backslash, an absolute path or a variable holding the name, in any
letter case, and wherever the word stands in command position: after `{`, `(`,
`!`, `if`, `then`, `else`, `elif`, `do`, `while` or `until`, and inside a
function body. The message names the tool; sftp batch files are not parsed.
Worker mode also refuses `pkill`, `killall` and `killall5` by a raw-text word match (card mgm-u0mf part B, RCA 2026-12-10: a worker's own `pkill -f` matched and killed the master session's argv). Before matching, the guard removes each backslash-newline pair (bash joins those lines, so `pk\` plus a newline plus `ill` is `pkill`), then quotes and backslashes, from the whole command text, heredoc and `-c` bodies included, then looks for any of the three names as a case-insensitive word. No command position is located, so `coproc pkill x`, a `case` arm, `if true; then sudo pkill foo; fi`, `bash -o pipefail -c 'pkill foo'`, `bash --noprofile -c 'pkill foo'`, `bash -c 'true; pkill foo'`, `X=pkill; echo $($X foo)`, `"pk"ill` and `pk\ill` are all refused by the same rule. The guard exists to stop a worker's accidental kill-by-name, not to defeat an adversary. Accepted false positives: a command that only prints or lists one of the words is refused too (`echo if pkill`, `echo ';' pkill`, `echo x | xargs echo killall`, `cat pkill.txt`); a worker rarely needs to print them, and the message says which word matched. A worker that maintains this guard is refused for commands that only name the words too (`grep -rn pkill src/`, a commit message containing them, or a path containing them). Master-mode verdicts do not change.

The `pgrep`/`pidof` plus `kill` rule below scans raw text in the same way.

`kill` itself stays admitted for a literal pid or a pid held in a variable, including `kill -- -<pgid>`. It is refused only when the same command also uses `pgrep` or `pidof`: round 2 replaced the pipe/substitution-shaped check with a plain text match for both words anywhere in the command, since a pid can also reach `kill` through a `for`/`while` loop or an intermediate variable (`for p in $(pgrep -f x); do kill $p; done`, `pids=$(pgrep -f x); kill $pids`, `pgrep -f x | while read p; do kill $p; done`, `pgrep -f x | xargs -n1 kill -9`), and no per-shape check short of a shell interpreter reaches every one of those. `pgrep`/`pidof` alone, and `kill` of a literal pid or a variable without either word elsewhere in the same command, stay admitted. Master-mode verdicts do not move. Its denial text states what was matched: the command holds both words, and the guard cannot tell whether the pid came from the name match, so `kill` belongs in its own command on a pid the worker started and recorded.

Interpreter-wrapped forms such as
`bash -c 'ssh host true'`, and wrappers that run a command without parsing it
(`setsid`, `caffeinate`, `watch`, `parallel`, `find -exec`, `env -S`, a name
split across a variable such as `t=sft; $t"p"`), are outside this grammar as well. In worker mode only, a segment whose command
word is exactly `ssh`, `scp`, or `rsync` (not a path such as `./ssh`) is read
as whole shell words when every word fits a narrow grammar. The grammar
trusts that name to run the installed
program, so it applies only while every earlier segment of the command is
`cat`, `cd`, `echo`, `ls`, `mkdir`, `pwd`, or `true` whose words fit the
character rule below and hold no redirection (so no expansion such as
`$((PATH=1))`), whose name no exported bash function takes, and, for `cd`,
whose operands are `.` or start with `/`, `./`, or `~` and hold no `..` (bash
looks up any other name in `CDPATH` first, `cd -` goes to `OLDPWD`, and `cd`
undoes `..` as text while the guard resolves it through links) and that
leads its list: it is the first command or follows `;`, `&`, or the end of a
line that does not end in `&&`, `||`, `|`, or `|&`, it is
not in a pipeline (`|&` is a pipe too) or a list run in the background with `&`, and no `||`
follows it before the next `;` (otherwise the shell may skip it, run it in a
subshell, or go on after it fails), or
another `ssh`, `scp`, or `rsync` segment that fits the grammar itself: anything
else before it, such as a `PATH` assignment, `hash`, `alias`, or `source`,
could change what the name runs. For the same reason it does not apply while
the hook's environment exports a bash function of that name
(`BASH_FUNC_ssh%%`). An `rsync` into a local destination that keeps links
(`-a`, `-l`, `--archive`, `--links`), and an `scp -r` from a local source
into a local destination (OpenSSH runs `cp -r`, which copies a link as a
link), fit only with one source, whose remote path holds only the characters
listed below, only as the last segment, only in the foreground, and only
when every earlier segment ends in `;`, `&&`, or a newline: a link one source
creates could redirect a file from another source, a later write, or a write that runs at the same
time after `&` or `|`, all checked before it ran, and the remote shell splits
and expands a path with spaces, globs, or braces into several sources. The
guard checks one command at a time, so it refuses a trailing `&` on a
link-keeping transfer too. The regression rows pair each grouped `rsync`
payload with its bare form: a brace group, a subshell, and groups nested in
either order get the same verdict. A single foreground transfer is admitted.
A trailing `&`, a later write after `;` or `&&`, a pipe into `tee`, `-K -r`,
and `command` or `exec` prefixes are refused in the paired rows. The pairs
also cover `-av`, `-l`, `--archive`, and `--links` in backgrounded groups, a
foreground group after `true`, and a group before a later background command.
Quoted closing delimiters naming a later command are checked as commands.
The inner transfer uses the bare grammar's own option and prefix checks;
an unquoted closing delimiter preserves the separator after its group. In worker
mode an `ssh`, `scp`, or `rsync` segment that does not fit is denied, also
when a path or a wrapper in `WRAPPER_NAMES` runs it: `env`, `nice`, `nohup`,
`time`, `command`, `builtin`, `exec`, `xargs`, `timeout`, `stdbuf`, `ionice`,
`chrt`, `taskset`, `sudo`, or `doas`. An `ssh`, `scp`, or `rsync` that the
command starts any other way gets no grammar check, so there `-J`, a
`ProxyJump` or `ProxyCommand`, and a host that is this machine are not denied:
after another wrapper such as `setsid` or `caffeinate`, inside a `bash -c` or
`sh -c` string or an `eval` body, through `find -exec`, or through git's
`core.sshCommand` or `GIT_SSH_COMMAND`.

The grammar:

- Characters: the shell, zsh as much as bash, must pass every word through
  unchanged. Outside quotes (a backslash quotes the character after it), a
  word holds only letters, digits, and `_ . @ : / , + % - = ~`. It does not
  start with `=` or `~`, except a leading `~/` that the shell expands to the
  home directory, holds no `==`, and holds no `~` when it holds `=`. So zsh
  `=cmd` and `=(...)`, glob qualifiers such as `*(e:...:)`, globs, braces,
  `!`, and bash's `name=~/x` do not fit, in the `ssh` remote command too;
  quoted, they go to the server as written. No word, quoted or not, holds
  `$`, a backtick, or a command substitution, and no unquoted word is
  punctuation alone (`|&`) unless it is a redirection. A quoted or escaped
  `>` or `<` is not a redirection, so it does not fit, and the command holds
  no carriage return, which Python's word splitting treats as a space and
  the shell keeps inside a word.
- Local words: outside the `ssh` remote command, an option value or a local
  operand holds only letters, digits, and `_ . @ : = / -`, with an optional
  leading `~/`; quotes inside a word and spaces inside a word do not fit.
- Options: `ssh` takes the flags `46aCfKkNnqsTtvxy` and the values `-i`,
  `-F`, `-p`, `-l`. `scp` takes `346BCOpqrv` (not `-T`, which accepts any name the server
  sends) and `-i`, `-F`, `-P`,
  `-l`, and no option after its first operand. `-o` takes only
  `Key=Value` for `BatchMode`, `Compression`, `ConnectTimeout`,
  `ConnectionAttempts`, `IdentitiesOnly`, `LogLevel`, `Port`, `RequestTTY`,
  `ServerAliveCountMax`, `ServerAliveInterval`, `StrictHostKeyChecking`,
  `TCPKeepAlive`, and `User`. `rsync` takes single-letter flags without a
  value. It refuses `-K`, which writes through a link to a directory in the
  root, and `-R`, which recreates the sender's path, links in it included.
  Its long options are the sets `RSYNC_FLAG_LONG_OPTIONS` (such as
  `--archive`, `--delete`, `--links`), `RSYNC_PATTERN_LONG_OPTIONS`
  (`--exclude`, `--include`, `--chmod`), and `RSYNC_PLAIN_LONG_OPTIONS`
  (`--bwlimit`, `--timeout`) in `product_path_guard.py`, and one `-e` or
  `--rsh` only when the value is `ssh` with options that fit. A second `-e`
  or `--rsh` does not fit: rsync runs only the last one.
  The `-i` and `-F` values are files under `~/.ssh/`, spelled with `~/` or
  as the absolute path under the `HOME` the hook runs with, whose real path,
  links and `..` resolved, stays under `~/.ssh/`. OpenSSH expands a
  leading `~` in `-i` itself but not in `-F`, so a `-F` value fits only as
  its own unquoted word starting with `~/.ssh/`, which the shell expands; a
  quoted, escaped, or attached `~`, or one inside an `-e` value, would name a
  `~` directory under the working directory. Forwarding flags
  (`-A`, `-X`, `-Y`, `-g`, `-L`, `-R`, `-D`) do not fit.
- Operands: `[user@]host:path`, with no `/` in the host part, is remote. A
  path starting with `//` fits only in the lowercase `scp://` form of an
  `scp` operand, since scp and rsync connect to the host before the colon of
  any other `host://...`. An
  `scp://` path with `%` or `+`, which scp decodes, or with a `:` in its
  user, does not fit; its
  path may hold any characters but space and is the server's to expand. An
  rsync daemon operand (`host::module` or `rsync://`) does not fit. Any other
  operand is a local path and holds no `:`. An `rsync` with a remote operand
  fits only with an explicit `-e ssh` or `--rsh=ssh`, which overrides
  `RSYNC_RSH`.
- Hosts: the guard checks the name as written against local names and
  loopback spellings: `localhost`, a name ending in `.localhost`, this
  machine's host name (also as
  `<short name>.local`), `localhost.localdomain`, `ip6-localhost`,
  `ip6-loopback`, a name the hosts file maps to a loopback address (the file
  `MOGUI_PRODUCT_GUARD_HOSTS_FILE` names, or `DEFAULT_HOSTS_FILE` in
  `product_path_guard.py` when it is unset or empty), `0.0.0.0`, or any
  `127.0.0.0/8` address, including short and numeric forms such as `127.1`
  or `2130706433`. IPv6 addresses such as `::1` hold a `:` and do not fit
  either. It then runs `ssh -G` with the segment's own `-F`, `-o`, `-p`
  (`scp -P`), `ssh -l`, and `-i` values and the operand's user, `scp://` included,
  the remote command and `-N` or `-s` session flags. For `scp` it checks the
  sftp subsystem and both legacy scp transfer commands; for `rsync` it checks
  both server directions. These queries read the ssh configuration without
  connecting, so `Match command` and `Match sessiontype` can change the host
  being checked. `scp -R` does not fit because it delegates a connection to
  another machine's ssh configuration.
  A host does not fit when `ssh -G` fails or takes more
  than `SSH_LOOKUP_SECONDS`, when the configuration sets `ProxyCommand`,
  `LocalCommand`, or `KnownHostsCommand` (each runs a local command), when the
  resolved `HostName` is a name above, or when any resolved address is
  loopback, unspecified, link-local, multicast, or one this machine can bind.
  IPv4-mapped IPv6 addresses receive the same IPv4 checks. Addresses in
  `0.0.0.0/8`, `::/96`, and `64:ff9b::/96` also stay outside the grammar.
  For every returned address that passes those filters, `binds_here` attempts
  a local socket bind. A successful bind refuses the host; `EADDRNOTAVAIL`
  classifies the address as remote. This machine's public or NAT address,
  such as a cloud elastic IP or a router's forwarded address, can pass when
  it is not assigned locally and can still reach this machine's sshd with
  a usable key. One rejected address refuses the host. Empty answers,
  resolver errors, lookup timeouts, malformed addresses, and bind failures other than
  `EADDRNOTAVAIL` refuse it too. Configuration and DNS lookups share a
  `HOST_LOOKUP_BUDGET` of four seconds per parser invocation; each lookup
  has at most `SSH_LOOKUP_SECONDS`. A timed-out ssh query terminates its
  process group, including a `Match exec` child holding its output pipe.
  After a `cd` that fails or does not lead its list, the extra pass checks
  the command again within its own shorter time limit. A host for which
  `ssh -G` reports a `ProxyJump` other than `none` does not fit, and neither
  do `-J` and `-o ProxyJump=...`: ssh runs each jump through a shell and
  expands `%` tokens in it.
- `ssh`: the destination holds no `/` or `:`. Options after it are still
  options, as OpenSSH parses them, except `-l` and `-o User=`, which do not
  fit there: ssh keeps a user the destination names, while `ssh -G` would
  take theirs. A destination without a user gets the same rule, which only
  denies more. The first word after them starts the remote command, whose
  words meet the character rule and are otherwise not checked.
- Redirections: after the first redirection, the rest is redirections whose
  targets are local paths, except fd duplications such as `2>&1` and `>&-`.
  A file descriptor is one unquoted digit touching the operator (`2>`). The
  `2` in `2 >` is an operand, and a segment with a longer number touching an
  operator (`10>`) does not fit, because zsh passes that number as an operand.

In a segment that fits, a local destination and the targets of redirections
that write (any operator with `>`, `<>` included, except a descriptor
duplication) are the write targets, each resolved as one path against the
working directory; a local source and an input redirection (`<`, `<<<`, a
heredoc) are read, so they may be outside the root;
`/dev/null` and the other writable devices stay exempt. When `scp`
copies into an existing local directory, the name each source gets there
(the last part of its path, remote or local) is a write target too, so a link
of that name in the root that points outside is denied; a source whose last
part is not a plain name (empty, `.`, `..`, a glob, `~`) does not fit. `scp -r`
into a directory where that name already is a directory is denied, because
scp writes through the links inside it. `rsync` without `-K` replaces a link
in the root instead of writing through it. The `-i` and `-F`
files are read, not written, so a key under `~/.ssh` is admitted. Known
limits: `ssh -G` runs a `Match exec` command from the ssh configuration, as
`ssh` itself would. The guard resolves a host when it checks the command, so
a name whose address changes before the command runs can still reach this
machine. `ssh -G`, like `ssh`, reads
the configuration in the account's home directory, not under `HOME`.
OpenSSH also records new
host keys in `~/.ssh/known_hosts`. The guard reads only its own
environment: an alias or function for `ssh`, `scp`, `rsync`, `cd`, `ls`, or
another command that the user's shell profile defines, and that the agent's
shell loads, can change what a command that fits runs. Inside an interpreter
`-c` string or an `eval` body, an `ssh`, `scp`, or `rsync` segment gets the
older token check instead of the grammar. That check does not deny `-J`, a
`ProxyJump` or `ProxyCommand`, or a host that is this machine, and does not
read a bare `..` as a path, so `eval 'scp host:f ..'` writes outside the root,
as `eval 'cp a ..'` does on `main`. The guard reads `cd -` as a directory
named `-` and does not follow `CDPATH`, so after such a `cd` a relative path
in any command is checked against a directory the shell may not be in; the
grammar does not apply after such a `cd`. A `cd` that does not lead its list,
or sits in parentheses, leaves two working directories the shell may be in, so the extra pass checks
the rest of the command from both, in every mode. A `cd` in a subshell whose
parentheses are in other segments, as in `(true; cd x; )`, is read as moving
the shell. The extra pass reads the `&` of a `2>&1`, `&>`, or `>&` as a
background `&`, so a `cd` with one later in its list counts as not leading it
too. Checking from the earlier directory can then deny a write that stays in
the root, as in `cd x && touch ../y 2>&1` or `ls && cd x && touch ../y`. End
the list at the `cd` with `;` or a newline, or put the `cd` first, as in
`cd x; touch ../y 2>&1`, `ls; cd x && touch ../y`, or
`cd x && ls && touch ../y`; a subshell such as `(cd x && touch ../y)` is still
denied. A narrower check let a write outside the root through three ways: an
escaped `<` or `>` before a background `&`, a piped `cd` with a `2>&1`, and an
`&&` chain that ends inside parentheses. Fixtures in
`scripts/test-product-path-guard.sh` deny each of them. The grammar applies in
worker mode only.

In every mode every Python the hook starts runs with `-I`, so neither the
working directory nor `PYTHONPATH` nor the user site directory is on its
import path, and a `json.py` in the working directory is not imported. A
parser result that is not one `ALLOW` or `DENY` line with a non-empty class
and reason after the decision (the reason runs to the end of the line,
tabs included), optionally followed by one `OUTSIDE` line, is denied.

### How a worker gets it

`scripts/dispatch` writes one settings file per claude dispatch at
`~/.mogui/worker-settings/<task-id>.json` (under `MOGUI_STATE_DIR` when that
seam is set), never inside the worktree and never committed, and launches the
worker with `claude ... --settings <that file>`. The file carries two
`PreToolUse` matchers, `Edit|Write|NotebookEdit` and `Bash`, each running
this hook as `MOGUI_WORKER_WRITE_ROOT=<worktree> MOGUI_RUNTIME_HINT=claude
<scripts>/hooks/product-path-guard.sh`, and `permissions.defaultMode`
`bypassPermissions`, the mode `--dangerously-skip-permissions` already gives
the worker, which keeps claude's "Make auto mode your default permission
mode?" question off its first screen. It holds the worktree path, the hook
path and that mode only: no pane handle, no token, no secret.

A reused pane (`--terminal`) is not covered: its claude is already running,
so `--settings` cannot reach it, and rewriting the file it launched with
does not either (measured 2026-11-10 on claude 2.1.319: after the file was
repointed at a new root, the running pane still refused writes against its
launch-time root). `dispatch` writes no file for a reused pane and prints
`write root: not enforced on a reused pane`; dispatch to a new pane when the
task needs its write root. No cleanup
path removes the file today: `worker-reap` lives in `src/` and was outside
this change, so the files accumulate one per claude dispatch until a later
round adds removal there.

Codex workers receive their write root from the workspace-write sandbox through
`--approve-for-me` (measured 2026-11-11); `codex_bypass_approvals_and_sandbox: true`
selects the unsandboxed bypass path. An eligible sandbox escalation under
`--approve-for-me` is decided by the Codex automatic reviewer, not by a human;
whether it ever approves a write outside the worktree is unmeasured; one
observation on 2026-11-12 recorded 7 `~/.mogui` writes denied with none escalated.

## Profile settings.json (master mode)

Profile-wide harness settings change only after the owner approves in
AskUserQuestion. In master mode the guard therefore answers a write to
`$CLAUDE_CONFIG_DIR/settings.json` (when set) or `~/.claude/settings.json`,
compared after `realpath`, with a PreToolUse decision on stdout and exit 0:
`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"..."}}`.
The reason tells the agent to ask the owner in AskUserQuestion first. It is
`deny` because the hooks reference documents `deny` as enforced in every
permission mode, including `--dangerously-skip-permissions`, and does not say
that a hook `ask` still prompts there.

- File tools compare the resolved target.
- Bash is a read allowlist. A command whose text names a target (the resolved
  path, `~/.claude/settings.json`, `$HOME/.claude/settings.json`,
  `${HOME}/.claude/settings.json`, `$CLAUDE_CONFIG_DIR/settings.json` or
  `${CLAUDE_CONFIG_DIR}/settings.json`, with or without quotes around the
  variable, anywhere in the text, heredoc and `-c`/`-e` bodies included) is denied unless
  the whole command is a read: `cat`, `head`, `tail`, `less`, `grep`, `rg`
  (without `--pre` or `--hostname-bin`), `jq` (no redirection, no in-place flag), `diff`, `cmp`,
  `wc`, `ls`, `stat`, `test`, `[`, joined only by `|`, `&&`, `||` or `;`, or a
  `python3 -c` or `python3 - <<'TAG'` body that only reads (no write call, no
  import beyond `json`, `re`, `sys`, `pathlib`, `collections`, `itertools`, and
  `open` only in read mode, and no f-string, whose braces run code). A command substitution, backtick, redirection or
  anything the check cannot read is a deny. This is an allowlist because write
  forms (`rsync`, `perl -pi`, `node -e`, an unexpanded `$CLAUDE_CONFIG_DIR`, a
  python heredoc) kept appearing faster than they could be listed, and a read
  is the shorter list to get right.
- The text check also counts four spellings as naming a target, so the same
  read allowlist applies to them: the spellings above with their quotes removed
  (`"$CLAUDE_CONFIG_DIR"/settings.json`); the bare name `settings.json`, or a
  bare glob that matches it (`set*.json`), after a `cd` or `pushd` into the
  profile directory in any spelling the guard resolves; and a path glob that can
  match a target (`~/.claude/set*.json`). `cd` is on the read list, so
  `cd ~/.claude && cat settings.json` still passes. A python body containing an
  f-string is not read-only; the check tokenizes the body, so `f'` inside an
  ordinary string or a comment does not count, and a body that does not tokenize
  is treated as having one. A text check that returns nothing (a crash) is a
  deny, not a pass.
- The parser's resolved path tokens still run as a second layer for the spellings
  the text check cannot see (a `cd` through a variable, then a relative
  path), with a control run against an unreachable root so denials that do not
  depend on the settings path are dropped.
- The project `.claude/settings.json`, `settings.local.json` and lookalike
  names (`settings.json.bak`) are not matched by this profile-settings rule;
  the product-root guard still applies to a project file inside a configured
  product root.
- The rule guards the two `settings.json` files and not their directory. It
  refuses a command that names one of them unless it is a read, or a write
  operand that can resolve to one; it admits a command that only mentions a
  path under the profile directory, such as `echo "$CLAUDE_CONFIG_DIR"` or
  `model-drift-audit --transcript "$CLAUDE_CONFIG_DIR/projects/<slug>/<session>.jsonl"`,
  including when that directory has a space in it (`Application Support`).
- Worker mode is unchanged: the profile file is outside a worker's write root
  and was already refused.
- `MOGUI_SETTINGS_JSON_EDIT_OVERRIDE=1`, set by the owner when starting the
  session, skips this check only; the rest of the guard still runs.

## Testing

`scripts/test-product-path-guard.sh` covers a pass/deny pair per shape above,
plus dedicated cases for `git blame`, `git worktree list`, `git fetch`,
`git branch --show-current`, and `git branch <name>` staying denied, and a
worker-mode block: a file-tool write and a Bash redirection inside the root
pass, the same two outside the root deny and name the root and the path, and
the remote-shell cases above pass or deny the same way. The host-resolution
probe loads the remote grammar definitions and supplies deterministic DNS,
bind, and ssh-configuration responses. It covers special address ranges,
mixed answers, resolution and socket failures, command and session matches,
and a remote address and this machine's interface as controls.

## Further Reading

- Hook fire coverage: [hook-coverage-report](../../scripts/hook-coverage-report)
