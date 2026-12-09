import SwifttyEngine
import Testing

/// Command records from OSC 133 and VS Code's OSC 633
/// (docs/specs/swiftmux.md §14.5).
struct ShellCommandRecordTests {
  private func feed(_ text: String, into state: inout TerminalState) {
    var parser = Parser()
    parser.consume(Array(text.utf8).span, into: &state)
  }

  @Test
  func reportedCommandLinesAreUnescapedAndRecorded() {
    var state = TerminalState(columns: 40, rows: 6)
    feed(
      "\u{1B}]633;A\u{7}$ \u{1B}]633;B\u{7}echo a;b\r\n"
        + "\u{1B}]633;E;echo\\x20a\\x3bb\\\\;nonce\u{7}\u{1B}]633;C\u{7}a\r\n"
        + "\u{1B}]633;D;3\u{7}\u{1B}]633;P;Cwd=/tmp/x\\x20y\u{7}",
      into: &state
    )
    let reports = state.reportsCommandLines
    let directory = state.workingDirectory
    #expect(reports)
    #expect(directory == "/tmp/x y")
    let record = state.commandRecords.last
    #expect(record?.commandLine == "echo a;b\\")
    #expect(record?.promptRow == 0)
    #expect(record?.inputRow == 0 && record?.inputColumn == 2)
    #expect(record?.outputRow == 1)
    #expect(record?.finished == true && record?.exitCode == 3)
  }

  @Test
  func finalTermMarksRecordOneCommandPerPrompt() {
    var state = TerminalState(columns: 40, rows: 6)
    state.onShellCommandStarted = { _ in }
    for i in 0 ..< 3 {
      feed(
        "\u{1B}]133;A\u{7}$ \u{1B}]133;B\u{7}cmd\(i)\r\n\u{1B}]133;C\u{7}"
          + "\u{1B}]133;D;\(i)\u{7}",
        into: &state
      )
    }
    // A redrawn prompt is not a new command.
    feed("\u{1B}]133;A\u{7}\u{1B}]133;A\u{7}", into: &state)
    let records = state.commandRecords
    let reports = state.reportsCommandLines
    #expect(records.count == 4)
    #expect(records.prefix(3).map(\.exitCode) == [0, 1, 2])
    #expect(records.prefix(3).map(\.commandLine) == ["cmd0", "cmd1", "cmd2"])
    #expect(!reports)
  }
}
