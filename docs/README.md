# Documentation

## Guides

| Page | Covers |
| --- | --- |
| [development.md](development.md) | Build, test, development builds, device and fixture harnesses, releases, generated Unicode data |
| [architecture.md](architecture.md) | Components, roaming targets, embedding API, storage contracts |
| [configuration.md](configuration.md) | config.jsonc, shells, themes, key bindings, workspace actions, shaders, `config.js` |
| [swiftmux.md](swiftmux.md) | Installing and using the session service, `swmux`, attention inbox and deep links |
| [roaming.md](roaming.md) | Host setup, `swroam`, pairing a device, SSH keys and iCloud sync |
| [shell.md](shell.md) | `swsh` usage |
| [graphics.md](graphics.md) | Kitty graphics status, settings, tmux |
| [benchmarks.md](benchmarks.md) | Measured results and verification status |

## Specifications

Section numbers and requirement IDs in these files are cited from code
comments (`docs/specs/roaming.md §7.5`, `KG28`); keep them stable when
editing.

| Spec | Covers |
| --- | --- |
| [specs/terminal.md](specs/terminal.md) | Terminal core: scope, architecture, memory and parsing, scrollback storage, rendering, frontends, configuration, performance |
| [specs/graphics.md](specs/graphics.md) | Kitty graphics protocol across the engine, SwiftMux and roaming |
| [specs/swiftmux.md](specs/swiftmux.md) | The multiplexer: workspace model, frames and messages, `swmux`, the native workspace |
| [specs/durability.md](specs/durability.md) | Guardian, gateway and workers; update durability, planned worker replacement, saved layouts |
| [specs/roaming.md](specs/roaming.md) | Roaming SSH clients, RST/1, SFTP, Swiftty integration, Connect to Mac pairing |
| [specs/ssh-identity.md](specs/ssh-identity.md) | SSH identities, Keychain storage, CloudKit sync, authentication methods |
| [specs/attention.md](specs/attention.md) | Unified service and leases, attention inbox, deep links, OSC 7501 program status, OSC 7577 program resume |
| [specs/shell.md](specs/shell.md) | `swsh`: language, runtime, job control, confined execution |
| [specs/javascript.md](specs/javascript.md) | `config.js` runtime, API and lifecycle events |
| [specs/apple.md](specs/apple.md) | Apple platform requirements A01–A10, the iPhone and iPad terminal keyboard, updates from GitHub Releases |

Open work is tracked in [todo.md](../todo.md).
