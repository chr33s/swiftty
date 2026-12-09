"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const lib = require("../lib");

test("keys round-trip through open arguments", () => {
  const key = lib.newKey();
  assert.match(key, /^[0-9a-f]{32}$/);
  const args = lib.openArgs(key);
  assert.deepEqual(args.slice(0, 3), ["open", "--key", key]);
  assert.equal(lib.keyFromArgs(args), key);
  assert.equal(lib.keyFromArgs(["attach", "-t", "x"]), undefined);
  assert.equal(lib.keyFromArgs(["open", "--key", "not hex"]), undefined);
  assert.equal(lib.keyFromArgs(undefined), undefined);
  assert.equal(lib.workspaceName(key), `vscode-${key.slice(0, 8)}`);
});

test("only terminals VS Code did not revive are restored", () => {
  assert.deepEqual(lib.keysToRestore(["a", "b", "c"], ["b"]), ["a", "c"]);
  assert.deepEqual(lib.keysToRestore([], ["b"]), []);
});

test("closing ends only what the person closed", () => {
  const R = lib.ExitReason;
  assert.equal(lib.closeAction(R.User, true), "end");
  assert.equal(lib.closeAction(R.User, false), "forget");
  assert.equal(lib.closeAction(R.Shutdown, true), "keep");
  assert.equal(lib.closeAction(R.Process, true), "forget");
  assert.equal(lib.closeAction(undefined, true), "forget");
});

test("workspaces describe their origin and state", () => {
  const text = lib.describeWorkspace({
    id: "0123456789abcdef",
    name: "vscode-01234567",
    state: "available",
    attached: true,
    observers: 1,
    origin: { host: "vscode", project: "/Users/me/swiftty" },
  });
  assert.equal(text.label, "vscode-01234567");
  assert.equal(text.description, "vscode · swiftty — attached — 1 viewing");
  assert.equal(
    lib.describeWorkspace({ id: "abcdef0123", state: "unavailable" }).description,
    "unavailable"
  );
});

test("inbox items are announced once", () => {
  const seen = new Set();
  const a = { occurrence: "1", category: "request", text: "a" };
  const b = { occurrence: "2", category: "result", text: "b" };
  assert.deepEqual(lib.newInboxItems([a], seen), [a]);
  assert.deepEqual(lib.newInboxItems([a, b], seen), [b]);
  assert.deepEqual(lib.newInboxItems([a, b], seen), []);
});
