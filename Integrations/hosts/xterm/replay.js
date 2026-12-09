// Feeds each recorded guest transcript (SWIFTTY_GUEST_TRANSCRIPTS) into
// @xterm/headless, the terminal VS Code embeds, and compares the buffer —
// scrollback, then screen — with the lines the Swiftty engine produced
// from the same bytes. Also counts shell-integration marks per family.
//
// usage: node replay.js DIR
"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { Terminal } = require("@xterm/headless");

const dir = process.argv[2];
if (!dir) {
  console.error("usage: node replay.js DIR");
  process.exit(2);
}

function trimEnd(lines) {
  const out = lines.map((l) => l.replace(/\s+$/, ""));
  while (out.length && out[out.length - 1] === "") out.pop();
  return out;
}

async function replay(name) {
  const bytes = fs.readFileSync(path.join(dir, `${name}.bin`));
  const [header, ...expected] = fs
    .readFileSync(path.join(dir, `${name}.lines`), "utf8")
    .split("\n");
  const [cols, rows] = header.split("x").map(Number);
  const term = new Terminal({ cols, rows, scrollback: 100000, allowProposedApi: true });
  const marks = { 133: [], 633: [] };
  for (const id of [133, 633]) {
    term.parser.registerOscHandler(id, (data) => {
      marks[id].push(data.split(";")[0]);
      return true;
    });
  }
  await new Promise((resolve) => term.write(new Uint8Array(bytes), resolve));
  const buffer = term.buffer.normal;
  const got = [];
  for (let i = 0; i < buffer.length; i++) {
    got.push(buffer.getLine(i).translateToString(true));
  }
  const a = trimEnd(got);
  const b = trimEnd(expected);
  let diff = -1;
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    if (a[i] !== b[i]) {
      diff = i;
      break;
    }
  }
  return { name, ok: diff < 0, diff, a, b, marks, active: term.buffer.active.type };
}

(async () => {
  const names = fs
    .readdirSync(dir)
    .filter((f) => f.endsWith(".bin"))
    .map((f) => f.slice(0, -4))
    .sort();
  let failed = 0;
  for (const name of names) {
    const r = await replay(name);
    const counts = (list) =>
      Object.entries(list.reduce((m, k) => ((m[k] = (m[k] || 0) + 1), m), {}))
        .map(([k, v]) => `${k}×${v}`)
        .join(" ");
    console.log(
      `${r.ok ? "PASS" : "FAIL"} ${name}: ${r.a.length} lines, buffer ${r.active}; ` +
        `633[${counts(r.marks[633])}] 133[${counts(r.marks[133])}]`
    );
    if (!r.ok) {
      failed++;
      console.log(`  first difference at line ${r.diff}:`);
      console.log(`  xterm:   ${JSON.stringify(r.a.slice(r.diff, r.diff + 3))}`);
      console.log(`  swiftty: ${JSON.stringify(r.b.slice(r.diff, r.diff + 3))}`);
    }
  }
  process.exit(failed ? 1 : 0);
})();
