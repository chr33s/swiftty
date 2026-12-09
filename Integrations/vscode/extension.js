// Swiftty SwiftMux for VS Code (docs/specs/swiftmux.md §14.7). The extension
// never speaks SMX: it runs the signed `swmux` from the installed app, which
// the SwiftMux gateway authenticates.
"use strict";

const vscode = require("vscode");
const { execFile } = require("node:child_process");
const lib = require("./lib");

const KEYS = "swiftty.keys";

function config() {
  return vscode.workspace.getConfiguration("swiftty");
}

function swmux() {
  return config().get("swmuxPath");
}

function run(args) {
  return new Promise((resolve, reject) => {
    execFile(swmux(), args, { timeout: 15000 }, (error, stdout) => {
      if (error) reject(error);
      else resolve(stdout);
    });
  });
}

async function runJSON(args) {
  return JSON.parse(await run([...args, "--json"]));
}

class Workspaces {
  constructor() {
    this.changed = new vscode.EventEmitter();
    this.onDidChangeTreeData = this.changed.event;
  }

  refresh() {
    this.changed.fire();
  }

  getTreeItem(row) {
    const text = lib.describeWorkspace(row);
    const item = new vscode.TreeItem(text.label);
    item.description = text.description;
    item.contextValue = "workspace";
    item.tooltip = row.origin ? row.origin.project : row.id;
    item.command = { command: "swiftty.attach", title: "Open", arguments: [row] };
    return item;
  }

  async getChildren() {
    try {
      return await runJSON(["list"]);
    } catch (error) {
      return [];
    }
  }
}

function activate(context) {
  const state = context.workspaceState;
  const remembered = () => state.get(KEYS, []);
  const remember = (keys) => state.update(KEYS, keys);

  const profile = (key) =>
    new vscode.TerminalProfile({
      name: "Swiftty",
      shellPath: swmux(),
      shellArgs: lib.openArgs(key),
      iconPath: new vscode.ThemeIcon("terminal"),
    });

  context.subscriptions.push(
    vscode.window.registerTerminalProfileProvider("swiftty.swiftmux", {
      provideTerminalProfile() {
        const key = lib.newKey();
        remember([...remembered(), key]);
        return profile(key);
      },
    })
  );

  const keyOf = (terminal) =>
    lib.keyFromArgs(terminal.creationOptions && terminal.creationOptions.shellArgs);

  context.subscriptions.push(
    vscode.window.onDidCloseTerminal((terminal) => {
      const key = keyOf(terminal);
      if (!key) return;
      const reason = terminal.exitStatus ? terminal.exitStatus.reason : undefined;
      const action = lib.closeAction(reason, config().get("endOnClose"));
      if (action === "keep") return;
      remember(remembered().filter((k) => k !== key));
      if (action === "end") {
        run(["end", "-t", lib.workspaceName(key)]).catch(() => {});
      }
      workspaces.refresh();
    })
  );

  // Terminals VS Code did not revive itself reattach to their workspaces.
  if (config().get("restoreTerminals")) {
    setTimeout(() => {
      const open = vscode.window.terminals.map(keyOf).filter(Boolean);
      for (const key of lib.keysToRestore(remembered(), open)) {
        vscode.window.createTerminal(profile(key).options);
      }
    }, 1500);
  }

  const workspaces = new Workspaces();
  context.subscriptions.push(
    vscode.window.registerTreeDataProvider("swiftty.workspaces", workspaces),
    vscode.commands.registerCommand("swiftty.refresh", () => workspaces.refresh()),
    vscode.commands.registerCommand("swiftty.attach", (row) => {
      const terminal = vscode.window.createTerminal({
        name: row.name || "Swiftty",
        shellPath: swmux(),
        shellArgs: ["attach", "-t", row.id],
      });
      terminal.show();
    }),
    vscode.commands.registerCommand("swiftty.end", async (row) => {
      const choice = await vscode.window.showWarningMessage(
        `End workspace ${row.name || row.id}? Its programs stop.`,
        { modal: true },
        "End Workspace"
      );
      if (choice !== "End Workspace") return;
      await run(["end", "-t", row.id]).catch((error) =>
        vscode.window.showErrorMessage(`Swiftty: ${error.message}`)
      );
      workspaces.refresh();
    })
  );

  // The attention inbox as notifications.
  const seen = new Set();
  let first = true;
  const poll = async () => {
    if (!config().get("inboxNotifications")) return;
    let items;
    try {
      items = await runJSON(["inbox"]);
    } catch {
      return;
    }
    const fresh = lib.newInboxItems(items, seen);
    // Items already waiting at startup are not announced again.
    if (first) {
      first = false;
      return;
    }
    for (const item of fresh) {
      const open = item.workspace ? ["Open"] : [];
      vscode.window
        .showInformationMessage(`Swiftty: ${item.text || item.category}`, ...open)
        .then((choice) => {
          if (choice === "Open") {
            vscode.commands.executeCommand("swiftty.attach", {
              id: item.workspace,
              name: "Swiftty",
            });
          }
        });
    }
  };
  poll();
  const timer = setInterval(poll, 30000);
  context.subscriptions.push({ dispose: () => clearInterval(timer) });
  const refresh = setInterval(() => workspaces.refresh(), 15000);
  context.subscriptions.push({ dispose: () => clearInterval(refresh) });
}

function deactivate() {}

module.exports = { activate, deactivate };
