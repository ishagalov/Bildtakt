import Foundation

/// Rules of the cue list without network or interface, so that they can be tested on their own.
enum ShowLogic {
 static let maximumFollow = 1800.0

 // MARK: Cue order

 static func firstRunnable(_ cues: [Cue]) -> String? { cues.first { $0.skip != true }?.id }

 static func nextRunnable(after id: String, in cues: [Cue]) -> String? {
  guard let i = cues.firstIndex(where: { $0.id == id }) else { return nil }
  return cues[(i + 1)...].first { $0.skip != true }?.id
 }

 /// nil means that nothing runnable precedes the cue, so BACK goes to cue 000.
 static func previousRunnable(before id: String, in cues: [Cue]) -> String? {
  guard let i = cues.firstIndex(where: { $0.id == id }) else { return nil }
  return cues[..<i].last { $0.skip != true }?.id
 }

 static func isRunnable(_ id: String?, in cues: [Cue]) -> Bool { cues.contains { $0.id == id && $0.skip != true } }

 // MARK: Project and Arena

 static func isProgrammed(_ c: Cue) -> Bool {
  !c.notes.isEmpty || c.follow > 0 || !(c.actions ?? []).isEmpty || c.skip == true || c.renamed == true
 }

 /// The project holds work, and Arena has none of its decks open.
 static func isForeign(project: [Deck], arena: [Deck]) -> Bool {
  guard project.contains(where: { $0.cues.contains(where: isProgrammed) }) else { return false }
  return Set(project.map(\.id)).isDisjoint(with: arena.map(\.id))
 }

 static func isDefaultName(_ name: String) -> Bool {
  guard name.hasPrefix("Column ") else { return false }
  let rest = name.dropFirst("Column ".count)
  return rest == "#" || (!rest.isEmpty && rest.allSatisfy(\.isNumber))
 }

 static func mergeCue(_ old: Cue, with arena: Cue) -> Cue {
  var cue = arena
  cue.notes = old.notes; cue.follow = old.follow; cue.actions = old.actions; cue.skip = old.skip; cue.renamed = old.renamed
  switch old.renamed {
  case true?: cue.name = old.name
  case false?: break
  case nil: if isDefaultName(old.name) { cue.renamed = false } else { cue.name = old.name }
  }
  return cue
 }

 /// Takes the structure from Arena and the programming from the project.
 /// `lost` lists programmed cues that have no place in the result.
 static func merge(project: [Deck], arena: [Deck], activeID: String, columns: [Cue]) -> (decks: [Deck], lost: [Cue]) {
  let decks = arena.map { deck -> Deck in
   var result = deck
   let old = project.first { $0.id == deck.id }?.cues ?? []
   result.cues = deck.id != activeID ? old : columns.map { column -> Cue in
    guard let known = old.first(where: { $0.id == column.id }) else { return column }
    return mergeCue(known, with: column)
   }
   return result
  }
  let lost = project.flatMap { deck -> [Cue] in
   let kept = Set(decks.first { $0.id == deck.id }?.cues.map(\.id) ?? [])
   return deck.cues.filter { isProgrammed($0) && !kept.contains($0.id) }
  }
  return (decks, lost)
 }

 /// Whether the poll must rebuild the cue list.
 static func structureChanged(decks: [Deck], arena: [Deck], cues: [Cue], columns: [Cue]) -> Bool {
  if arena.map({ $0.id + "|" + $0.name }) != decks.map({ $0.id + "|" + $0.name }) { return true }
  if columns.map(\.id) != cues.map(\.id) { return true }
  return zip(cues, columns).contains { $0.renamed == false && $0.name != $1.name }
 }

 /// Arena shows "#" in a column name as the column number.
 static func columnName(_ name: String, index: Int) -> String {
  name.isEmpty ? "Column \(index)" : name.replacingOccurrences(of: "#", with: String(index))
 }

 static func layerName(_ name: String, index: Int) -> String {
  name.isEmpty ? "Layer \(index)" : name.replacingOccurrences(of: "#", with: String(index))
 }

 // MARK: Preview

 /// Groups the operator has placed come first, new groups follow in Arena's order.
 static func arranged(_ groups: [PreviewGroup], order: [String]) -> [PreviewGroup] {
  order.compactMap { id in groups.first { $0.id == id } } + groups.filter { !order.contains($0.id) }
 }
 static func moved(_ ids: [String], _ id: String, by step: Int) -> [String] {
  guard let from = ids.firstIndex(of: id), ids.indices.contains(from + step) else { return ids }
  var result = ids
  result.swapAt(from, from + step)
  return result
 }

 static let previewWidths = 40.0...320.0
 static let previewLabel = 34.0
 static let previewGap = 14.0
 static let previewRowGap = 4.0
 static let previewStrip = 10.0
 static let previewFooter = 30.0

 /// The largest thumbnail width at which every column fits. `clips` and `empty` count the rows of each column.
 static func fittedPreviewWidth(width: Double, height: Double, columns: [(clips: Int, empty: Int)]) -> Double {
  guard !columns.isEmpty else { return previewWidths.lowerBound }
  let count = Double(columns.count)
  var best = (width - (count - 1) * previewGap) / count - previewLabel
  for column in columns where column.clips > 0 {
   let rows = height - previewFooter - Double(column.empty) * (previewStrip + previewRowGap)
   best = min(best, (rows / Double(column.clips) - previewRowGap) * 16 / 9)
  }
  return max(previewWidths.lowerBound, min(previewWidths.upperBound, best.rounded(.down)))
 }

 // MARK: Actions

 /// The reason why an action cannot run, or nil. `layerCount` 0 means that Arena has not been read yet.
 static func problem(in a: CueAction, layerCount: Int, hasArenaHost: Bool) -> String? {
  guard a.delay.isFinite, (0...1800).contains(a.delay) else { return "Delay must be 0–1800 s." }
  guard a.value.isFinite else { return "The value is not a number." }
  if [.transition, .seek, .playback].contains(a.kind) {
   if a.layer < 1 { return "Choose a layer." }
   if layerCount > 0, a.layer > layerCount { return "Layer \(a.layer) does not exist in this composition." }
  }
  switch a.kind {
  case .transition: if !(0...10).contains(a.value) { return "Transition Time must be 0–10 s." }
  case .countdown: if !(0...1800).contains(a.value) { return "Countdown must be 0–1800 s." }
  case .seek: if !(0...1).contains(a.value) { return "Position must be 0–1." }
  case .playback: if ![0.0, 1.0, 2.0].contains(a.value) { return "Choose a direction." }
  case .osc:
   if !a.address.hasPrefix("/") || a.address.contains("\0") { return "The OSC address must start with “/”." }
   if (try? oscPacket(a.address, a.argumentType, a.argument)) == nil { return "“\(a.argument)” is not a valid \(a.argumentType) value." }
  }
  if [.osc, .seek, .playback].contains(a.kind) {
   guard let port = UInt16(a.port), port > 0 else { return "UDP port must be 1–65535." }
   if a.destination.isEmpty && !hasArenaHost { return "Enter an OSC host." }
  }
  return nil
 }

 /// Project files store 0 reverse, 1 forward, 2 pause. Arena 7 clients use 0 backward, 1 pause, 2 forward.
 static func playDirection(stored: Double, arena7Order: Bool) -> Int {
  let value = Int(stored)
  guard arena7Order else { return value }
  return value == 1 ? 2 : value == 2 ? 1 : value
 }

 // MARK: Master fade

 /// Level to return to after UNMUTE. If an earlier fade stopped halfway and Master is still
 /// where it stopped, the level from before that fade counts, not the halfway level.
 static func levelToRemember(current: Double, remembered: Double?, interruptedAt: Double?) -> Double {
  guard let remembered, let interruptedAt, abs(current - interruptedAt) <= remembered / 16 + 0.01 else { return current }
  return remembered
 }
}
