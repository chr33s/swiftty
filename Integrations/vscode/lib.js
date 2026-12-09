// Pure helpers for the extension (docs/specs/swiftmux.md §14.7); no VS Code
// API here, so `node --test` covers them.
"use strict";

const crypto = require("node:crypto");

/** A new per-terminal key: `swmux open --key` resumes exactly this one. */
function newKey() {
  return crypto.randomBytes(16).toString("hex");
}

/** The workspace name a key's terminal creates (`open -s`). */
function workspaceName(key) {
  return `vscode-${key.slice(0, 8)}`;
}

/** Arguments that open (or resume) the workspace for `key`. */
function openArgs(key) {
  return ["open", "--key", key, "-s", workspaceName(key)];
}

/** The key a terminal was opened with, from its creation arguments. */
function keyFromArgs(args) {
  if (!Array.isArray(args)) return undefined;
  const i = args.indexOf("--key");
  if (args[0] !== "open" || i < 0 || i + 1 >= args.length) return undefined;
  const key = args[i + 1];
  return /^[0-9a-f]{32}$/.test(key) ? key : undefined;
}

/** Keys to reopen: remembered ones no open terminal shows. */
function keysToRestore(remembered, openKeys) {
  const open = new Set(openKeys);
  return remembered.filter((key) => !open.has(key));
}

/**
 * A closed terminal's workspace ends only when the person closed it; a
 * shutdown (quitting or reloading VS Code) keeps it for next time.
 * `reason` is VS Code's `TerminalExitReason` value.
 */
const ExitReason = { Unknown: 0, Shutdown: 1, Process: 2, User: 3, Extension: 4 };

function closeAction(reason, endOnClose) {
  if (reason === ExitReason.Shutdown) return "keep";
  if (reason === ExitReason.Process) return "forget"; // `exit` ended it
  if (reason === ExitReason.User && endOnClose) return "end";
  return "forget";
}

/** `swmux list --json` rows as tree items' text. */
function describeWorkspace(row) {
  const name = row.name || row.id.slice(0, 8);
  const parts = [];
  if (row.origin) {
    const project = row.origin.project.split("/").filter(Boolean).pop() || "/";
    parts.push(`${row.origin.host} · ${project}`);
  }
  if (row.attached) parts.push("attached");
  if (row.observers) parts.push(`${row.observers} viewing`);
  if (row.state !== "available") parts.push(row.state);
  return { label: name, description: parts.join(" — ") };
}

/** Inbox items not yet announced; `seen` is updated. */
function newInboxItems(items, seen) {
  const fresh = items.filter((item) => !seen.has(item.occurrence));
  for (const item of items) seen.add(item.occurrence);
  return fresh;
}

module.exports = {
  ExitReason,
  closeAction,
  describeWorkspace,
  keyFromArgs,
  keysToRestore,
  newInboxItems,
  newKey,
  openArgs,
  workspaceName,
};
