import Darwin
import Foundation
import SwiftMuxClient
import SwiftMuxGuardian
import SwiftMuxProtocol
import SwiftMuxTerminal
import SwifttyConfig

@MainActor
func gatewayCommand(service: String) async -> Never {
  let options: [String: String]
  switch command {
  case "new":
    options = parseArguments(values: ["-s", "-c"], flags: ["-d"]).options
  case "open": options = parseArguments(values: ["-s", "-c", "--key"]).options
  case "attach", "a", "end", "kill":
    options = parseArguments(values: ["-t"]).options
  case "list", "ls", "inbox":
    options = parseArguments(flags: ["--json"]).options
  case "", "status":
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
  if ["attach", "a", "", "open"].contains(command)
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
      case "list" where options["--json"] != nil,
        "ls" where options["--json"] != nil:
        printJSON(try await control.listWorkspaces().map(WorkspaceListing.init))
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
      case "open":
        await gatewayOpen(
          control,
          name: options["-s"].map { nameArgument($0, flag: "-s") },
          directory: options["-c"],
          key: options["--key"],
          service: service
        )
      case "inbox":
        try await gatewayInbox(control, json: options["--json"] != nil)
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
/// One workspace as `list --json` prints it, for editor integrations
/// (docs/specs/swiftmux.md §14.7). Names and origins are display data.
struct WorkspaceListing: Encodable {
  struct Origin: Encodable {
    var host: String
    var project: String
    var key: String?
  }

  var id: String
  var name: String?
  var state: String
  var attached: Bool
  var observers: Int?
  var livePanes: Int?
  var createdAt: Date?
  var origin: Origin?

  init(_ record: GatewayWorkspaceRecord) {
    id = record.workspace.description
    name = record.summary?.name
    state =
      switch record.state {
      case .available: "available"
      case .starting: "starting"
      case .discovering: "discovering"
      case .empty: "empty"
      case .unavailable: "unavailable"
      }
    attached = record.summary?.isAttached ?? false
    observers = record.summary?.observerCount
    livePanes = record.summary?.livePaneCount
    createdAt = record.summary?.createdAt
    origin = record.summary?.origin
      .map { Origin(host: $0.host, project: $0.project, key: $0.key) }
  }
}

/// One attention item as `inbox --json` prints it. Program text is
/// untrusted: sanitized, bounded plain text.
struct InboxListing: Encodable {
  var occurrence: String
  var category: String
  var text: String
  var workspace: String?
  var pane: String?
  var availability: String
}

func printJSON(_ value: some Encodable) {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  encoder.dateEncodingStrategy = .iso8601
  guard let data = try? encoder.encode(value) else {
    fail("could not encode JSON")
  }
  FileHandle.standardOutput.write(data + Data("\n".utf8))
}

private func gatewayInbox(
  _ control: MuxGatewayConnection,
  json: Bool = false
) async throws {
  var items: [AttentionItem] = []
  var listings: [InboxListing] = []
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
  if items.isEmpty, !json { print("nothing needs you") }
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
    if json {
      listings.append(
        InboxListing(
          occurrence: "\(item.occurrence)",
          category: item.category.rawValue,
          text: text,
          workspace: location.workspace?.description,
          pane: location.pane?.description,
          availability: location.availability.rawValue
        )
      )
      continue
    }
    let place =
      location.workspace.map {
        "workspace \($0) pane \(location.pane.map(\.description) ?? "?")"
      } ?? "no workspace"
    print(
      "\(item.category.rawValue) \(item.occurrence): \(location.availability.rawValue), \(place)\(text.isEmpty ? "" : ": \(text)")"
    )
  }
  if json { printJSON(listings) }
}

private func gatewayCreate(
  _ control: MuxGatewayConnection,
  name: String?,
  directory: String?,
  command: [String]?,
  origin: WorkspaceOrigin? = nil,
  endWhenDetached: Bool = false
) async throws -> WorkspaceID {
  let id = WorkspaceID()
  do {
    try await control.createWorkspace(
      id,
      request: workspaceRequest(
        name: name,
        directory: directory,
        command: command,
        origin: origin,
        endWhenDetached: endWhenDetached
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

/// `swmux open` (docs/specs/swiftmux.md §14.2): resume the oldest free
/// workspace opened from this host and directory, else create one. The
/// worker's lease decides races: a workspace another `open` attached first
/// refuses this one, which tries the next and creates only when none is
/// left. Agent terminals always get a fresh workspace that ends when they
/// detach (§14.5).
@MainActor
private func gatewayOpen(
  _ control: MuxGatewayConnection,
  name: String?,
  directory: String?,
  key: String?,
  service: String
) async -> Never {
  let env = ProcessInfo.processInfo.environment
  let agent = WorkspaceOrigin.isAgentTerminal(env)
  let host =
    env["TERM_PROGRAM"].flatMap { ProgramName.sanitize($0) } ?? "terminal"
  let path = URL(
    fileURLWithPath: directory ?? FileManager.default.currentDirectoryPath
  )
  .resolvingSymlinksInPath().path
  let origin = WorkspaceOrigin(
    host: host,
    project: path,
    key: agent ? WorkspaceOrigin.agentKey : key
  )
  guard origin.isValid else {
    fail("open: invalid --key or directory", code: 64)
  }
  let session = guestSession(control)
  var candidates: [WorkspaceID] = []
  if !agent {
    do {
      candidates = GuestOpen.free(
        try await control.listWorkspaces(),
        origin: origin
      )
    } catch { fail("gateway \(service): \(error)", code: 69) }
  }
  do {
    let outcome = try await GuestOpen.open(
      candidates: candidates,
      attach: { id in try? await session.select(.id(id), role: .controller) },
      create: {
        try await gatewayCreate(
          control,
          name: name,
          directory: path,
          command: trailing?.isEmpty == true ? nil : trailing,
          origin: origin,
          endWhenDetached: agent
        )
      }
    )
    switch outcome {
    case let .resumed(_, selected):
      await runAttached(
        control,
        session: session,
        selected: selected,
        prefill: true,
        service: service
      )
    case let .created(_, selected):
      await runAttached(
        control,
        session: session,
        selected: selected,
        prefill: false,
        service: service
      )
    }
  } catch {
    await session.close()
    fail("\(error)")
  }
}

@MainActor
private func guestSession(_ control: MuxGatewayConnection) -> MuxGatewaySession
{
  MuxGatewaySession(
    gateway: control,
    frontend: .terminal,
    // The guest view draws no images (§14.4) and re-emits shell marks
    // (§14.5).
    capabilities: guestHost == nil
      ? ClientCapabilities.supported.union(.images)
      : ClientCapabilities.supported.union(.semanticMarks)
  )
}

/// Runs the view for this host on an attached selection, then exits.
@MainActor
private func runAttached(
  _ control: MuxGatewayConnection,
  session: MuxGatewaySession,
  selected: MuxGatewaySession.Selection,
  prefill: Bool,
  service: String
) async -> Never {
  let controlOwner = GatewayTerminalControl(control, service: service)
  let settings: MultiplexerConfig
  do { settings = try multiplexerSettings() } catch {
    await session.close()
    await controlOwner.close()
    fail("configuration: \(error.localizedDescription)")
  }
  let result: TerminalClient.Outcome
  if let host = guestHost {
    let guest = GuestClient(
      gateway: control,
      session: session,
      selection: selected,
      reconnect: { try await controlOwner.reconnect() },
      options: GuestClient.Options(
        host: host,
        prefill: prefill,
        scrollbackRows: settings.guestScrollbackRows,
        escapeDelayMilliseconds: settings.escapeDelayMilliseconds
      )
    )
    result = await guest.run()
  } else {
    let terminal = TerminalClient(
      gateway: control,
      session: session,
      selection: selected,
      reconnect: { try await controlOwner.reconnect() },
      settings: settings
    )
    result = await terminal.run()
  }
  await session.close()
  await controlOwner.close()
  switch result {
  case let .detached(reason):
    // A guest host owns the screen; its terminal closing says enough.
    if guestHost == nil { print("[\(reason)]") }
    exit(0)
  case let .lost(reason): fail("connection to gateway was lost: \(reason)")
  case let .failed(reason): fail(reason)
  }
}

@MainActor
private func gatewayAttach(
  _ control: MuxGatewayConnection,
  selector: WorkspaceSelector,
  service: String
) async -> Never {
  let session = guestSession(control)
  do {
    let selected = try await session.select(selector)
    await runAttached(
      control,
      session: session,
      selected: selected,
      prefill: true,
      service: service
    )
  } catch {
    await session.close()
    fail("\(error)")
  }
}
