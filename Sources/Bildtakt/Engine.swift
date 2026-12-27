import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor final class Engine: ObservableObject {
 static let standby = "__bildtakt_standby__"

 // MARK: State shown in the interface

 @Published var host: String { didSet { if oldValue != host { hostChanged() } } }
 @Published var oscPort: String
 @Published var decks: [Deck] = []
 @Published var chosen = ""
 @Published var selected: String?
 @Published var next: String?
 @Published var live: Position?
 @Published var status = "Waiting for Arena"
 /// A refused or failed command. Stays visible until the next accepted one.
 @Published var notice = ""
 @Published var actionMessage = ""
 @Published var online = false
 @Published var busy = false
 @Published var fading = false
 @Published var paused = false
 @Published var mismatch = false
 @Published var locked = false
 @Published var muted = false
 @Published var workspaceOpen = false { didSet { updateActivity() } }
 @Published var followDeadline: Date?
 @Published var countdownDeadline: Date?
 @Published var layerCount = 0
 @Published var occupiedLayers: [Int: [Int]] = [:]
 /// Layer groups in Arena's order. Empty if the composition has no groups.
 @Published var groups: [PreviewGroup] = []
 /// Clips and ungrouped layers with an active effect, as "layer-column" and "layer".
 @Published var effectMarks: Set<String> = []
 @Published var previewOrder: [String] = []
 @Published var speed: Double = 1
 /// Changes when the speed slider must return to the real value.
 @Published var speedReset = 0
 @Published var projectURL: URL?
 @Published var isDirty = false
 @Published var hasAutosave: Bool

 // MARK: Internal state

 private let connection: ArenaConnection
 private let defaults: UserDefaults
 private let recovery: RecoveryStore
 private var connectionEpoch = 0
 private var failures = 0
 /// Reading a large composition takes time. From this many seconds on, only the columns are read
 /// every second, and the whole composition only now and then or after a change.
 var lightPollingThreshold = 0.1
 private var readSeconds = 0.0
 private var columnSeconds = 0.0
 private var needsFullRead = true
 private var nextFullRead = ContinuousClock().now
 private var busyReason = ""
 private var localSuspended = false
 private var observers: [NSObjectProtocol] = []
 private var activity: NSObjectProtocol?
 private var pollTask: Task<Void, Never>?
 private var followTask: Task<Void, Never>?
 private var actionTasks: [Task<Void, Never>] = []
 private var autosaveTask: Task<Void, Never>?
 private var transitionDefaults: [String: Double] = [:]
 private var overridden: Set<String> = []
 /// Layers that were told to return to their own time, until Arena reports that time.
 private var restoring: Set<String> = []
 /// Layer IDs of the last snapshot, in Arena's order.
 private var layerKeys: [String] = []
 private var observedColumns: Set<String> = []
 private var feedbackArmed = false
 private var offlineNext: [String: String] = [:]
 private var thumbnailStamps: [String: String] = [:]
 private var thumbnailGeneration = UUID()
 private var previousMaster: Double?
 private var interruptedMaster: Double?
 private var clockStart: ContinuousClock.Instant?
 private var clockElapsed: Duration = .zero

 init(connection: ArenaConnection? = nil, defaults: UserDefaults = .standard, recovery: RecoveryStore = .standard) {
  self.connection = connection ?? ArenaConnection()
  self.defaults = defaults
  self.recovery = recovery
  host = defaults.string(forKey: "Bildtakt.connection.host") ?? "http://127.0.0.1:8080"
  oscPort = defaults.string(forKey: "Bildtakt.connection.oscPort") ?? "7000"
  hasAutosave = recovery.hasAutosave
 }

 var current: Deck? { decks.first { $0.id == chosen } }
 var arenaHost: String? { URL(string: host)?.host }
 var canGoBack: Bool { online && !busy && live?.deck == chosen }
 var isLocal: Bool { ["localhost", "127.0.0.1", "::1"].contains(arenaHost?.lowercased() ?? "") }
 /// While the operator types, a trigger must not move the editor to another cue.
 var isEditingText: Bool { NSApp?.keyWindow?.firstResponder is NSTextView }

 // MARK: Requests

 private func endpoint(_ path: String) throws -> URL {
  guard let url = URL(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/v1" + path) else { throw URLError(.badURL) }
  return url
 }
 private func checkAvailable() throws { if isLocal && localSuspended { throw BildtaktError.suspended } }
 private func send(_ path: String, method: String, json: [String: Any]? = nil) async throws {
  try checkAvailable()
  let body = try json.map { try JSONSerialization.data(withJSONObject: $0) }
  _ = try await connection.load(endpoint(path), method: method, body: body)
 }
 private func composition() async throws -> [String: Any] {
  try checkAvailable()
  let started = ContinuousClock().now
  let obj = try await connection.object(endpoint("/composition"))
  readSeconds = started.duration(to: ContinuousClock().now) / Duration.seconds(1)
  return obj
 }

 /// Makes sure that the cue's column is still where the last snapshot saw it, right before the trigger.
 /// Column IDs belong to one deck, so this also covers the deck. Only this column is read: the whole
 /// composition can be many megabytes and would delay GO.
 private func confirmColumn(_ cue: Cue, deck: String) async throws {
  try checkAvailable()
  if !cue.id.hasPrefix("index-") {
   do {
    let column = try await connection.object(endpoint("/composition/columns/\(cue.column)"))
    if let id = str(column["id"]) {
     guard id == cue.id else { throw BildtaktError.compositionChanged }
     return
    }
   } catch BildtaktError.http {
    // This Arena does not answer for a single column. Read the whole composition instead.
   }
  }
  let arena = try parse(try await composition())
  guard arena.activeID == deck, arena.columns.contains(where: { $0.id == cue.id && $0.column == cue.column }) else { throw BildtaktError.compositionChanged }
 }

 // MARK: Reading Arena's response

 private func str(_ value: Any?) -> String? {
  if let s = value as? String { return s }
  if let n = value as? NSNumber { return n.stringValue }
  if let d = value as? [String: Any] { return str(d["value"]) }
  return nil
 }
 private func number(_ value: Any?) -> Double? {
  guard let n = Double(str(value) ?? ""), n.isFinite else { return nil }
  return n
 }
 private func isActive(_ obj: [String: Any]) -> Bool { let v = str(obj["selected"])?.lowercased(); return v == "1" || v == "true" }
 private func layers(_ obj: [String: Any]) -> [[String: Any]] { obj["layers"] as? [[String: Any]] ?? [] }
 private func layerKey(_ layer: [String: Any], _ index: Int) -> String { str(layer["id"]) ?? "index-\(index)" }

 private func parse(_ obj: [String: Any]) throws -> (decks: [Deck], activeID: String, columns: [Cue]) {
  guard let raw = obj["decks"] as? [[String: Any]], !raw.isEmpty, let cols = obj["columns"] as? [[String: Any]],
        let active = raw.firstIndex(where: isActive) else { throw BildtaktError.unreadableResponse }
  let decks = raw.enumerated().map { i, d in Deck(id: str(d["id"]) ?? "index-\(i + 1)", name: str(d["name"]) ?? "Deck \(i + 1)", index: i + 1) }
  let columns = cols.enumerated().map { i, c in
   Cue(id: str(c["id"]) ?? "index-\(i + 1)", name: ShowLogic.columnName(str(c["name"]) ?? "", index: i + 1), column: i + 1, renamed: false)
  }
  return (decks, decks[active].id, columns)
 }

 /// Every clip, layer and group carries Arena's own Transform. It does not count as an effect.
 private func hasEffects(_ item: [String: Any]) -> Bool {
  let effects = (item["video"] as? [String: Any])?["effects"] as? [[String: Any]] ?? []
  return effects.contains { effect in
   let bypassed = str(effect["bypassed"])?.lowercased() ?? ""
   return str(effect["name"])?.lowercased() != "transform" && bypassed != "1" && bypassed != "true"
  }
 }

 private func readGroups(_ obj: [String: Any]) {
  let all = layers(obj).enumerated().map { i, layer in
   (id: layerKey(layer, i + 1), layer: PreviewLayer(index: i + 1, name: ShowLogic.layerName(str(layer["name"]) ?? "", index: i + 1), hasEffects: hasEffects(layer)))
  }
  var used: Set<String> = []
  var found: [PreviewGroup] = []
  for (i, group) in (obj["layergroups"] as? [[String: Any]] ?? []).enumerated() {
   let ids = Set((group["layers"] as? [[String: Any]] ?? []).compactMap { str($0["id"]) })
   let members = all.filter { ids.contains($0.id) }
   guard !members.isEmpty else { continue }
   used.formUnion(members.map(\.id))
   let name = str(group["name"]) ?? ""
   found.append(PreviewGroup(id: str(group["id"]) ?? "index-\(i + 1)", name: name.isEmpty ? "Group \(i + 1)" : name.replacingOccurrences(of: "#", with: String(i + 1)), hasEffects: hasEffects(group), layers: members.map(\.layer)))
  }
  let rest = all.filter { !used.contains($0.id) }
  if !found.isEmpty, !rest.isEmpty { found.append(PreviewGroup(id: "ungrouped", name: "No group", layers: rest.map(\.layer))) }
  if found != groups { groups = found }
 }
 var arrangedGroups: [PreviewGroup] { ShowLogic.arranged(groups, order: previewOrder) }
 func moveGroup(_ id: String, by step: Int) {
  guard !locked else { return }
  previewOrder = ShowLogic.moved(arrangedGroups.map(\.id), id, by: step)
  markDirty()
 }

 private func readClips(_ obj: [String: Any]) {
  readGroups(obj)
  var marks: Set<String> = []
  var occupied: [Int: [Int]] = [:]
  var stamps: [String: String] = [:]
  for (i, layer) in layers(obj).enumerated() {
   if hasEffects(layer) { marks.insert("\(i + 1)") }
   for (j, clip) in (layer["clips"] as? [[String: Any]] ?? []).enumerated() {
    guard let name = str(clip["name"]), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
    occupied[j + 1, default: []].append(i + 1)
    if hasEffects(clip) { marks.insert("\(i + 1)-\(j + 1)") }
    if let thumbnail = clip["thumbnail"] as? [String: Any], let stamp = str(thumbnail["last_update"]) {
     stamps["\(i + 1)-\(j + 1)"] = "\(str(clip["id"]) ?? "")-\(stamp)"
    }
   }
  }
  if marks != effectMarks { effectMarks = marks }
  if stamps != thumbnailStamps { thumbnailStamps = stamps }
  if occupied != occupiedLayers { thumbnailGeneration = UUID(); occupiedLayers = occupied }
 }
 func topOccupiedLayer(_ column: Int) -> Int? { occupiedLayers[column]?.max() }
 func thumbnail(_ column: Int, _ layer: Int) -> ThumbnailKey? {
  guard online, let url = try? endpoint("/composition/layers/\(layer)/clips/\(column)/thumbnail") else { return nil }
  return ThumbnailKey(url: url, stamp: thumbnailStamps["\(layer)-\(column)"] ?? "\(chosen)-\(thumbnailGeneration.uuidString)")
 }
 func image(_ key: ThumbnailKey) async -> NSImage? { await connection.image(key) }

 /// Remembers each layer's own transition time. Layers changed by a cue keep the time from before.
 private func captureDefaults(_ obj: [String: Any]) {
  layerKeys = layers(obj).enumerated().map { layerKey($0.element, $0.offset + 1) }
  for (i, layer) in layers(obj).enumerated() {
   let key = layerKeys[i]
   guard let transition = layer["transition"] as? [String: Any], let seconds = number(transition["duration"]) else { continue }
   guard overridden.contains(key), let own = transitionDefaults[key] else { transitionDefaults[key] = seconds; continue }
   if restoring.contains(key), abs(seconds - own) < 0.01 { restoring.remove(key); overridden.remove(key) }
  }
 }

 private func feedback(_ obj: [String: Any], deck: String, baseline: Bool = false) {
  readClips(obj)
  if let v = number(obj["speed"]), v != speed { speed = v }
  noteConnected(obj["columns"] as? [[String: Any]] ?? [], deck: deck, baseline: baseline)
  needsFullRead = false
  nextFullRead = ContinuousClock().now.advanced(by: .seconds(max(10, min(30, readSeconds * 20))))
 }

 /// Recognizes a column that was started in Arena itself.
 private func noteConnected(_ columns: [[String: Any]], deck: String, baseline: Bool = false) {
  let connected = Set(columns.compactMap { column -> String? in
   let value = str(column["connected"])?.lowercased() ?? ""
   return ["connected", "connected & previewing", "connected and previewing", "3", "4"].contains(value) ? str(column["id"]) : nil
  })
  let added = connected.subtracting(observedColumns)
  observedColumns = connected
  if baseline || !feedbackArmed { feedbackArmed = true; return }
  guard deck == chosen, added.count == 1, let id = added.first, let d = current, let cue = d.cues.first(where: { $0.id == id }), live?.cue != id else { return }
  stopFollow(); stopActions()
  live = Position(deck: deck, cue: id, label: "\(d.name) · \(cue.name)")
  next = ShowLogic.nextRunnable(after: id, in: d.cues)
  if !isEditingText { selected = next ?? id }
  notice = ""
  status = "Column started in Arena: \(cue.name)"
 }

 // MARK: Connection

 /// Reads only the columns of the current deck. False if the cue list no longer matches Arena.
 private func readColumns(_ cues: [Cue], epoch: Int) async throws -> Bool {
  let started = ContinuousClock().now
  let columns: [[String: Any]]
  do {
   let urls = try cues.map { try endpoint("/composition/columns/\($0.column)") }
   columns = try await connection.objects(urls) { !busy && epoch == connectionEpoch }
  } catch BildtaktError.http { return false }
  guard epoch == connectionEpoch, !busy else { throw CancellationError() }
  columnSeconds = started.duration(to: ContinuousClock().now) / Duration.seconds(1)
  for (cue, column) in zip(cues, columns) {
   guard str(column["id"]) == cue.id else { return false }
   if cue.renamed == false, ShowLogic.columnName(str(column["name"]) ?? "", index: cue.column) != cue.name { return false }
  }
  noteConnected(columns, deck: chosen)
  return true
 }

 func refresh() async throws {
  let epoch = connectionEpoch
  var obj = try await composition()
  if !online {
   let first = try parse(obj)
   try await Task.sleep(for: .milliseconds(350))
   obj = try await composition()
   let second = try parse(obj)
   guard first.activeID == second.activeID, !ShowLogic.structureChanged(decks: first.decks, arena: second.decks, cues: first.columns, columns: second.columns) else { throw BildtaktError.unstableComposition }
  }
  guard epoch == connectionEpoch else { throw CancellationError() }
  let arena = try parse(obj)
  if ShowLogic.isForeign(project: decks, arena: arena.decks) { mismatch = true; throw BildtaktError.compositionMismatch }
  mismatch = false
  let merged = ShowLogic.merge(project: decks, arena: arena.decks, activeID: arena.activeID, columns: arena.columns)
  if !merged.lost.isEmpty { keepCopy("\(merged.lost.count) programmed cue(s) no longer exist in Arena.") }
  let deckChanged = chosen != arena.activeID
  let reconnected = !online
  decks = merged.decks; chosen = arena.activeID
  captureDefaults(obj)
  thumbnailGeneration = UUID()
  feedback(obj, deck: arena.activeID, baseline: true)
  layerCount = layers(obj).count
  if reconnected { reconcileMute(obj) }
  let cues = current?.cues ?? []
  if deckChanged || reconnected { stopFollow(); stopActions() }
  if reconnected { live = nil }
  if deckChanged {
   let remembered = reconnected ? offlineNext[arena.activeID] : nil
   next = ShowLogic.isRunnable(remembered, in: cues) ? remembered : ShowLogic.firstRunnable(cues)
   selected = Self.standby
  } else {
   // A short connection loss must not move the show back to its first cue.
   if next != nil, !ShowLogic.isRunnable(next, in: cues) { next = ShowLogic.firstRunnable(cues) }
   if let s = selected, s != Self.standby, !cues.contains(where: { $0.id == s }) { selected = next ?? Self.standby }
   if selected == nil { selected = Self.standby }
  }
  offlineNext = [:]
 }

 func start() {
  watchLocalArena()
  paused = false
  guard pollTask == nil else { return }
  pollTask = Task { [weak self] in
   while !Task.isCancelled {
    guard let delay = await self?.poll() else { return }
    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
   }
  }
  updateActivity()
 }

 /// One polling step. Returns the pause before the next one, in seconds.
 func poll() async -> Int {
  if !(isLocal && localSuspended), !busy {
   let epoch = connectionEpoch
   do {
    if !online || decks.isEmpty { try await refresh() }
    else if readSeconds >= lightPollingThreshold, !needsFullRead, ContinuousClock().now < nextFullRead,
            let cues = current?.cues, !cues.isEmpty, !cues.contains(where: { $0.id.hasPrefix("index-") }) {
     if try await !readColumns(cues, epoch: epoch) { needsFullRead = true; try await refresh() }
    } else {
     let obj = try await composition()
     let arena = try parse(obj)
     guard epoch == connectionEpoch, !busy else { throw CancellationError() }
     if ShowLogic.structureChanged(decks: decks, arena: arena.decks, cues: current?.cues ?? [], columns: arena.columns) || arena.activeID != chosen { try await refresh() }
     else { captureDefaults(obj); feedback(obj, deck: arena.activeID) }
    }
    if epoch == connectionEpoch, !busy, !Task.isCancelled {
     if !online { status = next == nil ? "Connected" : "Connected — check NEXT before GO"; online = true }
     else if failures > 0 { status = "Connected" }
     failures = 0
    }
   } catch {
    if epoch == connectionEpoch, !busy, !Task.isCancelled {
     failures = min(4, failures + 1)
     if online && failures < 2 && !mismatch { status = "Arena is slow to respond — retrying" }
     else { loseConnection(mismatch ? error.localizedDescription : "Arena unavailable: \(error.localizedDescription)") }
    }
   }
  }
  if online {
   if failures > 0 { return 1 }
   return readSeconds < lightPollingThreshold ? 2 : max(1, min(5, Int((columnSeconds * 5).rounded(.up))))
  }
  return min(12, 2 * (1 << max(0, failures - 1)))
 }

 /// Reads Arena at once instead of waiting for the next poll.
 private func pollNow() {
  needsFullRead = true
  guard pollTask != nil else { return }
  pollTask?.cancel(); pollTask = nil; start()
 }

 private func loseConnection(_ message: String) {
  if online { online = false }
  stopFollow(); stopActions()
  feedbackArmed = false
  if !occupiedLayers.isEmpty { occupiedLayers = [:] }
  status = message
 }
 private func disconnect(_ message: String) {
  connectionEpoch += 1
  loseConnection(message)
  connection.cancelAll()
 }
 func stopPolling(_ message: String = "Disconnected") {
  pollTask?.cancel(); pollTask = nil
  disconnect(message)
  updateActivity()
 }
 /// Releases Arena completely, for example before quitting it. The show stays loaded.
 func pauseConnection() {
  guard !busy, !fading else { notice = "Not disconnected — \(busyText)"; return }
  stopPolling("Disconnected from Arena by operator"); paused = true
 }
 func resumeConnection() { localSuspended = false; failures = 0; start() }

 private func hostChanged() {
  connectionEpoch += 1
  online = false; mismatch = false
  stopFollow(); stopActions()
  live = nil; localSuspended = false; failures = 0
  muted = false; previousMaster = nil; interruptedMaster = nil
 }

 func applyConnection(host newHost: String, osc newPort: String) async throws {
  guard !busy, !fading else { throw BildtaktError.unavailable(busyText) }
  guard !locked else { throw BildtaktError.unavailable("Show Lock is on.") }
  guard !muted || !online else { throw BildtaktError.unavailable("Unmute Composition Master first.") }
  connectionEpoch += 1
  begin("connecting")
  defer { busy = false }
  if newHost != host { transitionDefaults = [:]; overridden = []; restoring = [] }
  host = newHost; oscPort = newPort; localSuspended = false; failures = 0
  defaults.set(newHost, forKey: "Bildtakt.connection.host")
  defaults.set(newPort, forKey: "Bildtakt.connection.oscPort")
  start()
  do { try await refresh(); online = true; status = "Connected" }
  catch { online = false; status = "Connection failed: \(error.localizedDescription)"; throw error }
 }

 func sync() {
  guard !busy else { notice = "Not synchronized — \(busyText)"; return }
  guard !locked else { notice = "Not synchronized — Show Lock is on"; return }
  localSuspended = false; failures = 0; connectionEpoch += 1
  begin("synchronizing"); notice = ""
  start()
  Task {
   defer { busy = false }
   do { try await refresh(); online = true; status = "Synchronized" }
   catch { loseConnection("Sync failed: \(error.localizedDescription)") }
  }
 }

 private func isArena(_ notification: Notification) -> Bool {
  guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return false }
  let name = (app.localizedName ?? "").lowercased()
  let bundle = (app.bundleIdentifier ?? "").lowercased()
  return name == "arena" || name.contains("resolume arena") || (bundle.contains("resolume") && bundle.contains("arena"))
 }
 private func watchLocalArena() {
  guard observers.isEmpty else { return }
  let center = NSWorkspace.shared.notificationCenter
  observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
   Task { @MainActor in
    guard let self, self.isLocal, self.isArena(notification) else { return }
    self.localSuspended = true
    self.disconnect("Arena has quit — waiting for it to start")
   }
  })
  observers.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] notification in
   Task { @MainActor in
    guard let self, self.isLocal, self.isArena(notification) else { return }
    self.localSuspended = false; self.failures = 0
    guard !self.paused, self.pollTask != nil else { return }
    self.pollTask?.cancel(); self.pollTask = nil; self.start()
   }
  })
 }

 /// Keeps macOS from slowing down Auto Follow or dimming the screen while a workspace is in use.
 private func updateActivity() {
  if workspaceOpen && pollTask != nil {
   if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Show control") }
  } else if let running = activity {
   ProcessInfo.processInfo.endActivity(running); activity = nil
  }
 }

 // MARK: Playback

 private var busyText: String { fading ? "Master is fading" : busyReason.isEmpty ? "another command is running" : busyReason }
 private func begin(_ reason: String) { busyReason = reason; busy = true }
 /// Says why a command was not sent instead of ignoring it silently.
 private func canSend(_ command: String) -> Bool {
  if !online { notice = "\(command) not sent — Arena is offline"; return false }
  if busy { notice = "\(command) not sent — \(busyText)"; return false }
  return true
 }
 func actionProblem(_ a: CueAction) -> String? { ShowLogic.problem(in: a, layerCount: layerCount, hasArenaHost: arenaHost != nil) }

 func go() {
  guard let next else { notice = "End of deck — nothing to trigger"; return }
  fire(next)
 }

 func fire(_ id: String?) {
  if id == Self.standby { resetToStandby(); return }
  guard let d = current, let id, let cue = d.cues.first(where: { $0.id == id }), canSend("Cue") else { return }
  if let problem = (cue.actions ?? []).compactMap(actionProblem).first {
   stopFollow()
   notice = "“\(cue.name)” not sent — \(problem)"
   return
  }
  stopFollow(); stopActions(); connectionEpoch += 1
  begin("a cue is being sent"); notice = ""
  Task {
   defer { busy = false }
   var sent = false
   do {
    let pressed = ContinuousClock().now
    try await confirmColumn(cue, deck: d.id)
    let startsShow = next == cue.id && live == nil && cue.id == ShowLogic.firstRunnable(d.cues)
    try await prepareTransitions(cue)
    sent = true
    try await send("/composition/columns/\(cue.column)/connect", method: "POST")
    let taken = pressed.duration(to: ContinuousClock().now) / Duration.milliseconds(1)
    live = Position(deck: d.id, cue: cue.id, label: "\(d.name) · \(cue.name)")
    next = ShowLogic.nextRunnable(after: id, in: current?.cues ?? d.cues)
    if !isEditingText { selected = next ?? id }
    status = "Trigger accepted in \(Int(taken.rounded())) ms — output not verified"
    if startsShow && clockStart == nil && clockElapsed == .zero { startClock() }
    feedbackArmed = false
    scheduleActions(cue, deck: d.id)
    scheduleFollow(cue, deck: d.id)
   } catch {
    // The next poll decides whether Arena is really gone. If the column did start, it is recognized there.
    notice = sent ? "Trigger uncertain — check Arena. NEXT was not moved. \(error.localizedDescription)" : "“\(cue.name)” not sent — \(error.localizedDescription)"
    if (error as? BildtaktError) == .compositionChanged { pollNow() }
   }
  }
 }

 private func scheduleFollow(_ cue: Cue, deck: String) {
  guard cue.follow > 0, let nextID = next else { return }
  followDeadline = Date().addingTimeInterval(cue.follow)
  followTask = Task {
   do {
    try await Task.sleep(for: .seconds(cue.follow))
    while busy { try await Task.sleep(for: .milliseconds(25)) }
    guard !Task.isCancelled, online, chosen == deck, next == nextID else { return }
    fire(nextID)
   } catch {}
  }
 }

 func back() {
  guard let l = live else { notice = "BACK: nothing is live"; return }
  guard let d = current, l.deck == d.id else { notice = "BACK works in the deck that holds LIVE"; return }
  if let previous = ShowLogic.previousRunnable(before: l.cue, in: d.cues) { fire(previous) } else { resetToStandby() }
 }

 func resetToStandby() {
  guard let d = current, canSend("Cue 000") else { return }
  stopFollow(); stopActions(); connectionEpoch += 1
  begin("clips are being cleared"); notice = ""
  Task {
   defer { busy = false }
   do {
    try await send("/composition/disconnect-all", method: "POST")
    live = nil; feedbackArmed = false
    next = ShowLogic.firstRunnable(d.cues)
    if !isEditingText { selected = Self.standby }
    status = "Standby — waiting for first GO"
   } catch { notice = "Standby reset uncertain — check Arena" }
  }
 }

 /// Auto Follow keeps running on purpose.
 func clearAll() {
  guard canSend("CLEAR ALL") else { return }
  stopActions(); connectionEpoch += 1
  begin("clips are being cleared"); notice = ""
  Task {
   defer { busy = false }
   do {
    try await send("/composition/disconnect-all", method: "POST")
    live = nil; feedbackArmed = false; status = "All layers disconnected"
   } catch { notice = "Clear All uncertain — check Arena" }
  }
 }

 func switchDeck(_ id: String) {
  guard id != chosen, let target = decks.first(where: { $0.id == id }) else { return }
  guard online else { showDeckOffline(target); return }
  guard canSend("Deck") else { return }
  stopFollow(); stopActions(); connectionEpoch += 1
  begin("the deck is changing"); notice = ""
  Task {
   defer { busy = false }
   do {
    try await send("/composition/decks/\(target.index)/select", method: "POST")
    var confirmed = false
    for _ in 0..<20 {
     if try parse(await composition()).activeID == id { confirmed = true; break }
     try await Task.sleep(for: .milliseconds(150))
    }
    guard confirmed else { throw URLError(.timedOut) }
    try await refresh()
    guard chosen == id else { throw BildtaktError.compositionChanged }
    next = ShowLogic.firstRunnable(current?.cues ?? [])
    selected = next ?? Self.standby
    status = "Deck ready — waiting for GO"
   } catch { loseConnection("Deck switch uncertain: \(error.localizedDescription)") }
  }
 }
 /// Offline, a deck is only shown. Arena's own deck and its NEXT return with the connection.
 private func showDeckOffline(_ target: Deck) {
  guard !busy else { return }
  offlineNext[chosen] = next
  chosen = target.id
  next = offlineNext[target.id] ?? ShowLogic.firstRunnable(target.cues)
  selected = Self.standby
 }

 func stopFollow() { followTask?.cancel(); followTask = nil; if followDeadline != nil { followDeadline = nil } }
 func cancelFollow() { stopFollow(); status = "Auto Follow cancelled" }
 func moveSelection(_ delta: Int) {
  guard let d = current else { return }
  let ids = [Self.standby] + d.cues.map(\.id)
  let i = ids.firstIndex(of: selected ?? Self.standby) ?? 0
  selected = ids[max(0, min(ids.count - 1, i + delta))]
 }

 // MARK: Cue actions

 func stopActions() {
  actionTasks.forEach { $0.cancel() }; actionTasks.removeAll()
  if countdownDeadline != nil { countdownDeadline = nil }
  if !actionMessage.isEmpty { actionMessage = "" }
 }

 private func setTransition(layer: Int, seconds: Double) async throws {
  try await send("/composition/layers/\(layer)", method: "PUT", json: ["transition": ["duration": ["value": seconds]]])
 }

 /// Sets this cue's transition times and returns other changed layers to their own time.
 private func prepareTransitions(_ cue: Cue) async throws {
  for (i, key) in layerKeys.enumerated() {
   if let a = (cue.actions ?? []).last(where: { $0.kind == .transition && $0.delay == 0 && $0.layer == i + 1 }) {
    guard transitionDefaults[key] != nil else { throw BildtaktError.unreadableResponse }
    overridden.insert(key); restoring.remove(key)
    try await setTransition(layer: i + 1, seconds: a.value)
   } else if overridden.contains(key), let seconds = transitionDefaults[key] {
    try await setTransition(layer: i + 1, seconds: seconds)
    restoring.insert(key)
   }
  }
 }

 private func scheduleActions(_ cue: Cue, deck: String) {
  let start = ContinuousClock().now
  for a in cue.actions ?? [] where !(a.kind == .transition && a.delay == 0) {
   actionTasks.append(Task {
    do {
     try await ContinuousClock().sleep(until: start.advanced(by: .seconds(a.delay)))
     guard !Task.isCancelled, online, chosen == deck, live?.cue == cue.id else { return }
     try await run(a, column: cue.column)
    } catch { if !Task.isCancelled { actionMessage = "Action failed: \(a.kind.rawValue) — \(error.localizedDescription)" } }
   })
  }
 }

 private func run(_ a: CueAction, column: Int) async throws {
  let clip = "/composition/layers/\(a.layer)/clips/\(column)/transport/position"
  switch a.kind {
  case .transition:
   let obj = try await composition()
   captureDefaults(obj)
   let all = layers(obj)
   guard all.indices.contains(a.layer - 1) else { throw URLError(.badURL) }
   let key = layerKey(all[a.layer - 1], a.layer)
   guard transitionDefaults[key] != nil else { throw BildtaktError.unreadableResponse }
   overridden.insert(key); restoring.remove(key)
   try await setTransition(layer: a.layer, seconds: a.value)
  case .countdown: countdownDeadline = Date().addingTimeInterval(a.value)
  case .osc: try sendOSC(a, address: a.address.replacingOccurrences(of: "{layer}", with: String(a.layer)), type: a.argumentType, value: a.argument)
  case .seek: try sendOSC(a, address: clip, type: "Float", value: String(a.value))
  case .playback:
   let direction = ShowLogic.playDirection(stored: a.value, arena7Order: defaults.string(forKey: "Bildtakt.clipDirectionOrder") != "legacy")
   try sendOSC(a, address: clip + "/behaviour/playdirection", type: "Int", value: String(direction))
  }
 }

 private func sendOSC(_ a: CueAction, address: String, type: String, value: String) throws {
  guard let target = a.destination.isEmpty ? arenaHost : a.destination, let port = UInt16(a.port) else { throw URLError(.badURL) }
  let pulse = type == "Pulse"
  let first = try oscPacket(address, pulse ? "Int" : type, pulse ? "1" : value)
  let second = try pulse ? oscPacket(address, "Int", "0") : nil
  try sendOSCPackets(first, then: second, host: target, port: port) { [weak self] message in
   Task { @MainActor in self?.actionMessage = "OSC send failed: \(message)" }
  }
 }

 // MARK: Global controls

 func globalDirection(_ direction: Int) {
  guard canSend("Global transport") else { return }
  let key = direction == 0 ? "backward" : direction == 2 ? "pause" : "forward"
  let address = defaults.string(forKey: "Bildtakt.transport.\(key).address") ?? transportAddress(key)
  let type = defaults.string(forKey: "Bildtakt.transport.\(key).type") ?? "None"
  let value = defaults.string(forKey: "Bildtakt.transport.\(key).value") ?? "1"
  var a = CueAction()
  a.port = oscPort
  do {
   guard address.hasPrefix("/"), !address.contains("\0") else { throw URLError(.badURL) }
   try sendOSC(a, address: address, type: type, value: value)
   status = "OSC sent: \(address) (unconfirmed)"
  } catch { notice = "Global transport failed: \(error.localizedDescription)" }
 }

 func setSpeed(_ value: Double) {
  guard value.isFinite, (0...10).contains(value), canSend("Master Speed") else { speedReset += 1; return }
  connectionEpoch += 1
  begin("Master Speed is changing"); notice = ""
  Task {
   defer { busy = false; speedReset += 1 }
   do {
    try await send("/composition", method: "PUT", json: ["speed": ["value": value]])
    speed = number(try await composition()["speed"]) ?? speed
   } catch { notice = "Speed change failed: \(error.localizedDescription)" }
  }
 }

 private struct StoredLevel: Codable { var host: String; var level: Double }
 private let storedLevelKey = "Bildtakt.master.beforeMute"
 private func storeLevel(_ level: Double?) {
  if let level, let data = try? JSONEncoder().encode(StoredLevel(host: host, level: level)) { defaults.set(data, forKey: storedLevelKey) }
  else { defaults.removeObject(forKey: storedLevelKey) }
 }
 /// After a restart or reconnect: if Master is still at the zero that Bildtakt set, UNMUTE can restore it.
 private func reconcileMute(_ obj: [String: Any]) {
  guard !fading, let master = number(obj["master"]) else { return }
  if master > 0.001 {
   if muted { muted = false; previousMaster = nil; storeLevel(nil) }
   return
  }
  guard !muted, let data = defaults.data(forKey: storedLevelKey), let stored = try? JSONDecoder().decode(StoredLevel.self, from: data), stored.host == host else { return }
  previousMaster = stored.level; muted = true
  notice = "Composition Master is still muted. UNMUTE restores \(Int((stored.level * 100).rounded()))%."
 }

 /// The fade does not block cues: GO works while Master is moving.
 func muteToggle() {
  guard online else { notice = "MUTE not sent — Arena is offline"; return }
  guard !fading else { notice = "MUTE not sent — Master is fading"; return }
  guard !busy else { notice = "MUTE not sent — \(busyText)"; return }
  fading = true; notice = ""
  let muting = !muted
  Task {
   defer { fading = false }
   var reached: Double?
   do {
    guard let master = number(try await composition()["master"]), (0...1).contains(master) else { throw BildtaktError.unreadableResponse }
    reached = master
    if muting {
     previousMaster = ShowLogic.levelToRemember(current: master, remembered: previousMaster, interruptedAt: interruptedMaster)
     storeLevel(previousMaster)
    }
    let target = muting ? 0 : (previousMaster ?? master)
    let clock = ContinuousClock(), start = clock.now
    for step in 1...16 {
     try await clock.sleep(until: start.advanced(by: .seconds(0.05 * Double(step))))
     let value = step == 16 ? target : master + (target - master) * Double(step) / 16
     try await send("/composition", method: "PUT", json: ["master": ["value": value]])
     reached = value
    }
    interruptedMaster = nil
    if !muting { previousMaster = nil; storeLevel(nil) }
    muted = muting
    status = muting ? "Master muted" : "Master restored"
   } catch {
    if muting { interruptedMaster = reached }
    notice = muting ? "Mute interrupted — check Master in Arena" : "Restore interrupted — press UNMUTE again"
   }
  }
 }

 // MARK: Show clock

 var clockRunning: Bool { clockStart != nil }
 private func startClock() { objectWillChange.send(); clockStart = ContinuousClock().now }
 func pauseResume() {
  if let start = clockStart { objectWillChange.send(); clockElapsed += start.duration(to: ContinuousClock().now); clockStart = nil } else { startClock() }
 }
 func resetClock() { objectWillChange.send(); clockStart = nil; clockElapsed = .zero }
 func clockText() -> String {
  let total = clockElapsed + (clockStart.map { $0.duration(to: ContinuousClock().now) } ?? .zero)
  let t = max(0, Int(total.components.seconds))
  return String(format: "%02d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
 }

 // MARK: Editing

 func edit(_ cueID: String, _ change: (inout Cue) -> Void) {
  guard !locked, let di = decks.firstIndex(where: { $0.id == chosen }), let ci = decks[di].cues.firstIndex(where: { $0.id == cueID }) else { return }
  change(&decks[di].cues[ci])
  if next == cueID, decks[di].cues[ci].skip == true { stopFollow(); next = ShowLogic.nextRunnable(after: cueID, in: decks[di].cues) }
  markDirty()
 }
 private func markDirty() {
  isDirty = true
  autosaveTask?.cancel()
  autosaveTask = Task {
   do { try await Task.sleep(for: .seconds(2)) } catch { return }
   guard isDirty else { return }
   do { try recovery.writeAutosave(show); hasAutosave = true } catch { notice = "Safety copy failed: \(error.localizedDescription)" }
  }
 }
 private func markClean() {
  autosaveTask?.cancel(); autosaveTask = nil
  isDirty = false
  recovery.removeAutosave(); hasAutosave = false
 }
 private func keepCopy(_ reason: String) {
  do { let url = try recovery.writeCopy(show); notice = "\(reason) Copy kept: \(url.lastPathComponent)" }
  catch { notice = "\(reason) The safety copy failed: \(error.localizedDescription)" }
 }

 // MARK: Project files

 var show: Show {
  Show(decks: decks, host: host, transitionDefaults: transitionDefaults, overridden: overridden.sorted(), activeDeck: chosen.isEmpty ? nil : chosen, previewOrder: previewOrder.isEmpty ? nil : previewOrder)
 }
 var projectName: String { (projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled") + (isDirty ? " — edited" : "") }
 private var projectType: UTType { UTType(filenameExtension: "bildtakt") ?? .json }

 func load(_ show: Show, from url: URL?) {
  connectionEpoch += 1
  stopFollow(); stopActions()
  decks = show.decks
  transitionDefaults = show.transitionDefaults ?? [:]
  // Files from 0.4.0 or earlier do not say which layers were changed, so all are restored once.
  overridden = Set(show.overridden ?? Array(transitionDefaults.keys))
  restoring = []
  previewOrder = show.previewOrder ?? []
  groups = []; effectMarks = []
  resetClock()
  chosen = decks.first { $0.id == show.activeDeck }?.id ?? decks.first?.id ?? ""
  next = ShowLogic.firstRunnable(current?.cues ?? [])
  selected = Self.standby
  live = nil; online = false; mismatch = false; feedbackArmed = false
  occupiedLayers = [:]; offlineNext = [:]
  localSuspended = false; failures = 0
  projectURL = url
  notice = ""
  status = "Project loaded — waiting for Arena"
 }

 private func canReplaceShow() -> Bool {
  if locked { notice = "Show Lock is on"; return false }
  if busy || fading { notice = "Wait — \(busyText)"; return false }
  if muted && online { notice = "Unmute Composition Master first"; return false }
  return confirmUnsaved("Save changes before replacing this show?")
 }

 @discardableResult func openProject() -> Bool {
  guard canReplaceShow() else { return false }
  let panel = NSOpenPanel()
  panel.allowedContentTypes = [projectType]
  panel.allowsMultipleSelection = false
  guard panel.runModal() == .OK, let url = panel.url else { return false }
  do {
   let show = try Show.read(Data(contentsOf: url))
   guard !busy, !fading else { notice = "Not opened — \(busyText)"; return false }
   if show.host != host {
    let alert = NSAlert()
    alert.messageText = "Use the Arena address from this project?"
    alert.informativeText = "Project: \(show.host)\nCurrent: \(host)"
    alert.addButton(withTitle: "Keep Current")
    alert.addButton(withTitle: "Use Project Address")
    if alert.runModal() == .alertSecondButtonReturn { host = show.host }
   }
   markClean()
   load(show, from: url)
   return true
  } catch { notice = "Open failed: \(error.localizedDescription)"; return false }
 }

 func restoreAutosave() {
  guard !busy else { return }
  do {
   load(try Show.read(Data(contentsOf: recovery.autosave)), from: nil)
   isDirty = true; workspaceOpen = true
   status = "Unsaved work restored — save it as a project"
  } catch { notice = "Restore failed: \(error.localizedDescription)" }
 }

 /// Starts again from the composition that is open in Arena.
 func newFromArena() {
  guard canReplaceShow() else { return }
  markClean()
  load(Show(decks: [], host: host), from: nil)
  workspaceOpen = true
  sync()
 }

 @discardableResult func save(as newFile: Bool = false) -> Bool {
  var target = newFile ? nil : projectURL
  if target == nil {
   let panel = NSSavePanel()
   panel.allowedContentTypes = [projectType]
   panel.nameFieldStringValue = projectURL?.lastPathComponent ?? "Show.bildtakt"
   guard panel.runModal() == .OK, let url = panel.url else { return false }
   target = url
  }
  guard let target else { return false }
  do {
   try JSONEncoder().encode(show).write(to: target, options: .atomic)
   projectURL = target; markClean(); notice = ""; status = "Saved \(target.lastPathComponent)"
   return true
  } catch { notice = "Save failed: \(error.localizedDescription)"; return false }
 }

 private func confirmUnsaved(_ question: String) -> Bool {
  guard isDirty else { return true }
  let alert = NSAlert()
  alert.messageText = question
  alert.addButton(withTitle: "Save")
  alert.addButton(withTitle: "Cancel")
  alert.addButton(withTitle: "Don’t Save")
  switch alert.runModal() {
  case .alertFirstButtonReturn: return save()
  case .alertThirdButtonReturn: return true
  default: return false
  }
 }

 func confirmQuit() -> Bool {
  var warnings: [String] = []
  if locked { warnings.append("Show Lock is on.") }
  if followDeadline != nil { warnings.append("Auto Follow is running and will stop.") }
  if muted || fading { warnings.append("Composition Master is muted and stays muted in Arena.") }
  if !warnings.isEmpty {
   let alert = NSAlert()
   alert.alertStyle = .warning
   alert.messageText = "Quit Bildtakt?"
   alert.informativeText = warnings.joined(separator: "\n")
   alert.addButton(withTitle: "Cancel")
   alert.addButton(withTitle: "Quit")
   guard alert.runModal() == .alertSecondButtonReturn else { return false }
  }
  guard confirmUnsaved("Save changes before quitting?") else { return false }
  if isDirty { markClean() }
  stopPolling()
  return true
 }
}

func transportAddress(_ key: String) -> String { key == "backward" ? "/composition/backwards" : key == "pause" ? "/composition/paused" : "/composition/forwards" }
func speedAtPosition(_ p: Double) -> Double { p <= 35 ? p / 35 : p <= 65 ? 1 + (p - 35) / 30 : 2 + (p - 65) * 8 / 35 }
func speedPosition(_ s: Double) -> Double { let v = min(10, max(0, s)); return v <= 1 ? v * 35 : v <= 2 ? 35 + (v - 1) * 30 : 65 + (v - 2) * 35 / 8 }
