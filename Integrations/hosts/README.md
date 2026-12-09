# Guest host replays

The guest view's output (docs/specs/swiftmux.md §14.4) checked against the
terminal engines VS Code and Zed embed. `GuestClientTests` records each
test's bytes and the Swiftty host's resulting lines (scrollback, then
screen) when `SWIFTTY_GUEST_TRANSCRIPTS` names a directory; these replay
them and compare.

```sh
dir=$(mktemp -d)
SWIFTTY_GUEST_TRANSCRIPTS=$dir swift test --filter GuestClientTests
(cd Integrations/hosts/xterm && npm install && node replay.js "$dir")
(cd Integrations/hosts/alacritty && cargo run --release -- "$dir")
```

- `xterm/`: `@xterm/headless` 6.1.0-beta.337, the build VS Code ships. It
  also counts the OSC 633 and OSC 133 marks each transcript carried.
- `alacritty/`: `alacritty_terminal` 0.26.0, the engine behind Zed's
  terminal.
