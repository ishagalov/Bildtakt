import Foundation

// Project file format. Every decoder accepts files written by older versions:
// a missing field takes its default instead of making the whole file unreadable.

struct Cue: Codable, Identifiable {
 var id: String
 var name: String
 var column: Int
 var notes = ""
 var follow: Double = 0
 var actions: [CueAction]? = nil
 var skip: Bool? = nil
 /// true: renamed in Bildtakt. false: follows the column name in Arena. nil: file from 0.4.0 or earlier.
 var renamed: Bool? = nil

 enum CodingKeys: String, CodingKey { case id, name, column, notes, follow, actions, skip, renamed }
}
extension Cue {
 init(from decoder: Decoder) throws {
  let c = try decoder.container(keyedBy: CodingKeys.self)
  id = try c.decode(String.self, forKey: .id)
  column = try c.decode(Int.self, forKey: .column)
  name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Column \(column)"
  notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
  let seconds = try c.decodeIfPresent(Double.self, forKey: .follow) ?? 0
  follow = seconds.isFinite ? max(0, min(seconds, ShowLogic.maximumFollow)) : 0
  actions = try c.decodeIfPresent([CueAction].self, forKey: .actions)
  skip = try c.decodeIfPresent(Bool.self, forKey: .skip)
  renamed = try c.decodeIfPresent(Bool.self, forKey: .renamed)
 }
}

struct Deck: Codable, Identifiable {
 var id: String
 var name: String
 var index: Int
 var cues: [Cue] = []

 enum CodingKeys: String, CodingKey { case id, name, index, cues }
}
extension Deck {
 init(from decoder: Decoder) throws {
  let c = try decoder.container(keyedBy: CodingKeys.self)
  id = try c.decode(String.self, forKey: .id)
  index = try c.decode(Int.self, forKey: .index)
  name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Deck \(index)"
  cues = try c.decodeIfPresent([Cue].self, forKey: .cues) ?? []
 }
}

/// One layer in the preview. `index` counts through the whole composition, as in Arena's REST addresses.
struct PreviewLayer: Equatable, Identifiable { var index: Int; var name: String; var hasEffects = false; var id: Int { index } }
/// A layer group in Arena, bottom layer first. Often one group is one projector.
struct PreviewGroup: Equatable, Identifiable { var id: String; var name: String; var hasEffects = false; var layers: [PreviewLayer] }

struct Position: Equatable { var deck: String; var cue: String; var label: String }

struct CueAction: Codable, Identifiable {
 /// The raw values are stored in project files. Never rename them; change only what the interface shows.
 enum Kind: String, Codable, CaseIterable {
  case transition = "Transition Time"
  case osc = "Send OSC"
  case countdown = "Countdown Timer"
  case seek = "Clip Transport — Seek"
  case playback = "Clip Playback — Direction"
 }
 var id = UUID()
 var kind: Kind = .transition
 var layer = 1
 var value = 0.0
 var delay = 0.0
 var address = "/composition/master"
 var destination = ""
 var port = "7000"
 var argumentType = "Float"
 var argument = "1"

 enum CodingKeys: String, CodingKey { case id, kind, layer, value, delay, address, destination, port, argumentType, argument }
}
extension CueAction {
 init(from decoder: Decoder) throws {
  self.init()
  let c = try decoder.container(keyedBy: CodingKeys.self)
  kind = try c.decode(Kind.self, forKey: .kind)
  id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
  layer = try c.decodeIfPresent(Int.self, forKey: .layer) ?? layer
  value = try c.decodeIfPresent(Double.self, forKey: .value) ?? value
  delay = try c.decodeIfPresent(Double.self, forKey: .delay) ?? delay
  address = try c.decodeIfPresent(String.self, forKey: .address) ?? address
  destination = try c.decodeIfPresent(String.self, forKey: .destination) ?? destination
  port = try c.decodeIfPresent(String.self, forKey: .port) ?? port
  argumentType = try c.decodeIfPresent(String.self, forKey: .argumentType) ?? argumentType
  argument = try c.decodeIfPresent(String.self, forKey: .argument) ?? argument
 }
}

struct Show: Codable {
 static let currentSchema = 2

 var decks: [Deck]
 var host: String
 var transitionDefaults: [String: Double]? = nil
 /// Layers whose transition was overridden by a cue when the file was saved. nil in files from 0.4.0 or earlier.
 var overridden: [String]? = nil
 var activeDeck: String? = nil
 /// Group IDs from left to right, if the operator rearranged the preview.
 var previewOrder: [String]? = nil
 var schemaVersion: Int? = Show.currentSchema

 static func read(_ data: Data) throws -> Show {
  let show = try JSONDecoder().decode(Show.self, from: data)
  if let version = show.schemaVersion, version > currentSchema { throw BildtaktError.newerProject }
  return show
 }
}

enum BildtaktError: LocalizedError, Equatable {
 case newerProject
 case compositionMismatch
 case compositionChanged
 case unstableComposition
 case unreadableResponse
 case http(Int)
 case suspended
 case unavailable(String)

 var errorDescription: String? {
  switch self {
  case .newerProject: return "This project was saved by a newer version of Bildtakt."
  case .compositionMismatch: return "A different composition is open in Arena. The project was kept unchanged."
  case .compositionChanged: return "The deck or columns changed in Arena. Check NEXT and try again."
  case .unstableComposition: return "Arena is still loading its composition."
  case .unreadableResponse: return "Arena sent a response Bildtakt cannot read."
  case .http(let code): return "Arena refused the request (HTTP \(code))."
  case .suspended: return "Arena is not running."
  case .unavailable(let reason): return reason
  }
 }
}
