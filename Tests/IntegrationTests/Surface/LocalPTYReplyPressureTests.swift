#if os(macOS)
import Foundation
import SwifttyCore
import Synchronization
import Testing

@Suite(.serialized, .timeLimit(.minutes(1)))
struct LocalPTYReplyPressureTests {
  private static let queryProgram = #"""
    import os,sys,time,tty,threading
    tty.setraw(0)
    os.write(1,b'READY\n')
    def queries():
        data=b'\x1b[6n'*int(sys.argv[3])
        while data:
            data=data[os.write(1,data):]
    writer=threading.Thread(target=queries)
    writer.start()
    while not os.path.exists(sys.argv[1]):
        time.sleep(0.005)
    if sys.argv[2]=='exit':
        writer.join()
        os.write(1,b'FINAL\n')
        os._exit(7)
    expected=b'\x1b[2;6R'*int(sys.argv[3])
    offset=0
    while offset<len(expected):
        data=os.read(0,min(len(expected)-offset,65536))
        if not data or data!=expected[offset:offset+len(data)]:
            raise RuntimeError('required reply changed or ended')
        offset+=len(data)
    writer.join()
    os.write(1,b'DRAINED\n')
    while True: time.sleep(1)
    """#

  @Test
  func queriesPauseReadsAndDrainWithoutLosingReplies() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pty-core-replies-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true,
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = directory.appendingPathComponent("release")
    let session = TerminalSession(columns: 20, rows: 4)
    defer { session.stop() }
    let received = Mutex(0)
    session.onProgramOutput = { bytes in received.withLock { $0 += bytes.count }
    }
    var configuration = SessionConfiguration()
    configuration.command = [
      "/usr/bin/python3", "-u", "-c", Self.queryProgram, gate.path, "drain",
      "50000",
    ]
    try session.start(configuration)
    #expect(await eventually { received.withLock { $0 } >= 44000 })
    let readBefore = session.withState { _ in received.withLock { $0 } }
    #expect(readBefore < 200_006)
    #expect(
      await
        !(eventually(.milliseconds(50)) {
          received.withLock { $0 } > readBefore
        })
    )
    try Data().write(to: gate, options: .atomic)
    #expect(
      await eventually {
        session.withState { $0.screenLines.contains { $0.contains("DRAINED") } }
      }
    )
    #expect(received.withLock { $0 } == 200_014)
    #expect(session.isRunning)
  }
}
#endif
