# Swiftty SwiftMux for VS Code

VS Code terminals that are SwiftMux workspaces
([docs/specs/swiftmux.md §14](../../docs/specs/swiftmux.md)): their shells
survive VS Code quitting, and the Swiftty app on the Mac, iPhone, iPad and
Vision Pro shows them.

- **Terminal profile "Swiftty"** runs the signed `swmux open --key KEY`. Each
  terminal keeps its key in the window's workspace state, so a restored
  terminal resumes exactly its own workspace.
- **Closing** a terminal ends its workspace (`swiftty.endOnClose`); quitting
  or reloading VS Code keeps it.
- **SwiftMux Workspaces** (Explorer) lists every workspace, including ones
  started in Swiftty or on another device, and opens any of them in a
  terminal.
- **Attention inbox** items appear as notifications
  (`swiftty.inboxNotifications`).

The extension never speaks the SwiftMux protocol itself: the gateway admits
only clients signed by its own team, so it runs the `swmux` inside the
installed app (`swiftty.swmuxPath`).

## Install

```sh
cd Integrations/vscode
npm test                                   # helper tests (node --test)
ln -s "$PWD" ~/.vscode/extensions/chr33s.swiftty-swiftmux-0.1.0
```

Then pick **Swiftty** as the default terminal profile
(`terminal.integrated.defaultProfile.osx`). `npx @vscode/vsce package` builds
a `.vsix` instead.

## End-to-end in VS Code

`npm run e2e` downloads VS Code into `.vscode-test` (not installed) and runs
`test/e2e/suite.js` inside it: a Swiftty terminal gets VS Code shell
integration (a command's line, output and exit status read through the API),
lists its origin, survives the terminal, and resumes the same shell by key.
Set `SWIFTTY_E2E_SWMUX` to a signed `swmux` (wrapped with
`--gateway-service` for a test gateway) and `SWIFTTY_E2E_RESULT` to a file
for the log.
