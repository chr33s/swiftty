// Inside VS Code: a Swiftty terminal is a SwiftMux workspace with VS Code
// shell integration, survives its terminal, and resumes by key.
"use strict";

const vscode = require("vscode");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const { execFileSync } = require("node:child_process");
const lib = require("../../lib");

const swmux = process.env.SWIFTTY_E2E_SWMUX;
const log = [];
const note = (line) => {
  log.push(line);
  console.log(line);
  if (process.env.SWIFTTY_E2E_RESULT) {
    fs.appendFileSync(process.env.SWIFTTY_E2E_RESULT, line + "\n");
  }
};
process.on("unhandledRejection", (e) => note(`unhandled: ${e && e.stack}`));
process.on("uncaughtException", (e) => note(`uncaught: ${e && e.stack}`));

function listing() {
  return JSON.parse(execFileSync(swmux, ["list", "--json"], { encoding: "utf8" }));
}

function waitFor(what, predicate, timeout = 30000) {
  return new Promise((resolve, reject) => {
    const start = Date.now();
    const tick = async () => {
      try {
        const value = await predicate();
        if (value) return resolve(value);
      } catch {}
      if (Date.now() - start > timeout) return reject(new Error(`timed out: ${what}`));
      setTimeout(tick, 250);
    };
    tick();
  });
}

async function integrated(terminal) {
  return waitFor("shell integration", () => terminal.shellIntegration, 30000);
}

async function run(terminal, command) {
  const integration = await integrated(terminal);
  note(`running ${command}`);
  const execution = integration.executeCommand(command);
  let output = "";
  const reading = (async () => {
    for await (const chunk of execution.read()) output += chunk;
  })();
  const ended = await new Promise((resolve, reject) => {
    const sub = vscode.window.onDidEndTerminalShellExecution((e) => {
      if (e.execution === execution) {
        sub.dispose();
        resolve(e);
      }
    });
    setTimeout(() => {
      sub.dispose();
      reject(new Error(`no end for ${command}; output so far ${JSON.stringify(output)}`));
    }, 30000);
  });
  await Promise.race([reading, new Promise((r) => setTimeout(r, 2000))]);
  return { output, exitCode: ended.exitCode, commandLine: execution.commandLine };
}

async function runSuite() {
  const ext = vscode.extensions.getExtension("chr33s.swiftty-swiftmux");
  assert.ok(ext, "extension loaded");
  await ext.activate();
  vscode.window.onDidStartTerminalShellExecution((e) =>
    note(`start: ${JSON.stringify(e.execution.commandLine)}`)
  );
  vscode.window.onDidEndTerminalShellExecution((e) =>
    note(`end: ${JSON.stringify(e.execution.commandLine)} exit ${e.exitCode}`)
  );
  note(`vscode ${vscode.version}`);

  const key = lib.newKey();
  const terminal = vscode.window.createTerminal({
    name: "Swiftty",
    shellPath: swmux,
    shellArgs: lib.openArgs(key),
  });
  terminal.show();
  const integration = await integrated(terminal);
  note(`shell integration active: ${!!integration}`);

  const first = await run(terminal, "echo vscode-ok");
  note(`first: exit ${first.exitCode} line ${JSON.stringify(first.commandLine)} output ${JSON.stringify(first.output.trim())}`);
  assert.equal(first.exitCode, 0);
  assert.ok(first.output.includes("vscode-ok"), "command output read through shell integration");
  assert.equal(first.commandLine.value, "echo vscode-ok");

  const pid1 = (await run(terminal, "echo pid-$$")).output.match(/pid-(\d+)/)[1];
  const rows = listing().filter((r) => r.origin && r.origin.key === key);
  note(`listing: ${JSON.stringify(rows.map((r) => [r.origin.host, r.attached, r.name]))}`);
  assert.equal(rows.length, 1);
  assert.equal(rows[0].origin.host, "vscode");
  assert.equal(rows[0].attached, true);

  // Disposing the terminal (not a person closing it) leaves the shell.
  terminal.dispose();
  await waitFor("detached", () => {
    const row = listing().find((r) => r.origin && r.origin.key === key);
    return row && !row.attached;
  });
  note("terminal closed; workspace kept, detached");

  // The same key resumes the same shell.
  const again = vscode.window.createTerminal({
    name: "Swiftty again",
    shellPath: swmux,
    shellArgs: lib.openArgs(key),
  });
  again.show();
  const pid2 = (await run(again, "echo pid-$$")).output.match(/pid-(\d+)/)[1];
  note(`resumed same shell: ${pid1 === pid2} (${pid1})`);
  assert.equal(pid1, pid2);
  execFileSync(swmux, ["end", "-t", lib.workspaceName(key)]);
  again.dispose();
}

exports.run = async function () {
  try {
    await runSuite();
    note("E2E PASS");
  } catch (error) {
    note(`E2E FAIL: ${error && error.stack}`);
    throw error;
  } finally {
    // Lines were appended as they happened.
  }
};
