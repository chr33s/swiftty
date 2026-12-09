"use strict";

// Loads the extension against a stand-in `vscode` module: activation
// registers the profile, view and commands, and a profile names `swmux open`.
const test = require("node:test");
const assert = require("node:assert/strict");
const Module = require("node:module");

test("activation registers the profile provider and commands", () => {
  const registered = { profiles: {}, commands: [], views: [] };
  const fake = {
    workspace: {
      getConfiguration: () => ({
        get: (k) =>
          ({
            swmuxPath: "/bin/false",
            endOnClose: true,
            restoreTerminals: false,
            inboxNotifications: false,
          })[k],
      }),
    },
    window: {
      terminals: [],
      registerTerminalProfileProvider: (id, p) => {
        registered.profiles[id] = p;
        return { dispose() {} };
      },
      onDidCloseTerminal: () => ({ dispose() {} }),
      registerTreeDataProvider: (id) => {
        registered.views.push(id);
        return { dispose() {} };
      },
      createTerminal: () => ({ show() {} }),
    },
    commands: {
      registerCommand: (id) => {
        registered.commands.push(id);
        return { dispose() {} };
      },
    },
    EventEmitter: class {
      constructor() {
        this.event = () => {};
      }
      fire() {}
    },
    TerminalProfile: class {
      constructor(options) {
        this.options = options;
      }
    },
    ThemeIcon: class {},
    TreeItem: class {},
  };
  const load = Module._load;
  Module._load = (request, ...rest) =>
    request === "vscode" ? fake : load(request, ...rest);
  try {
    const ext = require("../extension");
    const store = new Map();
    const context = {
      subscriptions: [],
      workspaceState: {
        get: (k, d) => (store.has(k) ? store.get(k) : d),
        update: (k, v) => store.set(k, v),
      },
    };
    ext.activate(context);
    const profile = registered.profiles["swiftty.swiftmux"].provideTerminalProfile();
    assert.equal(profile.options.shellPath, "/bin/false");
    assert.equal(profile.options.shellArgs[0], "open");
    assert.equal(store.get("swiftty.keys").length, 1);
    assert.deepEqual(registered.views, ["swiftty.workspaces"]);
    assert.ok(registered.commands.includes("swiftty.attach"));
    for (const d of context.subscriptions) d.dispose && d.dispose();
  } finally {
    Module._load = load;
  }
});
