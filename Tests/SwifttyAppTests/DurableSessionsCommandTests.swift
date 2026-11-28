@testable import Swiftty
import Testing

/// `swiftty --durable-sessions` arguments (Scripts/uninstall.sh).
struct DurableSessionsCommandTests {
  typealias Invocation = DurableSessions.Invocation

  @Test
  func confirmAndForceAreParsed() {
    #expect(
      DurableSessions.parse(["status"])
        == Invocation(action: "status", confirmed: false, force: false)
    )
    #expect(
      DurableSessions.parse(["maintain", "--confirm"])
        == Invocation(action: "maintain", confirmed: true, force: false)
    )
    for flags in [["--confirm", "--force"], ["--force", "--confirm"]] {
      #expect(
        DurableSessions.parse(["uninstall"] + flags)
          == Invocation(action: "uninstall", confirmed: true, force: true)
      )
    }
  }

  /// Forcing ends sessions nobody can count: never without `--confirm`,
  /// and never for anything but uninstall.
  @Test
  func forceIsOnlyAnExplicitUninstall() {
    for arguments in [
      ["uninstall", "--force"], ["maintain", "--confirm", "--force"],
      ["install", "--confirm", "--force"], ["update", "--force"],
      ["uninstall", "--confirm", "--confirm"], ["uninstall", "--yes"],
      ["remove"], [],
    ] { #expect(DurableSessions.parse(arguments) == nil, "\(arguments)") }
  }
}
