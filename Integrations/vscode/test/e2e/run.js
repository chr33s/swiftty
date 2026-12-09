// Runs suite.js inside a real VS Code (downloaded by @vscode/test-electron
// into .vscode-test, not installed) with this extension loaded.
//
//   SWIFTTY_E2E_SWMUX=<swmux wrapper> SWIFTTY_E2E_RESULT=<file> node test/e2e/run.js
"use strict";

const path = require("node:path");
const fs = require("node:fs");
const os = require("node:os");
const { runTests, downloadAndUnzipVSCode } = require("@vscode/test-electron");

/** The app's executable: `Electron` in older builds, `Code` since 1.14x. */
function executable(downloaded) {
  const macos = path.join(downloaded.split(".app/")[0] + ".app", "Contents", "MacOS");
  if (!fs.existsSync(macos)) return downloaded;
  const names = fs.readdirSync(macos);
  const name = names.includes("Electron") ? "Electron" : names.includes("Code") ? "Code" : names[0];
  return path.join(macos, name);
}

(async () => {
  const root = path.resolve(__dirname, "../..");
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "swiftty-vscode-"));
  fs.mkdirSync(path.join(folder, ".vscode"));
  fs.writeFileSync(
    path.join(folder, ".vscode", "settings.json"),
    JSON.stringify({
      "swiftty.swmuxPath": process.env.SWIFTTY_E2E_SWMUX,
      "swiftty.inboxNotifications": false,
      "swiftty.restoreTerminals": false,
      "terminal.integrated.shellIntegration.enabled": true,
    })
  );
  try {
    const downloaded = await downloadAndUnzipVSCode(process.env.SWIFTTY_E2E_VSCODE || "stable");
    await runTests({
      vscodeExecutablePath: executable(downloaded),
      extensionDevelopmentPath: root,
      extensionTestsPath: path.join(__dirname, "suite.js"),
      launchArgs: [folder, "--disable-extensions", "--skip-welcome"],
      extensionTestsEnv: {
        SWIFTTY_E2E_SWMUX: process.env.SWIFTTY_E2E_SWMUX,
        SWIFTTY_E2E_RESULT: process.env.SWIFTTY_E2E_RESULT,
      },
    });
  } catch (error) {
    console.error("e2e failed:", error);
    process.exit(1);
  }
})();
