import Foundation
@testable import Swiftty
import Testing

/// Serves `https://api.github.com/stub?size=N&declare=0|1` as `size` bytes
/// in 64 KiB chunks, declaring the length only when `declare=1`.
final class BoundedFetchStub: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    let url = request.url!
    let items =
      URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> Int {
      items.first { $0.name == name }?.value.flatMap(Int.init) ?? 0
    }
    let size = value("size")
    var headers: [String: String] = [:]
    if value("declare") == 1 { headers["Content-Length"] = "\(size)" }
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: headers
    )!
    client?
      .urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    let chunk = 64 * 1024
    var sent = 0
    while sent < size {
      let count = min(chunk, size - sent)
      client?.urlProtocol(self, didLoad: Data(repeating: 0x61, count: count))
      sent += count
    }
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

@Suite(.serialized)
struct UpdateTransportTests {
  static let limit = 2 << 20

  private func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [BoundedFetchStub.self]
    return URLSession(configuration: configuration)
  }

  private func fetch(size: Int, declare: Bool) async throws -> Data {
    let url = URL(
      string:
        "https://api.github.com/stub?size=\(size)&declare=\(declare ? 1 : 0)"
    )!
    let (data, response) = try await UpdateTransport.boundedFetch(
      URLRequest(url: url),
      limit: Self.limit,
      session: session()
    )
    #expect(response.statusCode == 200)
    return data
  }

  @Test
  func aBodyWithinTheLimitArrivesWhole() async throws {
    for declare in [false, true] {
      #expect(try await fetch(size: 0, declare: declare).isEmpty)
      let data = try await fetch(size: Self.limit, declare: declare)
      #expect(data.count == Self.limit)
      #expect(data.allSatisfy { $0 == 0x61 })
    }
  }

  @Test
  func aBodyOverTheLimitIsRefused() async throws {
    for declare in [false, true] {
      await #expect(
        throws: UpdateError("The update server's response is too large.")
      ) { _ = try await fetch(size: Self.limit + 1, declare: declare) }
    }
  }
}
