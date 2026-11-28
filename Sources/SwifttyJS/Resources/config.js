/// <reference path="./swiftty.d.ts" />

// 0. Settings: uncomment to configure Swiftty here instead of config.jsonc
// (the same keys; config.jsonc is used while this is commented out).
// swiftty.configure({
//   font: { family: "Menlo", size: 13 },
//   window: { tabs: "top" },
// });

// 1. Data Plane: Redact sensitive tokens in stdout before grid parsing
swiftty.filter.onStdout((chunk) => {
  if (chunk.includes("token=") || chunk.includes("ghp_")) {
    return chunk.replace(/ghp_[A-Za-z0-9]+/g, "[REDACTED_GH_TOKEN]");
  }
});

// 2. Control Plane: Status bar integration
swiftty.ui.registerStatusItem("clock", {
  align: "right",
  refreshInterval: 1.0,
  render: () => {
    const time = new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
    return `🕒 ${time}`;
  }
});

// 3. Shell Lifecycle: Notify on long-running task completion
swiftty.events.onCommandFinished((cmd, code) => {
  if (code !== 0) {
    swiftty.ui.setBadge("⚠️");
    swiftty.ui.notify("Command Failed", `${cmd} exited with status ${code}`);
  } else {
    swiftty.ui.setBadge("");
  }
});

// 4. Hotkeys: a handler for a config.jsonc key binding, such as
//    "keybindings": [{ "trigger": "cmd+shift+e", "action": "js:split-below" }]
swiftty.events.registerKeybinding("split-below", () => {
  const pane = swiftty.action("split_down");
  pane.write("below\n");
});

// OSC 7501 status events are also available. For example:
// swiftty.events.onStatusChanged((change) => {
//   if (change.type === "report" && change.record.state === "blocked") {
//     swiftty.ui.notify(change.record.title || "Program needs attention",
//       change.record.message || "Waiting for input");
//   }
// });
