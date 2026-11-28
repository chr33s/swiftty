# Configuration

Swiftty reads JSONC configuration; [specs/terminal.md](specs/terminal.md)
(configuration) defines file discovery, diagnostics, the typed model and
saving. `schema.json` provides editor completion. One file configures the
app, its Remote Hosts window and `swmux`. `config.js` beside it can supply the
same settings instead, as JavaScript: `swiftty.configure({font: {size: 14}})`,
with config.jsonc as the fallback
([specs/javascript.md §2.3](specs/javascript.md)).

Settings (Cmd-,) edits the selected file; Edit Configuration File
(Opt-Cmd-,) opens it and Shift-Cmd-, reloads it. iOS, iPadOS, visionOS and
tvOS have no file: Settings › Terminal edits the same model, stored on the
device. Accessibility preferences adjust presentation without changing the
file ([specs/apple.md A05](specs/apple.md)).

## Shell

Select a shell for new sessions in **Settings › Shell** or set
`terminal.preferred_shell` to `system`, `bash`, `zsh`, `swsh`, or `custom`.
Omitting it preserves the existing command and `terminal.shell` behavior.
Profiles retain their settings when you change the selection:

```json
"terminal": {
  "preferred_shell": "swsh",
  "shell_profiles": {
    "bash": { "arguments": ["--login"] },
    "zsh": { "arguments": ["-l"] },
    "swsh": { "environment": { "EDITOR": "vim" } },
    "custom": {
      "executable": "/opt/homebrew/bin/fish",
      "arguments": ["--login"],
      "working_directory": "/tmp"
    }
  }
}
```

Arguments are passed literally. Set login or interactive flags explicitly;
the `system` profile retains the default login-shell policy. Profile environment
values override the frontend snapshot; SwiftMux still supplies terminal identity
variables. A selected profile applies to future workspaces, tabs, and splits;
running sessions keep their launch settings. The app bundle includes and signs
`swsh` alongside its other executables.

## Themes

Themes use JSONC too. Place a file such as `Night.jsonc` in
`~/.config/swiftty/themes` and set `"theme": "Night.jsonc"`, or give an
explicit path. Built-in themes are `Swiftty Dark` and `Swiftty Light`; omitting
`theme` follows the system appearance. On macOS these use native system text,
background, selection and ANSI colors, including the system selection accent.
Other platforms use an Apple-colored light/dark palette. The terminal defaults
to 95% opacity over native glass; Reduce Transparency makes it fully opaque.

## Renderer and terminal options

These are file-only (Settings keeps them when it saves):

```jsonc
{
  "font": {
    "family": "JetBrains Mono", "cell_width": 1.05,
    "family_bold": "JetBrains Mono ExtraBold", // and family_italic, family_bold_italic
    "style": "Medium", "style_italic": false,  // a face by name; false: the regular face
    "features": ["-calt", "ss01"], "variations": { "wght": 450 },
    "synthetic_bold": true,                    // and synthetic_italic, synthetic_bold_italic
  },
  "colors": {                                  // over the theme, with a theme file's keys
    "foreground": "#c0c0c0", "cursor": "#ff8800",
    "palette": { "1": "#ff5555", "4": "#5f87ff" },
  },
  "minimum_contrast": 4.5,                     // WCAG ratio, 1 (off) to 21
  "custom_shader": "~/shaders/crt.metal",      // Metal post-processing
  "cursor_opacity": 0.8, "cursor_click_to_move": true, "link_url": true,
  "terminal": {
    "working_directory": "~/src",              // or home, inherit
    "scrollback_limit_bytes": 10000000, "scrollback_compression": true,
    "rectangle_checksum_report": false,
  },
}
```

SwiftMux panes take their history limits from the service, so the
`terminal.scrollback_*` keys and `rectangle_checksum_report` affect the
direct-client terminals only. Image settings are in
[graphics.md](graphics.md#settings).

Custom shaders use Metal and define
`float4 postprocess(float2 position, texture2d<float> source, constant PostUniforms &u)`.
See [PostProcess.swift](../Sources/SwifttyCore/Renderer/PostProcess.swift) for uniforms.
`position` uses pixel coordinates; normalize it for a `coord::normalized` sampler.
Shaders accessing `u.time` animate continuously. Memory aliases and preprocessor
directives enable animation conservatively; other shaders draw on demand.
Relative shader paths resolve against the declaring configuration file.

## Roaming

`roaming` configures the gateway's remote-client listener
([roaming.md](roaming.md#host-setup)):

```jsonc
"roaming": {
  "bind_address": "0.0.0.0",
  "advertised_host": "192.168.1.8", // what devices connect to; an address avoids .local trouble
  "port": 51222,
}
```

## Key bindings

`keybindings` is the one way to bind keys. Actions include clipboard
operations, font sizing, selection, scrolling, prompt jumps, search,
clear/reset, `text:…`, `csi:…`, `esc:…`, `ignore`, `unbind`, the workspace
actions below and `js:NAME`, which runs the handler `config.js` registers with
`swiftty.events.registerKeybinding(NAME, callback)` in the pane the key was
pressed in (SwiftMux panes on the Mac; elsewhere the key passes on). Names and
parameters are defined in
[Keybindings.swift](../Sources/SwifttyCore/Config/Keybindings.swift).

### Workspace actions

Each workspace action has one name everywhere: a `keybindings` entry, the Mac
menu (which shows whatever the configuration binds), pane header buttons,
`swiftty.action(name)` in [JavaScript](specs/javascript.md), the swmux prefix
key and the roaming clients' layout menu. A split or new tab never carries a
launch from the frontend: the service starts the preferred shell
(`terminal.preferred_shell`, read from the settings file the app uses,
`--config` included) or, without one, a login shell in the split pane's
directory (a new tab repeats the workspace's configured command, never a
previously preferred shell), with the workspace's environment. The table is
[WorkspaceAction.swift](../Sources/SwiftMuxProtocol/WorkspaceAction.swift).

| Action | Default key | swmux prefix key | Roaming |
| --- | --- | --- | --- |
| `new_tab` | ⌘T | `c` | yes |
| `close_tab` | ⌃⌘W | `&` | yes |
| `next_tab` / `previous_tab` | ⇧⌘] / ⇧⌘[ | `n` / `p` | yes |
| `split_right` / `split_down` | ⌘D / ⇧⌘D | `%` / `"` | yes |
| `close_pane` | ⌥⌘W | `x` | yes |
| `zoom_pane` | ⇧⌘↩ | `z` | |
| `float_pane` / `dock_pane` | ⌃⌘F / — | `f` / `F` | |
| `focus_left` … `focus_down` | ⌥⌘arrows | arrows | |
| `resize_left` … `resize_down` | ⌃⌘arrows | Meta- or Ctrl-arrows | |

`close_tab` and `close_pane` end processes and ask first while one runs.
Unbinding a default (`"action": "unbind"`) also removes the menu shortcut. A
terminal surface whose host cannot perform an action (a roaming client for
`zoom_pane`, a bare terminal view) leaves its key to the terminal.

## JavaScript automation (macOS)

At launch, Swiftty provisions `~/.config/swiftty/config.js`, `jsconfig.json`
and `swiftty.d.ts`; open that directory in a JavaScript/TypeScript-aware editor
for completion and type checks. [specs/javascript.md](specs/javascript.md)
defines the runtime, the `swiftty` API (filters, panes, key-binding
handlers, UI, JSONC data), lifecycle events including OSC 7501 changes, and an
example (§5.4). Saving `config.js` reloads it in every workspace; a save that
fails to load leaves the running script in place and logs the error.
