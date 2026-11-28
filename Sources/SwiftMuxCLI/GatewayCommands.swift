import Darwin
import Foundation
import SwiftMuxClient
import SwiftMuxGuardian
import SwiftMuxProtocol
import SwiftMuxTerminal

@MainActor
func gatewayCommand(service: String) async -> Never {
  let options: [String: String]
  switch command {
  case "new":
    options = parseArguments(values: ["-s", "-c"], flags: ["-d"]).options
  case "attach", "a", "end", "kill":
    options = parseArguments(values: ["-t"]).options
  case "", "list", "ls", "status", "inbox":
    validateArguments();
    options = [:]
  case "restore":
    options =
      parseArguments(values: ["-t"], flags: ["-d", "--run-saved-commands"])
      .options
  case "saved": await savedCommand(service: service)
  default:
    FileHandle.standardError.write(Data(usage.utf8))
    exit(64)
  }
  if ["attach", "a", ""].contains(command)
    || (["new", "restore"].contains(command) && options["-d"] == nil)
  {
    checkHost()
  }
  let target = options["-t"].map { nameArgument($0, flag: "-t") }
  if ["end", "kill"].contains(command), target == nil {
    fail("end requires -t NAME or ID", code: 64)
  }
  let selector: WorkspaceSelector =
    target.map { WorkspaceID($0).map(WorkspaceSelector.id) ?? .name($0) }
    ?? .latest
  do {
    let control = try await MuxGatewayConnection.connect(
      peerRequirement: GuardianPeerSigningPolicy.requirementForCurrentProcess(),
      channel: { .connect(machService: service, queue: $0) }
    )
    do {
      switch command {
      case "list", "ls", "status":
        let records = try await control.listWorkspaces()
        if command == "status" {
          print("gateway \(service): \(records.count) retained workspace(s)")
        }
        if records.isEmpty { print("no workspaces") }
        for record in records {
          let state: String
          switch record.state {
          case .available: state = "available"
          case .starting: state = "starting"
          case .discovering: state = "discovering"
          case .empty: state = "empty worker"
          case let .unavailable(error): state = "unavailable (\(error.code))"
          }
          print(
            "\(record.workspace) \(record.summary?.name ?? "unknown"): \(state)"
          )
        }
      case "end", "kill": try await control.endWorkspace(selector)
      case "inbox": try await gatewayInbox(control)
      case "restore":
        let id = try await gatewayRestore(
          control,
          target: target,
          runSavedCommands: options["--run-saved-commands"] != nil
        )
        if options["-d"] != nil {
          print("reopened \(id)")
        } else {
          await gatewayAttach(control, selector: .id(id), service: service)
        }
      case "new":
        let name = options["-s"].map { nameArgument($0, flag: "-s") }
        let id = try await gatewayCreate(
          control,
          name: name,
          directory: options["-c"],
          command: trailing?.isEmpty == true ? nil : trailing
        )
        if options["-d"] != nil {
          print("created \(id)")
        } else {
          await gatewayAttach(control, selector: .id(id), service: service)
        }
      case "":
        // Retained, starting and unavailable workers count as existing. Only a
        // successful empty inventory permits automatic initial creation.
        if try await control.listWorkspaces().isEmpty {
          let id = try await gatewayCreate(
            control,
            name: nil,
            directory: nil,
            command: nil
          )
          await gatewayAttach(control, selector: .id(id), service: service)
        } else {
          await gatewayAttach(control, selector: .latest, service: service)
        }
      default:
        await gatewayAttach(control, selector: selector, service: service)
      }
      await control.close()
      exit(0)
    } catch {
      await control.close();
      throw error
    }
  } catch { fail("gateway \(service): \(error)", code: 69) }
}

/// This Mac's attention inbox across every workspace
/// (docs/specs/attention.md §3.7), each item resolved through the gateway as a
/// link to it would be.
/// Program text is untrusted: printed sanitized, as plain text.
///
/// Each section is paged to its end. Every item is then located on its
/// own: the page has neither the pane's live exit state nor its current
/// placement, there is no batched locate, and the gateway control
/// connection answers one request at a time.
private func gatewayInbox(_ control: MuxGatewayConnection) async throws {
  var items: [AttentionItem] = []
  for section in [InboxQuery.Section.needsYou, .results] {
    var cursor: String?
    repeat {
      guard
        case let .inbox(page) = try await control.attention(
          .inbox(InboxQuery(section: section, cursor: cursor))
        )
      else { throw MuxError(.invalidRequest, "unexpected inbox reply") }
      items += page.items
      // An empty page that claims more would never end.
      cursor = page.items.isEmpty ? nil : page.nextCursor
    } while cursor != nil
  }
  if items.isEmpty { print("nothing needs you") }
  for item in items {
    let reference = AttentionReference(
      source: item.source,
      occurrence: item.occurrence
    )
    guard
      case let .location(location) = try await control.attention(
        .locate(reference)
      )
    else { throw MuxError(.invalidRequest, "unexpected locate reply") }
    let text = [item.status.app, item.status.title, item.status.message]
      .compactMap { $0.map { DisplayText.sanitize($0, limit: 120) } }
      .filter { !$0.isEmpty }.joined(separator: " — ")
    let place =
      location.workspace.map {
        "workspace \($0) pane \(location.pane.map(\.description) ?? "?")"
      } ?? "no workspace"
    print(
      "\(item.category.rawValue) \(item.occurrence): \(location.availability.rawValue), \(place)\(text.isEmpty ? "" : ": \(text)")"
    )
  }
}

private func gatewayCreate(
  _ control: MuxGatewayConnection,
  name: String?,
  directory: String?,
  command: [String]?
) async throws -> WorkspaceID {
  let id = WorkspaceID()
  do {
    try await control.createWorkspace(
      id,
      request: workspaceRequest(
        name: name,
        directory: directory,
        command: command
      )
    )
    let deadline = ContinuousClock.now + .seconds(5)
    while true {
      if let record = try await control.listWorkspaces()
        .first(where: { $0.workspace == id })
      {
        if case .available = record.state { return id }
        if case let .unavailable(error) = record.state { throw error }
      }
      guard ContinuousClock.now < deadline else {
        throw MuxError(
          .quiescing,
          "workspace \(id) created; discovery is still pending"
        )
      }
      try await Task.sleep(for: .milliseconds(25))
    }
  } catch {
    // Keep the preallocated identity visible after any uncertain launch result.
    FileHandle.standardError.write(
      Data("swmux: creation outcome for workspace \(id): \(error)\n".utf8)
    )
    throw error
  }

}

@MainActor
private func gatewayAttach(
  _ control: MuxGatewayConnection,
  selector: WorkspaceSelector,
  service: String
) async -> Never {
  let controlOwner = GatewayTerminalControl(control, service: service)
  let session = MuxGatewaySession(
    gateway: control,
    frontend: .terminal,
    capabilities: ClientCapabilities.supported.union(.images)
  )
  do {
    let settings = try multiplexerSettings()
    let selected = try await session.select(selector)
    let terminal = TerminalClient(
      gateway: control,
      session: session,
      selection: selected,
      reconnect: { try await controlOwner.reconnect() },
      settings: settings
    )
    let result = await terminal.run()
    await session.close()
    await controlOwner.close()
    switch result {
    case let .detached(reason):
      print("[\(reason)]");
      exit(0)
    case let .lost(reason): fail("connection to gateway was lost: \(reason)")
    case let .failed(reason): fail(reason)
    }
  } catch {
    await session.close()
    await controlOwner.close()
    fail("\(error)")
  }
}
