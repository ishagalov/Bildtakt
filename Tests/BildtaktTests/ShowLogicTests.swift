import XCTest
@testable import Bildtakt

final class ShowLogicTests: XCTestCase {
 private func cue(_ id: String, _ column: Int, skip: Bool? = nil, notes: String = "") -> Cue {
  Cue(id: id, name: "Column \(column)", column: column, notes: notes, skip: skip)
 }

 func testSkippedCuesLeaveTheSequenceInBothDirections() {
  let cues = [cue("a", 1, skip: true), cue("b", 2), cue("c", 3, skip: true), cue("d", 4)]
  XCTAssertEqual(ShowLogic.firstRunnable(cues), "b")
  XCTAssertEqual(ShowLogic.nextRunnable(after: "b", in: cues), "d")
  XCTAssertNil(ShowLogic.nextRunnable(after: "d", in: cues))
  XCTAssertEqual(ShowLogic.previousRunnable(before: "d", in: cues), "b")
  XCTAssertNil(ShowLogic.previousRunnable(before: "b", in: cues))
 }

 func testMergeKeepsProgrammingAndReportsLostCues() {
  let project = [Deck(id: "1", name: "Act 1", index: 1, cues: [cue("a", 1, notes: "keep"), cue("b", 2, notes: "gone")])]
  let arena = [Deck(id: "1", name: "Act I", index: 1)]
  let result = ShowLogic.merge(project: project, arena: arena, activeID: "1", columns: [cue("a", 1), cue("x", 2)])
  XCTAssertEqual(result.decks[0].name, "Act I")
  XCTAssertEqual(result.decks[0].cues.map(\.id), ["a", "x"])
  XCTAssertEqual(result.decks[0].cues[0].notes, "keep")
  XCTAssertEqual(result.lost.map(\.id), ["b"])
 }

 func testForeignCompositionIsRecognizedOnlyWithProgramming() {
  let arena = [Deck(id: "9", name: "Other", index: 1)]
  XCTAssertTrue(ShowLogic.isForeign(project: [Deck(id: "1", name: "A", index: 1, cues: [cue("a", 1, notes: "x")])], arena: arena))
  XCTAssertFalse(ShowLogic.isForeign(project: [Deck(id: "1", name: "A", index: 1, cues: [cue("a", 1)])], arena: arena))
  XCTAssertFalse(ShowLogic.isForeign(project: [], arena: arena))
 }

 func testNamesFollowArenaUntilRenamedHere() {
  var old = cue("a", 1); let fromArena = Cue(id: "a", name: "Storm", column: 1, renamed: false)
  XCTAssertEqual(ShowLogic.mergeCue(old, with: fromArena).name, "Storm")
  old.name = "My name"
  XCTAssertEqual(ShowLogic.mergeCue(old, with: fromArena).name, "My name")
  old.renamed = false
  XCTAssertEqual(ShowLogic.mergeCue(old, with: fromArena).name, "Storm")
  XCTAssertEqual(ShowLogic.columnName("Act #", index: 3), "Act 3")
 }

 func testPreviewOrder() {
  let groups = ["m", "l", "r"].map { PreviewGroup(id: $0, name: $0, layers: []) }
  XCTAssertEqual(ShowLogic.arranged(groups, order: []).map(\.id), ["m", "l", "r"])
  XCTAssertEqual(ShowLogic.moved(["m", "l", "r"], "m", by: 1), ["l", "m", "r"])
  XCTAssertEqual(ShowLogic.moved(["m", "l", "r"], "m", by: -1), ["m", "l", "r"])
  XCTAssertEqual(ShowLogic.arranged(groups, order: ["l", "gone", "m"]).map(\.id), ["l", "m", "r"])
 }

 func testFittedPreviewFillsButNeverExceedsThePane() {
  let columns = [(clips: 5, empty: 0), (clips: 2, empty: 1), (clips: 3, empty: 0)]
  let width = ShowLogic.fittedPreviewWidth(width: 700, height: 400, columns: columns)
  XCTAssertLessThanOrEqual(3 * (width + ShowLogic.previewLabel) + 2 * ShowLogic.previewGap, 700)
  XCTAssertLessThanOrEqual(5 * (width * 9 / 16 + ShowLogic.previewRowGap) + ShowLogic.previewFooter, 400)
  XCTAssertGreaterThan(width, 100)
  XCTAssertEqual(ShowLogic.fittedPreviewWidth(width: 50, height: 50, columns: columns), 40)
 }

 func testActionProblems() {
  var a = CueAction()
  a.value = 11
  XCTAssertNotNil(ShowLogic.problem(in: a, layerCount: 3, hasArenaHost: true))
  a.value = 2; a.layer = 4
  XCTAssertNotNil(ShowLogic.problem(in: a, layerCount: 3, hasArenaHost: true))
  XCTAssertNil(ShowLogic.problem(in: a, layerCount: 0, hasArenaHost: true))
  a.kind = .osc; a.argument = "0,5"
  XCTAssertNil(ShowLogic.problem(in: a, layerCount: 3, hasArenaHost: true))
  a.argument = "loud"
  XCTAssertNotNil(ShowLogic.problem(in: a, layerCount: 3, hasArenaHost: true))
 }

 func testPlayDirection() {
  XCTAssertEqual([0.0, 1.0, 2.0].map { ShowLogic.playDirection(stored: $0, arena7Order: true) }, [0, 2, 1])
  XCTAssertEqual([0.0, 1.0, 2.0].map { ShowLogic.playDirection(stored: $0, arena7Order: false) }, [0, 1, 2])
 }

 func testInterruptedMuteKeepsTheOriginalLevel() {
  XCTAssertEqual(ShowLogic.levelToRemember(current: 0.3, remembered: 0.8, interruptedAt: 0.3), 0.8)
  XCTAssertEqual(ShowLogic.levelToRemember(current: 0.6, remembered: 0.8, interruptedAt: 0.3), 0.6)
  XCTAssertEqual(ShowLogic.levelToRemember(current: 0.6, remembered: nil, interruptedAt: nil), 0.6)
 }

 func testOSCBytes() throws {
  XCTAssertEqual([UInt8](try oscPacket("/a", "Int", "1")), [47, 97, 0, 0, 44, 105, 0, 0, 0, 0, 0, 1])
  XCTAssertEqual([UInt8](try oscPacket("/abc", "None", "")), [47, 97, 98, 99, 0, 0, 0, 0, 44, 0, 0, 0])
  XCTAssertEqual([UInt8](try oscPacket("/a", "Float", "0,5")), [47, 97, 0, 0, 44, 102, 0, 0, 0x3F, 0, 0, 0])
 }

 func testProjectFrom040Opens() throws {
  let json = #"{"host":"http://127.0.0.1:8080","transitionDefaults":{"5":1},"decks":[{"id":"1","name":"Act","index":1,"cues":[{"id":"a","name":"Storm","column":1,"notes":"n","follow":3,"skip":true,"actions":[{"id":"9B2F6C1E-0B7B-4B52-9B57-0F6B6F0E6A11","kind":"Clip Playback — Direction","layer":2,"value":1,"delay":0,"address":"/x","destination":"","port":"7000","argumentType":"Float","argument":"1"}]}]}]}"#
  let show = try Show.read(Data(json.utf8))
  XCTAssertNil(show.schemaVersion)
  XCTAssertNil(show.overridden)
  XCTAssertEqual(show.decks[0].cues[0].follow, 3)
  XCTAssertEqual(show.decks[0].cues[0].actions?.first?.kind, .playback)
  let again = try Show.read(JSONEncoder().encode(Show(decks: show.decks, host: show.host)))
  XCTAssertEqual(again.schemaVersion, Show.currentSchema)
 }

 func testMissingFieldsTakeDefaultsAndNewerFilesAreRefused() throws {
  let short = #"{"host":"h","decks":[{"id":"1","index":1,"cues":[{"id":"a","column":4,"follow":99999,"actions":[{"kind":"Send OSC"}]}]}]}"#
  let cue = try Show.read(Data(short.utf8)).decks[0].cues[0]
  XCTAssertEqual(cue.name, "Column 4")
  XCTAssertEqual(cue.follow, ShowLogic.maximumFollow)
  XCTAssertEqual(cue.actions?.first?.port, "7000")
  XCTAssertThrowsError(try Show.read(Data(#"{"host":"h","decks":[],"schemaVersion":99}"#.utf8)))
 }
}
