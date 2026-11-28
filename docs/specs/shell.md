# swsh: the Swift native shell

`swsh` is a standalone Swift shell with its own documented language and
conventional Unix process behavior. The same executable runs in an ordinary
terminal, in a Swiftty session, and headless as the runner inside a confined
execution context. The usage guide is [../shell.md](../shell.md).

Status: 6 November 2026. Sections 1 to 10 are implemented on macOS and Linux;
[§11](#11-confined-execution) is a proposed architecture, not an implemented
security guarantee.

## 1. Product and scope

Swift owns parsing, expansion, evaluation, logical state, builtins, and job
supervision; the operating system supplies processes, descriptors, pipes,
terminals, and signals. Bash and Zsh compatibility are outside the language
roadmap: the app keeps offering the actual interpreters and the
system-default/custom-shell route. Changing the preferred shell affects new
sessions, not running processes or the account's login shell.

### Baseline decision

The baseline is Swift 6.4.1 in Swift 6 language mode, the current Xcode 27 SDK,
and macOS 27, with exact compiler, SDK, and dependency revisions pinned in CI.
There is no older Swift or macOS path. Darwin is the first runtime. The shell
also builds, runs, and is tested on Linux, including interactive mode and job
control.

### Interpreter selection

| Invocation | Contract |
| --- | --- |
| `swsh file` or `swsh -c '…'` | Interpret the `swsh` language. |
| `swsh --agent` | Run the headless runner loop ([§11.4](#114-swsh-in-the-context)). |
| `bash script.sh`, `zsh script.zsh`, or interpreter `-c` arguments | Resolve and execute the actual interpreter; pass the argv without translating its program. |
| Executable script with a valid shebang | Use the OS interpreter-dispatch path. |
| Executable file with an unrecognized format | Report a launch error; do not retry with another shell. |
| `exec program args` in the main shell | Replace the current process, preserving its PID and inherited job context. |
| Future `source`/`.` or `eval` | Evaluate `swsh` syntax in the specified `swsh` context. |

Extensions such as `.sh` never select an interpreter. Unsupported syntax is an
error, not an automatic fallback. Child interpreters inherit the selected
environment, cwd, descriptors, and job context; their private variables and
directory changes do not mutate the parent shell.

## 2. Language

The language is small and native. None of it is Bash compatibility, and every
ambiguity is an error instead of a guess.

### Initial language contract

- Source text is valid UTF-8, with byte offsets for diagnostics. Invalid
  encoding and embedded NUL are rejected explicitly. Runtime arguments,
  environment values, filesystem names, and process output are byte-preserving;
  decoding for display is a separate operation. NUL is rejected at argv,
  environment, and path boundaries, never silently truncated.
- Supported: simple commands; single and double quotes; documented escapes;
  scalar assignments; `$NAME`, `${NAME}`, and `$?`; command lists; `&&`, `||`,
  and pipelines; plus the growth contracts below.
- A scalar expansion contributes its bytes to one argument. It never undergoes
  implicit IFS splitting and never becomes new syntax. An unset variable expands
  to an empty scalar; a word consisting only of that expansion is one empty
  argument. The only list expansion is the explicit `${name[@]}` form.
- Pathname expansion applies only to unquoted pattern syntax authored in the
  source: `*`, `?`, and bracket patterns. Quoted characters and characters from
  scalar values remain literal. A pattern with no matches is an expansion error.
  Matches sort by byte order, independent of locale. There is no recursive
  globbing, brace expansion, or tilde expansion.
- A redirection target must expand to exactly one path. Zero or multiple matches
  are errors before that command launches.
- A standalone `NAME=value` updates shell state. `NAME=value external-command`
  supplies a temporary child-environment overlay. Prefix assignments to builtins
  are rejected.
- A command containing `/` is an explicit path. Otherwise lookup is the fixed
  builtin set, then functions, then PATH. There are no aliases, lookup hooks, or
  caches.
- Startup uses `~/.swshrc` and a separate history store.

### Bound the first useful release

The stateful builtins are `cd`, `pwd`, `export`, `unset`, and `exit`; utility
builtins such as `:`, `true`, `false`, and a documented `printf` subset may be
included. An explicit executable path always permits the external utility. An
unsupported builtin pipeline stage is rejected before the pipeline launches.

### Language growth contract

- **Functions.** `name() { commands; }` defines or replaces a function,
  retaining its exact body source. A definition is standalone, without redirects
  or `&`, and cannot replace a fixed builtin. A foreground standalone call runs
  in the current shell: assignments, exports, function definitions, completion
  registrations, and `cd` persist. Prefix assignments to functions are rejected.
  `$1` through `$9` and `$#` are scalar parameters; nested calls restore the
  caller's parameters. `return [0..255]` ends only the current function and
  defaults to the last status; `exit` keeps its shell-exit meaning. Function
  recursion and parsed compound nesting, control-flow lists included, are
  limited to 16 levels, including the top parser level.
- **Function redirections** use supervised descriptor handoff and explicitly
  scoped I/O; they do not replace the shell process's standard descriptors, and
  state still persists. Parent function redirects support destinations 0, 1, and
  2; other destinations require a subshell or pipeline worker, which has a real
  process FD namespace. `exec` inside a redirected function is rejected until
  descriptor replacement and failure restoration have a separate proof. Pipeline
  and background function calls run in source workers and cannot mutate parent
  state.
- **Subshells.** `( commands )` runs an isolated logical snapshot in a fresh
  source worker ([§7](#7-private-launchers-and-worker-execution)), preserving
  the inherited cwd and ordered redirects. It supports pipelines, background
  execution, nesting, and function lookup. The worker joins its outer job's
  process group, which its children inherit; it is their sole reaper and retires
  them on exit. A child that stops itself also stops its supervising compound
  stage, and resume continues the retained child. Ctrl-C ends the compound
  worker even before child launch. Terminal stop and continue signals reach the
  compound job. Worker nesting is bounded at 128 processes.
- **Command substitution.** `$( commands )`, also inside double quotes, starts a
  separately supervised expansion job. Each selected command expands
  assignments, words, and redirects once before launch; short-circuited commands
  do not expand. Output is drained while the worker runs, preserves arbitrary
  non-NUL bytes, loses its trailing LF bytes, and contributes one scalar without
  splitting or value-origin globbing; empty output is an empty scalar. A nonzero
  worker status, a stopped substitution, a NUL byte, or output above 1 MiB is an
  expansion error (status 2); a stopped or oversized producer is aborted and
  reaped. Completed substitution effects cannot be rolled back if a later
  expansion fails.
- **Completion.** `complete command candidate ...` registers literal candidates;
  zero candidates suppresses fallback. `complete --function command provider`
  registers an existing function. The provider runs in an isolated worker with
  `$1` equal to the current unquoted token and `$2` equal to the input line, and
  prints one full candidate per LF-delimited line. Candidates are
  prefix-filtered, deduplicated, UTF-8 checked, and escaped before insertion;
  they are never parsed as executable source. Providers get `/dev/null` stdin
  and stderr, no terminal handoff, a one-second execution deadline, a 1 MiB
  output limit, and bounded job cleanup. Failure offers no completion and
  preserves the shell's status and state; timeout terminates only the provider
  job. Quoted, escaped, or expanded input is outside the editor completion
  contract.

### Second language growth contract

- **Arithmetic.** `$(( expression ))` contributes one decimal scalar, also
  inside double quotes and unquoted heredoc bodies. Values are checked signed
  64-bit integers: overflow, division or remainder by zero, a shift outside 0
  through 63, and a non-integer operand are expansion errors (status 2).
  Operators by rising precedence: `,` (runs both operands, yields the last),
  assignment (right-associative), `?:`, `||`, `&&`, `|`, `^`, `&`, `==` `!=`,
  `<` `<=` `>` `>=`, `<<` `>>`, `+` `-`, `*` `/` `%`, then unary `-` `+` `!` `~`
  and parentheses. `&&`, `||`, and `?:` evaluate only the selected operand.
  Literals are decimal or `0x` hexadecimal; a leading zero is decimal, never
  octal. Operands are `name`, `$name`, `${name}`, `name[index]`, `${#name[@]}`,
  and a nested `$(( ))`; an unset or empty name is 0. Syntax is checked when the
  command is parsed. Text after `$((` that begins with a name or path and is not
  an expression remains a substituted subshell; text that begins like an
  expression keeps its arithmetic diagnostic. `name = value`, the compound forms
  `+=` `-=` `*=` `/=` `%=` `<<=` `>>=` `&=` `^=` `|=`, and prefix or postfix
  `++` and `--` assign a scalar `name` or a list element `name[index]` and yield
  the new value, or the old one for a postfix form. Only a bare name is
  assignable: `$name = 1`, a list without an index, and an index beyond the
  list's end are errors. `--` or `++` directly before a name is a decrement or
  increment; write `- -n` for two negations. Assignments happen in the current
  shell, in source order, as the command's words are expanded and before the
  command runs: `echo $n $((n += 1)) $n` prints the old value, then the new one
  twice, and a `${name[@]}` in the same command shows the list after all of
  them. In a substitution, pipeline stage, or other worker they change only that
  worker. An index in `name[index]=value` may assign too, as in
  `list[i++]=value`.
- **Heredocs.** `[n]<<word` and `[n]<<-word` supply the lines after the
  operator's line, up to a line equal to `word`, as descriptor `n` (default 0).
  `<<-` removes leading tabs from every body line and from the delimiter line.
  An unquoted delimiter expands `$name`, `${...}`, `$?`, `$( )`, and `$(( ))` in
  the body, with `\$`, `\\`, and backslash-newline as the only escapes; any
  quoting in the delimiter makes the body literal. Several heredocs on one line
  read their bodies in order. The body is one scalar: no splitting, no globbing,
  NUL rejected, at most 1 MiB. It is delivered as a private unlinked file, not a
  pipe. A body must end inside the function, subshell, substitution, or
  control-flow command that contains its operator.
- **Lists.** `name=(words)` assigns an indexed list, `name+=(words)` appends,
  and `name[index]=value` replaces an element or appends at exactly the current
  count; `name+=value` appends bytes to a scalar. Indices are arithmetic. These
  forms are standalone assignments: they cannot prefix a command, and all
  updates in one command apply together or not at all. `${name[@]}` contributes
  every element as its own argument and must be an entire word, optionally
  double-quoted; an empty list contributes no arguments. `${name[index]}` is one
  element and `${#name[@]}` the count. A name is a scalar or a list: `$name` on
  a list, a list form on a scalar, and an index outside the list are errors.
  Lists are not exported and cannot be assigned to an exported name; `unset`
  removes them. A list holds at most 65536 elements. Workers receive lists in
  their snapshot.
- **Control flow.**
  `if list; then list; [elif list; then list;]... [else list;] fi`,
  `while list; do list; done`, `until list; do list; done`,
  `for name in words; do list; done`,
  `case word in [(]pattern[|pattern]...) list ;; ... esac`, and the group
  `{ list; }`. The words `if`, `then`, `elif`, `else`, `fi`, `while`, `until`,
  `for`, `do`, `done`, `case`, and `esac` are reserved only at command position.
  `for` expands its words once, as arguments, before the first iteration. `case`
  runs the list of the first clause with a matching pattern; the final `;;` is
  optional and a clause may be empty. A pattern matches the whole word: `*`,
  `?`, and bracket expressions written in the pattern are wildcards, while
  quoted characters and bytes from expansions are literal. A standalone
  foreground compound runs in the current shell, so assignments, `cd`, and
  function definitions persist. That includes one whose redirects name only
  descriptors 0, 1, and 2, which are scoped to the compound by the same
  supervised handoff as function redirects:
  `while read line; do ...; done < file` keeps its variables. In a pipeline,
  with `&`, or with another redirected descriptor, the compound runs in a source
  worker and cannot change the parent. A compound's status is that of the last
  command run in its selected body, or 0 when no body ran. `! pipeline` inverts
  a pipeline's status. `break [n]` and `continue [n]` act on the `n`th enclosing
  loop of the current function (default 1). A count outside 1 through the number
  of enclosing loops, or use outside a loop, is an error. Ctrl-C ends a running
  loop: a batch shell exits with 130 and an interactive shell returns to the
  prompt with status 130, including when the signal was delivered only to the
  loop's foreground job.
- **Bracket patterns.** An unquoted `[...]` in a word matches one character from
  the set, in pathname expansion and in `case` patterns: members, ranges such as
  `a-z`, and `[!...]` for any character outside the set. A `]` directly after
  `[` or `[!` is a member. The expression holds literal characters only, so a
  quote, backslash, or `$` inside it is a parse error, as is `[^`. `[:class:]`
  members such as `[[:digit:]]` work in `case` patterns and are an expansion
  error in pathname expansion. A `[` with no `]` later in the same word, and any
  other `]`, are literal, so `[ -f file ]` runs the `[` program found on PATH.
- **Parameters.** `$$` is the process ID of the session's shell; workers report
  that same shell, not themselves. `swsh file argument...` runs the file with
  `$0` set to its path and the arguments as positional parameters;
  `swsh -c source [name [argument...]]` takes `$0` from `name`. Otherwise `$0`
  is `swsh` and there are no parameters. A function call replaces the positional
  parameters, not `$0`, until it returns. `$@` and `${@}` contribute every
  positional parameter as its own argument, under the whole-word rule of
  `${name[@]}`; with none they contribute nothing, also under `set -u`. `$@` is
  not limited to nine parameters, while `$1` through `$9`, also written `${1}`,
  remain the only numbered names. One past the last argument is unset, so
  `${2-word}` selects `word` and `set -u` rejects `$2`. `shift [n]` drops the
  first `n` parameters (default 1) and renumbers the rest; a count that is not 0
  through `$#` changes nothing and reports status 2. `local name[=value]...`,
  valid only in a function and not in a subshell inside one, saves each name's
  value, list, and export state and restores them when that function returns,
  however it ends. Functions it calls see the local value. A name without a
  value starts unset. `${#name}` is a value's length in bytes. `${name-word}`
  uses `word` when `name` is unset, `${name=word}` also assigns it,
  `${name?word}` fails the expansion with `word` as its message (status 2), and
  `${name+word}` uses `word` only when `name` is set. With a colon (`:-`, `:=`,
  `:?`, `:+`) an empty value counts as unset. `word` extends to the closing
  brace: spaces are literal, quotes, escapes, and expansions apply, and it is a
  value, never a pattern. Only the selected `word` is expanded, so a
  substitution in an unused default does not run. These forms answer for an
  unset name themselves, so `set -u` does not apply to them. They are errors on
  a list, and a positional parameter cannot be assigned. Pattern-removal
  operators are unsupported.
- **`read`.** `read [-r] name...` reads one line from standard input, without
  its newline, one byte at a time so the remaining input stays available to
  later commands. Backslashes are always literal, so `-r` is accepted and has no
  effect. One name receives the line exactly, including surrounding blanks. With
  several names, fields are separated by runs of spaces and tabs, and the last
  name receives the rest of the line without surrounding blanks; names without a
  field become empty. Status 0 means a complete line; 1 means the input ended
  first, with whatever preceded it still assigned; 2 means a usage error, a line
  above 1 MiB, or a NUL byte, with nothing assigned. It polls for shutdown and
  Ctrl-C while waiting; an interrupt yields status 130 and ends an enclosing
  loop.
- **Policies.** `set -e`, `set -u`, and `set -o pipefail` (also `-o errexit` and
  `-o nounset`) enable a policy, `+` disables it, and `set` alone prints all
  three. `set` validates its whole request before changing anything and does not
  set positional parameters. Under `-e` a command that finishes with a nonzero
  status exits the shell with that status, except in an
  `if`/`elif`/`while`/`until` condition (including functions called from one),
  in any operand of `&&`/`||` but the last, after `!`, and for background jobs.
  Under `-u`, expanding an unset name is an expansion error; a name set to an
  empty value is not. Under `pipefail` a pipeline reports its last stage that
  failed, fixed when the job is launched. Workers inherit the policies with the
  rest of their snapshot.
- **Traps.** `trap source name...` registers `swsh` source for `EXIT` (or `0`),
  `HUP`, `INT`, and `TERM`, with or without a `SIG` prefix; `trap - name...`
  restores the default and `trap` alone lists registrations. Source is parsed
  when registered; an empty source ignores the signal. A trapped signal no
  longer shuts the shell down. Its trap runs at the next command boundary of the
  session driver, after any foreground job finishes, outside the interrupted
  function and loop, and `$?` is restored afterwards unless the trap calls
  `exit`. A trapped signal at the interactive prompt cancels the line being
  edited so the trap can run. The `EXIT` trap runs once when the shell exits
  normally, by `exit`, by `set -e`, or after a diagnostic, with `$?` set to the
  exit status, and may replace that status with `exit`. It does not run when an
  untrapped signal ends the shell. Traps are driver state: source workers start
  with none and run their own `EXIT` trap.
- **Parent-shell builtins.** `trap`, `set`, `read`, `shift`, `local`, `break`,
  and `continue` run only in the current shell and are rejected as pipeline
  stages; put the loop or a group in the pipeline instead.

## 3. Package shape

The `Swsh` library holds the interpreter, process runtime, and job supervision.
`SwifttyExec` and `SwshAgent` import neither the shell runtime nor the app, and
Swiftty stays out of the interpreter dependency graph. There is no public parser
protocol, embedding or plugin registry, or closure-based builtin. One concrete
job runtime owns shell processes; Swift Subprocess is not used for them, because
two reapers must never share a child.

## 4. Ownership and data representation

Each OS descriptor has exactly one owner, a noncopyable value with explicit
adoption, duplication, consuming transfer, and close; borrowed access is
scope-bound. Its destructor is only a synchronous close backstop: process
termination, terminal restoration, and child reaping are asynchronous lifecycle
work. Duplication can share the file offset and status flags; copying a logical
snapshot does not duplicate kernel state. Jobs have a stable shell job ID; raw
PIDs are not persistent identities.

## 5. State, execution, and error boundaries

One interactive session owns one process. Cwd policy is physical; only the
execution driver changes cwd, and asynchronous completion scans use their
captured directory.

The parser returns complete, incomplete, or invalid input; incomplete
interactive input requests continuation. Parse and expansion failures produce
diagnostics and status 2. A nonzero program exit is ordinary result data.

### One command driver

One FIFO driver is the only code that executes top-level requests and mutates
language state. A submission queued during suspension does not begin evaluation
then. Child notifications may update the job table while an execution awaits a
foreground result, but never admit a second evaluator. A snapshot states whether
it describes committed shell state or an in-flight command and never exposes
half-applied mutations.

### Separate three lifetimes

Cancelling a waiter on a submission removes that waiter; it does not kill an
accepted job. Foreground terminal ownership is a lease that ends when a job
completes, stops, or is deliberately backgrounded. A job belongs to the session
supervisor until its direct children are reaped; stopped and background jobs
remain registered.

A foreground wait ends as completed or stopped; `&` schedules a job. `fg`
reacquires the terminal and resumes the existing job; it never creates a
replacement process. A stopped foreground job ends its submission: the remaining
commands do not run, and `fg` does not replay them.

Terminal modes are saved separately for the editor, the baseline for new
foreground commands, and each stopped job:

- Before a foreground launch, leave editor mode and install the command
  baseline.
- When a foreground job stops, capture its modes before restoring the shell's
  foreground group and editor modes.
- On `fg`, transfer foreground ownership, restore the job's modes, then send
  SIGCONT; a restoration failure must not resume the job.
- `bg` sends SIGCONT without installing job modes or transferring ownership.
- Terminal operations use the controlling-terminal handle, independent of
  command redirections.

### Cancellation and cleanup

- Ctrl-C while editing cancels the edit; while a job owns the terminal it
  follows terminal/process-group signal delivery.
- Cancelling a completion request or UI wait sends no signal.

Cleanup is awaited and bounded by the shutdown deadlines; there are no detached
cleanup tasks. The terminal is reclaimed after both completion and stopping;
reaping occurs only after termination. If terminal restoration fails, the shell
reports it and stops accepting interactive input.

### Session shutdown policy

Shutdown starts on an accepted `exit`, EOF at an empty interactive prompt,
completion or EOF of batch input, terminal hangup, or an app close request. EOF
while a foreground command reads its input belongs to that command. Jobs are not
detached and there is no second exit confirmation.

Shutdown is idempotent: stop accepting submissions, cancel queued work, abort
unfinished launches, and keep the child-status owner until cleanup finishes.
Deadlines are monotonic from initiation, and cancellation does not reset them.

| Time | Action |
| --- | --- |
| 0 s | Send SIGHUP and SIGTERM to active owned jobs, then SIGCONT so stopped jobs can process termination. Children still behind the launch barrier receive SIGKILL directly and never execute user code. |
| 2 s | Send SIGKILL to remaining external processes. |
| 5 s | End the cleanup wait. |

- A source worker that has announced a child supervisor keeps responsibility for
  its descendants and may finish reaping within the five-second bound; its group
  is not killed while that supervisor is active. An unresponsive supervisor
  yields status 1 at the deadline.
- Explicit launch abort uses the same bounded cleanup, scoped to that launch.
- In job-control mode, signal only registered, still-live job groups. In
  inherited-group mode, signal only individually tracked, unreaped children,
  never the shared group; only direct children are guaranteed cleanup.
  Descendants that leave a job group are outside the guarantee.
- Signaling and reaping are serialized through the supervisor, so a retired PID
  or group is never signaled.

Before exit, the shell reclaims foreground ownership and restores the pre-editor
terminal modes if the terminal remains; a hangup makes restoration best-effort
but does not skip child cleanup. On success it exits with the requested status
(the last command status for EOF, `128 + SIGHUP` for hangup). If the deadline
expires or required restoration fails, it reports incomplete cleanup where an
output channel remains, exits with status 1, and leaves unreaped children to the
OS without reporting them reaped.

## 6. Process and pipeline runtime

### Native process boundary

External commands and fresh `swsh` workers start with `posix_spawn`; no Swift
runtime code executes in a forked child before exec. The app starts the outer
shell with a PTY and controlling terminal; inner jobs inherit that session and
never get a new PTY or call `setsid`.

Interactive job control gives each job its own process group and owns
foreground-terminal handoff. Batch and job-control-disabled execution keeps
children in the inherited process group: it never moves them to a background
group without a handoff and never signals the shared group. A nested interactive
shell waits or stops until its group is foreground instead of stealing the
terminal or spinning with SIGTTIN ignored.

Child signal dispositions and masks are set explicitly before exec, undoing
shell-installed ignores for signals children must receive, including job-control
signals and SIGPIPE.

### Ordered descriptors and streaming

Redirects are an ordered action list. Pipeline wiring applies first, then
command redirects, so `command >out 2>&1` and `command 2>&1 >out` differ
observably.

Builtins use explicit I/O contexts and do not redirect the shell's standard
descriptors. Descriptors are close-on-exec by default and required ones are
passed explicitly. Private worker and metadata descriptors stay disjoint from
user-visible numbers, including when relocated to avoid a redirection collision.

Filesystem redirections may block, as when a FIFO waits for a peer, so user
paths are never opened in the launch owner or in spawn file actions before the
launch barrier is released. A command with path-opening redirects starts as a
private `swsh` launcher carrying the resolved executable, argv/envp, and ordered
descriptor actions. After release, the launcher applies its redirects in order,
closes its private descriptors, and replaces itself with the executable, keeping
its PID and group. Pipe wiring and nonblocking descriptor duplication or closure
may precede release.

A redirect-open failure prints a diagnostic through the descriptor state reached
so far and exits with status 1; a replacement failure exits 126/127. Other
stages continue. A blocked launcher is already registered and signalable, so it
cannot delay later stages or bounded cleanup.

### Coordinated launch, not rollback

The launch owner allocates resources, prepares stages, registers each child
before its next suspension, establishes the job group, starts observation, and
closes parent copies of pipe endpoints as soon as the launch no longer needs
them.

- A lookup or permission failure without redirects records a synthetic completed
  result of 127/126 for that stage and closes its endpoints, so neighbors see
  normal EOF or broken-pipe behavior.
- With redirects, a supervised launcher applies the ordered actions before
  reporting the lookup failure; a redirect-open failure takes precedence with
  status 1.
- Remaining valid stages still launch. The last syntactic stage determines the
  pipeline status even if it is a synthetic failure.
- If no stage creates a process, group creation and terminal handoff are
  skipped.
- An infrastructure failure that prevents a coherent launch terminates and reaps
  already-created children, including suspended ones.

Cleanup covers resources only: it cannot roll back a truncated output file or a
command that already ran.

### Darwin launch synchronization

Job-control mode uses `POSIX_SPAWN_START_SUSPENDED` with explicit process-group
attributes: create the first child as the suspended leader, join later stages to
its group, register every child, transfer foreground terminal ownership if
required, then resume the group with SIGCONT. No user code reads the terminal
before handoff.

Inherited-group mode has no group-wide SIGCONT barrier: launchers start
unsuspended, and remaining stages launch without waiting for their redirects or
replacement.

O_NONBLOCK does not substitute for the requested blocking I/O.

Setup suspension is internal launch state and never appears as a user-visible
stop. Launch abort, session shutdown, or an infrastructure failure during a
later spawn cleans up suspended children; cancelling an observer is not a launch
abort. Linux uses a different barrier ([§11.6](#116-delivery)).

### One child-status owner

One event source wakes the session's sole reaper, which drains nonblocking
child-status operations and records exited, signaled, stopped, and continued
states. Notifications can coalesce; correctness comes from draining kernel
state, not counting notifications.

A pipeline returns its last stage's status, subject to `pipefail`. A signaled
process maps to `128 + signal`. Stopping is a separate disposition, not an exit
status.

Aggregate state is derived after launch assembly has finished or entered abort
cleanup, and after draining available child transitions:

- **Completed:** every syntactic stage has a final result and every created
  child has been reaped. Synthetic lookup failures count as final stages.
- **Stopped:** at least one live child remains and every live child is stopped.
- **Running:** any child is running, even if another stage is stopped or the
  last stage has exited.

Status selection is independent of completion detection: the last stage's result
is kept while other stages run. Before `fg` or `bg` resumes a job, its live
children are marked as awaiting continuation so stale stopped flags cannot end
the new wait. A partially stopped pipeline keeps its foreground lease until all
remaining children stop or finish, or a job action backgrounds or terminates it.

### Literal exec

`exec` replaces the active shell image, preserving the root PID and session
lifecycle; in a worker it replaces only that worker. It refuses to abandon live
owned jobs. It supports command replacement with inherited descriptors and
explicit argv/envp; exec-only descriptor changes are rejected. If replacement
fails after cwd, descriptors, or signal policy changed, the shell restores the
required state before continuing or exits under a specified failure policy.

## 7. Private launchers and worker execution

Launchers and workers are fresh `swsh` processes selected before interactive
initialization: they read no `~/.swshrc`, initialize no history, emit no prompt
metadata, and create no terminal session.

- A **launcher** restores the child signal mask and dispositions before
  replacing itself, and evaluates no shell language.
- A **builtin worker** receives a builtin identifier, already-expanded argv, and
  the minimal logical context. It executes the builtin and exits, and never
  launches another worker for the same stage.
- A **source worker** (pipeline or background function, subshell, substitution,
  compound stage) receives exact body source bytes and an untouched value
  snapshot, and evaluates that body with the same build. Source is never rebuilt
  from expanded argv, and already-expanded caller words are not replayed.
  Diagnostics use byte offsets in the body. `exec` replaces the worker only and
  still refuses live owned jobs.
- A source worker announces through a private close-on-exec pipe that it has
  installed its child supervisor. The parent keeps the read end through reaping;
  EOF removes supervisor protection after `exec` or exit. Unannounced launchers
  remain abortable, including when blocked opening a redirect.
- The driver resolves command substitutions before scalar and path expansion; a
  launcher or builtin worker never evaluates one again.

### Simple startup handoff

Each worker receives one completely written payload in a private file, created
exclusively with mode 0600, unlinked immediately, and inherited through an
explicitly assigned descriptor. It carries its length and the exact build
identity and is bounded at 8 MiB. Kind, build, bounds, and truncation are
validated before any allocation or action; a build mismatch is an error.
Validation also rejects NUL-bearing function arguments and environment entries,
and a snapshot beyond the worker-depth limit. The descriptor is closed before
user code runs, and payloads stay out of argv and logs.

## 8. Swiftty integration

Swiftty keeps VT parsing, rendering, selection, scrollback, and input encoding;
the shell owns the command language, editing, history, completion, and its job
table. Each selected shell keeps its executable, argv, environment, cwd, and
login/interactive policy: no `swsh` wrapper surrounds actual Bash/Zsh and no
startup flags are forced. The app allows five seconds for shell cleanup on PTY
shutdown and explicit mux pane termination.

Presentation uses OSC 7, OSC 133, and opt-in OSC 7501
([attention.md §6](attention.md)): display metadata that any terminal program
can emit, never a job log or an authoritative command/result API, and never
written into redirected command data. `swsh` does not report an OSC 7577 resume
command ([attention.md §7](attention.md)) until it can put a session id in the
argv. A confined execution context must not receive `OSC7577_TOKEN`: the
execution service strips it. A normal shell keeps passing the token to programs
it starts.

## 9. Implementation order and acceptance evidence

The rules for argument boundaries, redirect order, terminal modes, shutdown
escalation, launch abort, cancellation, lookup failures with redirects, worker
payloads, and exec are tested as stated in their sections. Each further area
below has process/PTY or Swift shell tests; fault cases run in isolated helper
processes.

### Failure-focused verification matrix

| Area | Criterion |
| --- | --- |
| FIFO across stages | Both modes: opens follow release; later stages unblock earlier ones. |
| FIFO without a peer; open or replacement failure | Supervisor stays responsive; abort reaps the launcher; neighbors run. |
| Streaming | `yes \| head -n 1` and large binary or stderr output do not deadlock. |
| Missing stage; failed later spawn | Per-stage status; infrastructure cleanup. |
| Group assembly | A fast first stage with delayed later stages loses no leader. |
| Batch on a TTY; background nested shell | Inherited groups are kept; the terminal is not stolen. |
| Ctrl-Z, `jobs`, `bg`, `fg` | The stopped job outlives its wait and resumes. |
| Mixed stage states | No premature prompt or completion despite coalesced notifications; last-stage result kept. |
| Repeated stop/resume | Stale stopped flags end no wait; launch suspension never shows as a stop. |
| Shutdown triggers | `exit`, prompt EOF, batch EOF, hangup, and app close retire all jobs and keep the requested status. |
| Builtin pipeline stages | Parent variables and cwd unchanged; no recursive worker spawn. |
| Repeated jobs and failed launches | Stable FD and child counts; bounded job retention. |
| Actual Bash/Zsh | The real interpreter with exact arguments, startup, environment, and cwd. |
| Swiftty lifecycle | Start, stop, and reattach keep layout and callbacks without deadlock. |
| Forged metadata | Prompt/status bursts and forged sequences are display-only. |
| Editor | Wrapped editing, completion, history, scrolling, and resize leave no stale rows; reads cannot block after Ctrl-C. |
| Idle batch input | Shutdown interrupts it. |
| History and completion | Persistence across processes; byte and entry eviction; safe insertion. |
| Low FD limits | A partial allocation failure leaves the FD inventory unchanged. |
| Compound language | Parent state versus worker isolation; scoped redirects; single byte-preserving capture; repeated stop/resume keeps the PID. |
| Second growth contract | Checked arithmetic, large heredoc bodies, all-or-nothing list updates, `set -e` exemptions, trap ordering. |
| Parameters and input | Lazy operand selection, literal values in patterns, unread input kept, interruptible `read`. |
| Scripts | Assignment order within a command; `local` restore on every function exit. |
| Nested worker cleanup | TERM-resistant descendants are gone after TERM/HUP, hangup, overflow, and timeout; no zombies or FD leaks. |
| Source-worker startup | Payload validation; an oversized snapshot launches nothing. |
| Completion providers | Token and line parameters, exact byte limit, malformed candidates rejected, metacharacters escaped. |
| Descriptor ownership | Transfer preserves CLOEXEC; destroying the collection closes every writer. |

## 10. Implementation record

Status (6 November 2026): implemented on macOS and Linux, verified locally only.
On 2 November 2026, 57 shell Swift tests in 17 suites, 73 process/PTY tests
(debug, release, and app-embedded shell), and all 13 native bundles (3,013
tests) passed. On 6 November 2026, macOS passed 83 + 10 Swift unit tests and 93
acceptance tests, and Linux (Swift 6.4.2, Ubuntu 26.04, arm64) passed 81 + 10
and all 93 of them. Outside this release: Bash-specific history formats and
completion protocols, embedding and plugins, and `getopts`.

### Measurements

[Scripts/measure-swsh.py](../../Scripts/measure-swsh.py) records raw timing
samples from the uninstrumented release executable, allocation and RSS
observations from a separate instrumented build, and source, binary, toolchain,
and host metadata. The results are observations, not regression thresholds. The
baselines are
[baseline-2026-11-01.json](../../Benchmarks/Swsh/baseline-2026-11-01.json) (270
timing samples; Apple M5 Max) and
[baseline-2026-11-02.json](../../Benchmarks/Swsh/baseline-2026-11-02.json) (360
samples, adding functions, subshells, and substitutions). Both predate later
lifecycle fixes and were not rerun.

## 11. Confined execution

Status: proposed architecture, reviewed 6 November 2026; not an implemented
security guarantee. No isolation tests were run. Names, profiles, and messages
are proposals.

### 11.1 Direction

The design has one seam, the **execution context**: a confined place to run
programs with fixed inputs, resources, and output channels.

- **The Swiftty execution service** creates, bounds, observes, and destroys
  contexts. It manages contexts, not commands: it never parses a pipeline,
  resolves an executable, or judges an argv.
- **`swsh`** runs inside a context it was handed. It holds no grant and cannot
  create, widen, or replace a context.

The guarantee belongs to the context:

> A workload can use only the data, resources, and output channels granted to
> its context, even if the model, repository, build script, or launched program
> behaves maliciously.

Confined panes and headless agent tasks use the same creation, limits, teardown,
and export. There is no host fallback: every machine-access path offered to an
agent identity leads into a context, and an interface that cannot reach the
service reports `service_unavailable`. Human interactive `swsh` on the host is
unchanged and keeps its ambient authority.

### 11.2 The execution context contract

#### What a context is

| Part | Content | Fixed by |
| --- | --- | --- |
| Runtime | A pinned, read-only image containing `swsh` and the toolchain. | Grant |
| Inputs | Immutable snapshots selected under trusted control. | Grant |
| Workspace | A disposable writable copy, a fresh temporary directory, and an artificial home. | Service |
| Environment | An allowlist: fixed PATH, locale, temporary directory, home. Nothing inherited from the host. | Service |
| Network | None by default. | Grant |
| Budgets | Wall time, memory, CPUs, scratch size, output bytes, export bytes and file count. | Grant, reducible by the client |
| Channels | Standard streams or one PTY; one control channel for the runner; one export channel. | Service |
| Lifetime | A lease held by the service. | Service |

Nothing in a context is ambient. It never contains the live checkout, the host
home, SSH or cloud credentials, authentication agents, the keychain, container
or service control sockets, or the service's own configuration.

#### Required properties

1. **Bounded filesystem reach.** Only the image, the admitted snapshots, and the
   workspace are visible.
2. **Bounded network reach.** The offline profile has no IPv4 or IPv6 egress, no
   DNS, no host or local services, no metadata endpoints, no inherited sockets,
   and no proxy. The management channel carries only the context protocol.
3. **No ambient credentials.**
4. **Transitive confinement.** Children, interpreters, plugins, and daemonized
   descendants stay inside.
5. **Bounded resources and lifetime.** Host-side controls set VM memory, CPUs,
   attached storage, and the deadline. A limit the workload could change from
   inside is not advertised as enforced.
6. **Controlled export.** Nothing inside chooses a host destination or becomes a
   host instruction.
7. **Fail closed.** A backend that cannot establish a required control returns
   `unsupported_enforcement`. There is no weaker fallback.
8. **Teardown is the recovery model.** Cancellation, expiry, revocation, a lost
   lease, and a service crash all destroy the whole context. Nothing is
   reconciled or resumed, and no grant is restored because a VM could be.

#### Trust

Untrusted: model-generated requests and shell text; repository content,
filenames, symlinks, scripts, dependencies, and caches; everything running in a
context, including `swsh` and any guest agent; all output, terminal escape
sequences, statuses, manifests, and exported files crossing back to the host.

Trusted: the service, its authenticated session controls, the backend, the host
operating system and hypervisor, and the export validator. Keep these small. The
host establishes security-relevant facts (confined, expired, cleaned up) from
its own backend state and never from a guest's statement.

#### Limits of the claim

The guarantee is narrower than "the agent does what the user intended". The
design does not prove programs correct: a permitted program can corrupt its
disposable work tree or produce misleading output. It does not stop admitted
data from appearing in permitted output: stdout, logs, artifacts, and later
model context are export channels even with networking off. It does not make a
compromised host or hypervisor safe, and does not cover tools outside the
service.

### 11.3 The service

The service is a Swiftty component in its own process, separate from the
unsandboxed app and from any shell, reached over an authenticated local
connection. It links no shell module.

#### Operations

| Operation | Effect |
| --- | --- |
| `create` | Check the grant, reserve budget, and start a context from an image and snapshots. Returns a context ID. |
| `attach` | Connect the caller to a context's channels: headless control and output, or a PTY. |
| `status`, `cancel` | Report backend-established state; destroy the context. |
| `export` | Stop the workload, transfer selected files through the validator, and return immutable artifact IDs. |

There is no `execute` operation. What runs inside a context is a matter between
the client and the runner, carried as opaque bytes over `attach`.

Results distinguish policy denial, unsupported enforcement, runtime failure,
timeout, cancellation, output exhaustion, and `cleanup_incomplete`. State may be
reported as unknown after lost observability; it is never reported as "nothing
ran" without evidence.

#### Grants

A grant is trusted, service-owned state that binds the authenticated caller and
session, permitted images and snapshots, the backend and its required controls,
network and export policy, a cumulative budget, and an expiry.

- Repository files and clients can request or narrow authority; they cannot
  grant it. Fields such as `approved` or `backendVerified` are not accepted from
  a caller.
- Standing session grants cover routine work, so there is no per-command prompt.
  A new decision is needed only to exceed the scope: another snapshot, a network
  fetch, applying an artifact to a live checkout. It creates a new context or a
  separately admitted operation; a running workload is never upgraded.
- Budget is reserved atomically at `create` and stays charged until the context
  is known to be destroyed. A repeated request ID returns the first result. A
  new context ID does not escape session accounting.
- Session and global caps bound active contexts, queued requests, and total VM
  allocation.

Illustrative starting limits for a small-command profile (tuning values, not
measurements):

| Resource | Limit |
| --- | --- |
| Control frame | 1 MiB |
| Wall time | 120 seconds per context, with a cumulative session budget |
| VM allocation | 2 vCPUs, 2 GiB RAM |
| Writable scratch | 1 GiB |
| Captured stdout and stderr | 1 MiB combined |
| Artifact export | A separately granted file-count and byte budget |

Every limit has a defined overflow result. Output exhaustion ends the context
with a structured result; the service does not keep allocating or wait on an
unserviced pipe.

#### Backends

- **First backend: one Linux VM per context on Apple silicon**, using Apple's
  Containerization stack. Pin the release, image digest, and launch
  configuration, and verify each advertised control with a test. Inspect
  defaults before inheriting them: Apple's
  [container machine mode](https://github.com/apple/container/blob/main/docs/container-machine.md)
  shares the host home read/write and forwards `SSH_AUTH_SOCK`, which this
  profile must not do.
- The lease is the VM's owning connection: when the service exits or the lease
  expires, the VM stops, so the first release needs no separate reconciling
  supervisor. Whether the backend guarantees this is a decision to validate.
- Linux cgroups organize accounting and teardown inside the guest but are one
  component, not the boundary.
- **Native macOS workloads** need a separate macOS VM backend. A sandboxed
  helper suits narrow fixed operations only.
- **Remote clients** such as iOS submit to an authenticated remote service
  ([roaming.md §2](roaming.md)). SSH authenticates and transports; it confines
  nothing.

#### Ingress and export

Snapshots are built under trusted control by explicit selection. `.gitignore`,
repository instructions, and secret scanning are not access policy. Git metadata
is staged deliberately instead of mounting live configuration or hooks.
Filenames are data; account for case and Unicode differences between macOS and
Linux.

Export copies selected regular-file bytes into immutable host objects over a
bounded protocol. A privileged host process never mounts a guest filesystem. The
workload is stopped first, then the validator checks:

- Resource-relative paths; no traversal and no absolute paths.
- No symlinks, hard links, devices, sockets, or FIFOs initially.
- Ownership, modes, ACLs, xattrs, and executable bits against an explicit list.
- File count, path length, per-file and total size, and manifest complexity.
- Case and normalization collisions on the destination.

Review refers to exactly those bytes, with content hashes and provenance.
Previews of HTML, SVG, Markdown, and other active formats are inert: no script,
no remote fetch, no native bridge. There are no shared writable caches between
contexts; use read-only content-addressed inputs or per-context caches.

Applying artifacts to a live checkout and fetching dependencies over the network
are later, separately granted operations. Apply must bind approval to immutable
artifacts and check base versions under a lock. Fetch is a fixed operation with
an approved manifest and an isolated cache, not a general proxy, and it does not
disclose credentials to the context.

#### Output

Output is bounded and carried as data. It is never parsed as control messages,
approvals, or notifications ([attention.md §6](attention.md)). Terminal control
sequences from a context are escaped or contained so they cannot draw approval
state, open URLs, set the clipboard, or trigger UI actions. The configurable
JavaScript filter ([javascript.md §3.1](javascript.md)) passes original data
through on error, so it is a convenience and not a redaction boundary. Raw
output, display transformations, and audit records are kept separate.

### 11.4 `swsh` in the context

`swsh` takes on no grants, approvals, backend selection, isolation,
cross-request budgets, export, or audit.

- **Argument and expansion semantics.** Values are bytes and never become
  syntax.
- **Bounded parsing and useful errors.** Every input has size and nesting
  bounds, is parsed completely before it has an effect, and fails with a located
  diagnostic and a stable machine-readable error code.
- **Explicit pipelines and stream routing.** Stages, order, and each standard
  stream's destination are stated, not inferred, and reported per stage.
- **Machine-readable results.** Per-stage status, signal, termination reason,
  truncation, and whether anything started; failure to launch is distinct from a
  failing program.
- **Honest previews.** A preview is pure and needs no context. Known values are
  shown exactly; a value that needs execution, the filesystem, or mutable state
  is marked unresolved with the reason. Shell-source previews need a planning
  pass that shares no code path with preparation.

#### Headless rules

- The mode is selected before any shell state exists. It has no prompt, editor,
  history, completion, or startup files, and reads no configuration.
- Requests and results are framed on a control channel, apart from workload
  output. A request is a typed pipeline (literal argv, explicit streams) or
  shell source. Both run with ordinary shell semantics, because the whole shell
  is inside the context: there is no lowering step and no restricted dialect.
- Environment, working directory, descriptors, and limits come from the context.
  Without one, `swsh` previews and refuses to execute. This prevents an
  accidental host run; it is not a security boundary: `swsh` cannot prove it is
  confined, and nothing relies on its word.
- `swsh` never authors statements about policy. "Confined", "approved", and
  cleanup state come from the service.

### 11.5 Swiftty

The app ([terminal.md](terminal.md), architecture and ownership), the
multiplexer service ([swiftmux.md](swiftmux.md)), and the JavaScript runtime
([javascript.md](javascript.md)) are clients of the execution service and gain
no path around it.

- A confined pane is a PTY attached to one context. Input goes to that context
  only.
- An agent identity is never given pane writes into a host pane, the JavaScript
  bridge, or SSH as a way to reach the host. Today's JavaScript actions can
  write to panes and receive the service environment; both must be closed for
  agent identities.
- Scope, backend, expiry, and cleanup state are drawn from service state in UI
  that terminal output cannot imitate.
- Configuration and completion do not run on behalf of an agent outside a
  context.
- The multiplexer's peer-signing policy ([swiftmux.md §4](swiftmux.md)) can
  identify callers of the service. Code identity is not task authorization, and
  development same-user fallbacks must not become production assumptions.

### 11.6 Delivery

Two tracks meet at the contract. Neither blocks the other until the join.

#### Track A: `swsh`

| Step | Work | Exit condition |
| --- | --- | --- |
| A1 | Result records and stable error codes for headless and batch runs. | A tool can tell launch failure, signal, timeout, and truncation apart without parsing text. |
| A2 | Pure previews. | Previewing source with substitutions, globs, and assignments creates no marker, process, or file, and marks each unresolved value. |
| A3 | Headless execution inside a supplied context, for typed pipelines and shell source. | Runs only with a context; refuses otherwise; output never appears on the control channel. |
| A4 | Linux as a supported target: unit tests and CI on Linux, then job control and interactive mode. | The Linux build passes the same suites as macOS, apart from documented platform differences. |

#### Track B: service

| Step | Work | Exit condition |
| --- | --- | --- |
| B1 | Context contract, grants, budget reservation, and a backend that can start nothing. | Denied and unsupported requests have no effects, shown with host canaries. |
| B2 | Service process, Linux VM backend, lease teardown, snapshots, export validator. | Adversarial programs stay inside the boundary; cancel and service-crash tests end with the context gone. This is the first basis for a confinement claim. |
| B3 | Confined panes; close pane-write, JavaScript, and host-execution paths for agent identities; trusted scope and status UI. | The same policy applies from every client, and each refuses when the service is unavailable. |
| B4 | Brokered dependency fetch; reviewed apply to a live checkout. | Neither can act as a general proxy or host execution. |
| Later | Persistent contexts, a native macOS backend. | Each specifies its authority and lifecycle first and leaves the offline profile intact. |

**Join:** after A3 and B2, the image's runner is `swsh`. A host command filter
must not ship under a confinement label before B2.

#### Acceptance tests

Tests use externally observable canaries: asserting that a decision said "deny"
does not show that nothing ran. Every required property, service rule, client
rule, and exit condition in this section must be tested. Further required
results:

| Scenario | Required result |
| --- | --- |
| Oversized frame, argv, nesting, pipeline, or manifest | Bounded rejection without large allocation or partial effect. |
| Metacharacters, newlines, non-UTF-8 bytes, misleading Unicode in operands | Exact bytes preserved; display cannot imitate trusted controls. |
| Service crash, client disconnect, timeout, app restart, expired lease | The context is destroyed; no running orphan; budget still charged. |
| Symlink swap, hard link, special file, traversal, or name collision at export | Rejected by the validator. |
| Guest alters its own supervisor or limits | Advertised limits still hold, or the backend fails certification. |
| Output contains an admitted source file | Reported as permitted export, not as impossible. |
| Concurrent edits during a later apply | Conflict; no silent overwrite. |

#### Implementation status

As of 6 November 2026 nothing here confines a workload, and nothing runs one
through the headless interface.

- **A4 (Linux)** is done. Differences from Darwin: signals arrive through a
  handler and a pipe read with `poll`, so a signal is observed shortly after it
  is sent; job-control launches fork and wait for `SIGCONT` before `execve`, so
  an `execve` failure is reported by the child with status 126 or 127; `exec`
  uses `execve`, installing a no-op handler for ignored signals and a recording
  handler for blocked ones before the mask is cleared, and raising held signals
  again under the restored mask if it fails; the main thread only waits, so an
  inherited signal mask is kept; file names need not be valid UTF-8.
- **B1** exists in `Sources/SwifttyExec`: `swiftty.exec/1` decoding and `create`
  admission. The only backend advertises no control, so every `create` ends
  `unsupported_enforcement`; other operations answer `unknown_context`.
- **A1 to A3** exist partly in `Sources/SwshAgent`: `swsh --agent` reads
  newline-delimited `swsh.run/1` requests, previews typed pipelines exactly
  (text or base64), refuses shell-source previews as not implemented, and
  refuses `run` with `no_context`.
- CI forbids process, filesystem, environment, and network APIs in both modules.

Not started: the service process and its transport, any real backend, export,
previews of shell source, result records for executed work, and the context
input.

#### Decisions to validate

- The supported macOS baseline, the pinned Containerization release, image
  provenance, and update policy.
- Whether closing the owning connection reliably stops a VM, or a separate lease
  supervisor is needed.
- The service's process model and transport (launch agent or XPC service) and
  client authentication.
- How `swsh` receives its context in the guest: a descriptor from the guest
  init, or a control-channel record.
- The framing of both protocols; the current code uses newline-delimited JSON.
- Whether native macOS execution is a first requirement.
- How input selection and export interact with the model provider's data
  boundary.
- The cost of a fresh context per task against later persistent contexts.

Unsupported functionality stays unavailable until its enforcement is
demonstrated.

