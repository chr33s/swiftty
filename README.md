# swiftty

A terminal written in Swift 6.4: a terminal core with a Metal renderer,
frontends for macOS (AppKit) and iOS/iPadOS (UIKit, also built for visionOS
and tvOS), and the services around it.

- **SwiftMux**: a persistent session service. Every app window is a workspace
  of tabs and panes whose shells survive app and gateway updates and restarts;
  `swmux` attaches from the terminal.
- **Roaming SSH**: iPhone, iPad, Vision Pro, Apple TV and Mac clients, and the
  mosh-style `swroam`, follow a shell on your Mac across network changes over
  QUIC, drawing the Mac's authoritative screen.
- **swsh**: a native shell.
- **Kitty graphics**, an **attention inbox** fed by OSC 7501 program status,
  and **JavaScript automation** through `config.js`.

[Shell](https://github.com/chr33s/shell) embeds the core through its
libghostty API.

## Quick start

Requires Xcode 27 and the tools pinned in `mise.toml`.

```sh
mise install
mise run build      # debug build; `mise run release` for release
mise run test       # unit suite and real PTY sessions
mise run dev        # debug app against a private, signed SwiftMux
mise run install    # package, install to /Applications, install the helpers
mise run lint       # formatting and documentation comments
```

Terminal sessions come from the SwiftMux gateway, which admits only clients
signed by its own team, so running the app needs a Developer ID identity;
see [docs/development.md](docs/development.md). `mise tasks ls` lists every
task.

## Documentation

| | |
| --- | --- |
| [Development](docs/development.md) | Build, test, harnesses, releases |
| [Architecture](docs/architecture.md) | Components, targets, embedding API |
| [Configuration](docs/configuration.md) | config.jsonc, key bindings, themes, shaders, `config.js` |
| [SwiftMux](docs/swiftmux.md) | Install, `swmux`, attention inbox and deep links |
| [Roaming SSH](docs/roaming.md) | Host setup, `swroam`, pairing, SSH keys |
| [swsh](docs/shell.md) | The native shell |
| [Kitty graphics](docs/graphics.md) | Status, settings, tmux |
| [Benchmarks](docs/benchmarks.md) | Measured results against Ghostty, verification status |
| [Specifications](docs/README.md#specifications) | Scope, protocols and acceptance requirements |

Open work is tracked in [todo.md](todo.md).
