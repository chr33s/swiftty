// swmux: the SwiftMux terminal client for Swiftty.
import Darwin
import Foundation
import SwiftMuxClient
import SwiftMuxGuardian
import SwiftMuxProtocol
import SwiftMuxTerminal
import SwifttyConfig
import SwifttyJS

let usage = """
  usage: swmux [--gateway-service NAME] [command] [options]

    (no command)                 attach to the newest workspace, or create one
    new [-s NAME] [-c DIR] [-d] [-- COMMAND...]
                                 create a workspace (and attach unless -d)
    attach [-t NAME|ID]          attach to a workspace
    list | ls                    list workspaces
    end -t NAME|ID               end a workspace and its processes
    status                       show gateway status
    restore [-t NAME|ID] [-d] [--run-saved-commands]
                                 reopen a saved layout with fresh shells
    saved [list]                 list saved layouts
    saved policy [--layout on|off] [--output on|off]
                 [--reopen ask|automatic|never] [--retention DAYS]
    saved delete -t ID | --all   delete saved layouts
    inbox                        list this Mac's attention items and resolve
                                 each through its workspace's worker

  options: --allow-host  run outside the supported Swiftty host profile
           --gateway-service NAME  the durable gateway's control service
             (before command; default \(SMX.gatewayControlService))

  """

func fail(_ message: String, code: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data("swmux: \(message)\n".utf8))
  exit(code)
}

/// A name argument as every client sends names: spacing folded and
/// invisibles dropped.
func nameArgument(_ typed: String, flag: String) -> String {
  guard let name = DisplayText.plainName(typed) else {
    fail("\(flag): the name shows nothing", code: 64)
  }
  return name
}

var arguments = Array(CommandLine.arguments.dropFirst())
/// Everything after `--` is the program and its arguments, never options.
var trailing: [String]?
if let i = arguments.firstIndex(of: "--") {
  trailing = Array(arguments[(i + 1)...])
  arguments = Array(arguments[..<i])
}
var allowHost = false
var gatewayService: String?
while let option = arguments.first,
  ["--allow-host", "--gateway-service"].contains(option)
{
  arguments.removeFirst()
  if option == "--allow-host" {
    allowHost = true;
    continue
  }
  guard gatewayService == nil, let service = arguments.first, !service.isEmpty,
    service.utf8.count <= 255,
    service.utf8.allSatisfy({
      (48 ... 57).contains($0) || (65 ... 90).contains($0)
        || (97 ... 122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95
    })
  else { fail("--gateway-service requires one service name", code: 64) }
  gatewayService = service
  arguments.removeFirst()
}
let command =
  arguments.first.map {
    ["-h", "--help", "--version"].contains($0) || !$0.hasPrefix("-") ? $0 : ""
  } ?? ""
var rest = command.isEmpty ? arguments : Array(arguments.dropFirst())

@MainActor
func parseArguments(
  values: Set<String> = [],
  flags: Set<String> = [],
  allowsSubcommand: Bool = false
) -> (options: [String: String], subcommand: String?) {
  var options: [String: String] = [:]
  var subcommand: String?
  var tokens = rest[...]
  while let token = tokens.popFirst() {
    if token == "--allow-host" || values.contains(token)
      || flags.contains(token)
    {
      guard options[token] == nil else {
        fail("duplicate option: \(token)", code: 64)
      }
      if values.contains(token) {
        guard let value = tokens.popFirst() else {
          fail("\(token) requires a value", code: 64)
        }
        // Consume the value before recognizing any later flags.
        options[token] = value
      } else {
        options[token] = ""
        if token == "--allow-host" { allowHost = true }
      }
    } else if allowsSubcommand, subcommand == nil, !token.hasPrefix("-") {
      subcommand = token
    } else {
      fail("unexpected argument: \(token)", code: 64)
    }
  }
  rest = []
  guard trailing == nil || command == "new" else {
    fail("only new accepts a command after --", code: 64)
  }
  return (options, subcommand)
}

@MainActor
func validateArguments() { _ = parseArguments() }

/// The terminal frontend supports one pinned host profile.
@MainActor
func checkHost() {
  guard !allowHost else { return }
  let env = ProcessInfo.processInfo.environment
  guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
    fail("attach needs a terminal")
  }
  guard env["TERM_PROGRAM"] == "swiftty" else {
    fail(
      "swmux supports only the Swiftty terminal (\(SMX.terminalProfile)); TERM_PROGRAM is \(env["TERM_PROGRAM"] ?? "unset"). Use --allow-host to try anyway."
    )
  }
  if env["SWMUX"] != nil { fail("already inside a swmux pane") }
}

func environmentSnapshot() -> [String: String] {
  var env = ProcessInfo.processInfo.environment
  for key in [
    "TERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "COLORTERM", "SWMUX",
    "SWMUX_PANE",
  ] { env.removeValue(forKey: key) }
  return env
}

func workspaceRequest(
  name: String?,
  directory: String?,
  command: [String]?
) -> NewWorkspaceRequest {
  let settings: MultiplexerConfig
  do { settings = try multiplexerSettings() } catch {
    fail("configuration: \(error.localizedDescription)")
  }
  var ws = winsize()
  let size =
    ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0
    ? (Int(ws.ws_col), max(1, Int(ws.ws_row) - 1)) : (80, 23)
  return NewWorkspaceRequest(
    name: name,
    columns: size.0,
    rows: size.1,
    launch: LaunchSpec(
      command: command,
      workingDirectory: directory ?? FileManager.default.currentDirectoryPath,
      environment: environmentSnapshot()
    ),
    remainOnExit: settings.remainOnExit
  )
}

/// The `multiplexer` section of the user's settings (`config.js`, else
/// config.jsonc); swmux has no `--config` flag of its own.
func multiplexerSettings() throws -> MultiplexerConfig {
  try ScriptedSettings.load(arguments: []).config.multiplexer
}

// MARK: Dispatch

signal(SIGPIPE, SIG_IGN)
switch command {
case "help", "-h", "--help":
  validateArguments()
  print(usage, terminator: "")
case "--version", "version":
  validateArguments()
  print("swmux \(SMX.build) (SMX/\(SMX.protocolVersion))")
default:
  await gatewayCommand(service: gatewayService ?? SMX.gatewayControlService)
}
