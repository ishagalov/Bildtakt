import XCTest
@testable import Bildtakt

/// Answers in place of Arena. Nothing in these tests reaches the network.
final class MockArena: URLProtocol {
 private static let lock = NSLock()
 private static var composition: [String: Any] = [:]
 private static var failing: Set<String> = []
 private static var log: [String] = []

 static func reset(_ value: [String: Any]) { lock.lock(); composition = value; failing = []; log = []; lock.unlock() }
 static func show(_ value: [String: Any]) { lock.lock(); composition = value; lock.unlock() }
 static func fail(_ methods: Set<String>) { lock.lock(); failing = methods; lock.unlock() }
 static var requests: [String] { lock.lock(); defer { lock.unlock() }; return log }
 static func clearLog() { lock.lock(); log = []; lock.unlock() }
 static var writes: [String] { lock.lock(); defer { lock.unlock() }; return log.filter { !$0.hasPrefix("GET") } }

 override class func canInit(with request: URLRequest) -> Bool { true }
 override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
 override func startLoading() {
  let method = request.httpMethod ?? "GET"
  Self.lock.lock()
  Self.log.append("\(method) \(request.url?.path ?? "")")
  let fails = Self.failing.contains(method)
  var answer = Self.composition
  let parts = (request.url?.path ?? "").split(separator: "/").map(String.init)
  if parts.count == 5, parts[3] == "columns", let index = Int(parts[4]), let columns = answer["columns"] as? [[String: Any]], columns.indices.contains(index - 1) { answer = columns[index - 1] }
  let body = try? JSONSerialization.data(withJSONObject: answer)
  Self.lock.unlock()
  if fails { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
  let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
  client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
  client?.urlProtocol(self, didLoad: method == "GET" ? body ?? Data() : Data())
  client?.urlProtocolDidFinishLoading(self)
 }
 override func stopLoading() {}
}

@MainActor final class EngineTests: XCTestCase {
 private func composition(deck: Int = 1, columns: Int = 4, master: Double = 0.8, connected: Int? = nil) -> [String: Any] {
  let decks: [[String: Any]] = [["id": deck, "name": ["value": "Act"], "selected": ["value": true]]]
  let cols: [[String: Any]] = (1...columns).map { i -> [String: Any] in
   ["id": deck * 100 + i, "name": ["value": "Column #"], "connected": ["value": i == connected ? "Connected" : "Disconnected"]]
  }
  let layers: [[String: Any]] = [["id": 7, "transition": ["duration": ["value": 1.0]], "clips": [[String: Any]]()]]
  return ["decks": decks, "columns": cols, "layers": layers, "master": ["value": master], "speed": ["value": 1.0]]
 }
 private func makeEngine() -> Engine {
  let name = "BildtaktTests-\(UUID().uuidString)"
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
  return Engine(connection: ArenaConnection(protocolClasses: [MockArena.self]), defaults: UserDefaults(suiteName: name)!, recovery: RecoveryStore(folder: folder))
 }
 private func connected() async -> Engine {
  let engine = makeEngine()
  _ = await engine.poll()
  XCTAssertTrue(engine.online)
  return engine
 }
 private func settle(_ engine: Engine) async throws {
  for _ in 0..<300 where engine.busy || engine.fading { try await Task.sleep(for: .milliseconds(10)) }
  XCTAssertFalse(engine.busy || engine.fading)
 }

 func testConnectingNeverTriggers() async {
  MockArena.reset(composition())
  let engine = await connected()
  XCTAssertEqual(engine.next, "101")
  XCTAssertEqual(MockArena.writes, [])
 }

 func testOneSlowPollChangesNothing() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  engine.go(); try await settle(engine)
  MockArena.fail(["GET"]); _ = await engine.poll()
  XCTAssertTrue(engine.online)
  XCTAssertEqual(engine.next, "102")
  XCTAssertEqual(engine.live?.cue, "101")
 }

 func testReconnectKeepsNextAndDoesNotTrigger() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  engine.go(); try await settle(engine)
  engine.go(); try await settle(engine)
  let writes = MockArena.writes
  MockArena.fail(["GET"]); _ = await engine.poll(); _ = await engine.poll()
  XCTAssertFalse(engine.online)
  MockArena.fail([]); _ = await engine.poll()
  XCTAssertTrue(engine.online)
  XCTAssertEqual(engine.next, "103")
  XCTAssertEqual(MockArena.writes, writes)
 }

 func testUncertainTriggerIsSentOnceAndKeepsNext() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  MockArena.fail(["POST"])
  engine.go(); try await settle(engine)
  XCTAssertEqual(engine.next, "101")
  XCTAssertEqual(MockArena.writes, ["POST /api/v1/composition/columns/1/connect"])
  XCTAssertTrue(engine.notice.contains("uncertain"))
  // Arena did start the column: the next poll recognizes it without sending anything.
  MockArena.fail([]); MockArena.show(composition(connected: 1)); _ = await engine.poll()
  XCTAssertEqual(engine.live?.cue, "101")
  XCTAssertEqual(engine.next, "102")
  XCTAssertEqual(MockArena.writes.count, 1)
 }

 func testInvalidActionSendsNothingAndStaysOnline() async {
  MockArena.reset(composition())
  let engine = await connected()
  engine.edit("101") { var a = CueAction(); a.value = 99; $0.actions = [a] }
  engine.go()
  XCTAssertFalse(engine.busy)
  XCTAssertTrue(engine.online)
  XCTAssertEqual(engine.next, "101")
  XCTAssertEqual(MockArena.writes, [])
 }

 func testForeignCompositionLeavesProjectUntouched() async {
  MockArena.reset(composition(deck: 9))
  let engine = makeEngine()
  engine.load(Show(decks: [Deck(id: "1", name: "Act", index: 1, cues: [Cue(id: "101", name: "Storm", column: 1, notes: "keep")])], host: engine.host), from: nil)
  _ = await engine.poll()
  XCTAssertTrue(engine.mismatch)
  XCTAssertFalse(engine.online)
  XCTAssertEqual(engine.decks[0].cues[0].notes, "keep")
  engine.go()
  XCTAssertEqual(MockArena.writes, [])
 }

 func testTransitionRunsBeforeTriggerAndReturnsAfterwards() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  engine.edit("101") { var a = CueAction(); a.value = 3; $0.actions = [a] }
  let layer = "PUT /api/v1/composition/layers/1", column = "POST /api/v1/composition/columns/"
  engine.go(); try await settle(engine)
  XCTAssertEqual(MockArena.writes, [layer, column + "1/connect"])
  engine.go(); try await settle(engine)
  XCTAssertEqual(MockArena.writes, [layer, column + "1/connect", layer, column + "2/connect"])
 }

 func testGroupsAndEffectsAreRead() async {
  func layer(_ id: Int, clip: String = "", effects: [[String: Any]] = []) -> [String: Any] {
   ["id": id, "name": ["value": "Layer #"], "clips": [["name": ["value": clip], "video": ["effects": effects]] as [String: Any]]]
  }
  let transform: [String: Any] = ["name": "Transform", "bypassed": ["value": false]]
  let blur: [String: Any] = ["name": "Blur", "bypassed": ["value": false]]
  let off: [String: Any] = ["name": "Blur", "bypassed": ["value": true]]
  var value = composition()
  value["layers"] = [layer(1, clip: "a", effects: [transform]), layer(2, clip: "b", effects: [transform, blur]), layer(3, clip: "c", effects: [off]), layer(4)]
  let middle: [String: Any] = ["id": 50, "name": ["value": "MIDDLE"], "layers": [["id": 1], ["id": 2]]]
  let left: [String: Any] = ["id": 60, "name": ["value": "LEFT"], "layers": [["id": 3]]]
  value["layergroups"] = [middle, left]
  MockArena.reset(value)
  let engine = await connected()
  XCTAssertEqual(engine.groups.map(\.name), ["MIDDLE", "LEFT", "No group"])
  XCTAssertEqual(engine.groups.map { $0.layers.map(\.index) }, [[1, 2], [3], [4]])
  XCTAssertEqual(engine.effectMarks, ["2-1"])
  engine.moveGroup("50", by: 1)
  XCTAssertEqual(engine.arrangedGroups.map(\.name), ["LEFT", "MIDDLE", "No group"])
  XCTAssertEqual(engine.show.previewOrder, ["60", "50", "ungrouped"])
 }

 func testGoReadsOnlyItsColumn() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  MockArena.clearLog()
  engine.go(); try await settle(engine)
  XCTAssertEqual(MockArena.requests, ["GET /api/v1/composition/columns/1", "POST /api/v1/composition/columns/1/connect"])
  XCTAssertEqual(engine.live?.cue, "101")
 }

 func testLargeCompositionIsFollowedThroughItsColumns() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  engine.lightPollingThreshold = 0
  MockArena.show(composition(connected: 3)); MockArena.clearLog()
  let pause = await engine.poll()
  XCTAssertEqual(MockArena.requests, (1...4).map { "GET /api/v1/composition/columns/\($0)" })
  XCTAssertEqual(engine.live?.cue, "103")
  XCTAssertEqual(engine.next, "104")
  XCTAssertEqual(pause, 1)
  // Another deck: the column IDs differ, so the whole composition is read at once.
  MockArena.show(composition(deck: 2)); _ = await engine.poll()
  XCTAssertEqual(engine.chosen, "2")
  XCTAssertEqual(engine.next, "201")
  XCTAssertEqual(MockArena.writes, [])
 }

 func testGoIsRefusedWhenAnotherDeckIsActive() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  MockArena.show(composition(deck: 2))
  engine.go(); try await settle(engine)
  XCTAssertEqual(MockArena.writes, [])
  XCTAssertEqual(engine.next, "101")
  XCTAssertNil(engine.live)
 }

 func testClearAllKeepsAutoFollowAndStandbyCancelsIt() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  engine.edit("101") { $0.follow = 60 }
  engine.go(); try await settle(engine)
  engine.clearAll(); try await settle(engine)
  XCTAssertNotNil(engine.followDeadline)
  XCTAssertEqual(engine.next, "102")
  engine.resetToStandby(); try await settle(engine)
  XCTAssertNil(engine.followDeadline)
  XCTAssertEqual(engine.next, "101")
 }

 func testGoWorksDuringMasterFade() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  engine.muteToggle()
  XCTAssertTrue(engine.fading)
  engine.go(); try await settle(engine)
  XCTAssertTrue(engine.muted)
  XCTAssertEqual(engine.live?.cue, "101")
  XCTAssertEqual(MockArena.writes.filter { $0 == "PUT /api/v1/composition" }.count, 16)
 }

 func testBackPassesSkippedCues() async throws {
  MockArena.reset(composition())
  let engine = await connected()
  engine.edit("101") { $0.skip = true }
  XCTAssertEqual(engine.next, "102")
  engine.go(); try await settle(engine)
  engine.back(); try await settle(engine)
  XCTAssertEqual(MockArena.writes.last, "POST /api/v1/composition/disconnect-all")
 }
}
