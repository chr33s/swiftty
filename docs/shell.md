# swsh

`swsh` is the native shell. [specs/shell.md](specs/shell.md) defines the
language contract (§2: quoting, expansion, builtins, functions, subshells,
command substitution, programmable completion), the process and pipeline
runtime (§6), job control, session shutdown, the acceptance matrix and the
implementation record (§10). None of it aims at Bash compatibility.

```sh
swift build --product swsh
swift run swsh -c "name='two words'; /usr/bin/printf '<%s>\\n' \$name"
swift test --filter SwshTests
mise run test-shell   # process and PTY acceptance suite on a release build
mise run bench-shell --output /tmp/swsh-measurements.json
```

Recorded measurements are in [benchmarks.md](benchmarks.md#swsh).

## Usage details not spelled out in the spec

- Source may also arrive on nonterminal stdin. Inside double quotes a
  backslash escapes `$`, `"`, `\` or a newline and is otherwise literal;
  outside quotes backslash-newline continues a line, and unquoted `#` starts
  a comment at a word boundary. Ambiguous redirect targets are errors.
- `cd` uses a physical cwd and defaults to `HOME`; `pwd` takes no options.
  `export NAME` exports the current scalar (empty if unset), `export
  NAME=value` sets and exports it, and `unset` removes both value and export
  status. `exit` takes an optional 0–255 status. Assignment-only commands
  commit together. Redirect descriptor duplication accepts `-` to close.
- `exec` rejects prefix assignments, redirections and a missing program. A
  failed lookup or replacement returns 127/126 and later commands still run;
  interactive failure restores the editor on the next prompt.
- Standalone stateful builtins with redirects commit state only after setup
  succeeds. FIFO setup can be cancelled with Ctrl-C or session shutdown and is
  not a separately stoppable job.
- `fg` and `bg` take an optional job ID, with or without `%`, defaulting to the
  newest live job. `SWSH_TERMINAL_METADATA=0` disables OSC 7 and OSC 133.
- Interactive mode (terminal stdin or `-i`) reads `~/.swshrc` once. Ctrl-C
  cancels the edit, Ctrl-D at an empty prompt exits, Ctrl-U clears the line,
  Ctrl-W removes the last word, and up/down browse history. Bracketed paste
  inserts without submitting embedded newlines. History lives in the mode-0600
  JSON-lines `~/.swsh_history`, bounded to 1 MiB and 1,000 entries; a
  submission over 64 KiB is not persisted.
- For direct PTY hosts that create a session without assigning its controlling
  terminal, interactive `swsh` claims the attached slave only when it is the
  session leader and has no controlling terminal.
