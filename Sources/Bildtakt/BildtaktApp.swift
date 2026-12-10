import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Network

struct Cue: Codable, Identifiable { var id: String; var name: String; var column: Int; var notes = ""; var follow: Double = 0; var actions: [CueAction]? = nil; var skip: Bool? = nil }
struct Deck: Codable, Identifiable { var id: String; var name: String; var index: Int; var cues: [Cue] = [] }
struct Position: Equatable { var deck: String; var cue: String; var label: String }
struct Show: Codable { var decks: [Deck]; var host: String; var transitionDefaults: [String:Double]? = nil }
@MainActor final class Engine: ObservableObject {
 @Published var host = UserDefaults.standard.string(forKey:"Bildtakt.connection.host") ?? "http://127.0.0.1:8080" { didSet { if oldValue != host { connectionEpoch += 1; online = false; stopFollow(); stopActions(); live = nil; localSuspended = false; failures = 0 } } }
 @Published var decks: [Deck] = []
 @Published var chosen = ""
 @Published var selected: String? = nil
 @Published var next: String? = nil
 @Published var live: Position? = nil
 @Published var status = "Waiting for Arena"
 @Published var online = false
 @Published var busy = false
 private var polling = false
 private var failures = 0
 private var localTerminationObserver: NSObjectProtocol?
 private var localLaunchObserver: NSObjectProtocol?
 private var localSuspended = false
 private let session: URLSession = {
  let config = URLSessionConfiguration.ephemeral
  config.timeoutIntervalForRequest = 2
  config.timeoutIntervalForResource = 3
  config.httpMaximumConnectionsPerHost = 2
  config.waitsForConnectivity = false
  return URLSession(configuration: config)
 }()
 var isLocal: Bool { ["localhost", "127.0.0.1", "::1"].contains(URL(string:host)?.host?.lowercased() ?? "") }
 func arenaApplication(_ notification: Notification) -> Bool {
  guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return false }
  let name = (app.localizedName ?? "").lowercased()
  let bundle = (app.bundleIdentifier ?? "").lowercased()
  return name == "arena" || name.contains("resolume arena") || (bundle.contains("resolume") && bundle.contains("arena"))
 }
 func disconnect() {
  connectionEpoch += 1; online = false; stopFollow(); stopActions(); feedbackArmed = false
  occupiedLayers = [:]; status = "Arena disconnected — playback state unknown"
 }
 func stopPolling() { pollTask?.cancel(); pollTask = nil; disconnect(); session.getAllTasks { tasks in tasks.forEach { $0.cancel() } } }
 func applyConnection(host newHost:String, osc newPort:String) async throws {
  guard !busy,!locked,!muted else { throw URLError(.resourceUnavailable) }
  connectionEpoch += 1; busy = true
  defer { busy = false }
  host = newHost; oscPort = newPort; localSuspended = false; failures = 0
  UserDefaults.standard.set(newHost,forKey:"Bildtakt.connection.host")
  UserDefaults.standard.set(newPort,forKey:"Bildtakt.connection.oscPort")
  do { try await refresh(); online = true; status = "Connected" }
  catch { online = false; status = "Connection failed: \(error.localizedDescription)"; throw error }
 }
 func watchLocalArena() {
  guard localTerminationObserver == nil else { return }
  let center = NSWorkspace.shared.notificationCenter
  localTerminationObserver = center.addObserver(forName:NSWorkspace.didTerminateApplicationNotification,object:nil,queue:.main) { [weak self] notification in
   Task { @MainActor in guard let self, self.isLocal, self.arenaApplication(notification) else { return }; self.localSuspended = true; self.disconnect() }
  }
  localLaunchObserver = center.addObserver(forName:NSWorkspace.didLaunchApplicationNotification,object:nil,queue:.main) { [weak self] notification in
   Task { @MainActor in guard let self, self.isLocal, self.arenaApplication(notification) else { return }; self.localSuspended = false; self.failures = 0 }
  }
 }
 func resumeConnection() { localSuspended = false; failures = 0; start() }

 private var connectionEpoch = 0
 static let standby = "__bildtakt_standby__"
 @Published var locked = false
 @Published var muted = false
 @Published var followDeadline: Date?
 @Published var layerCount = 0
 @Published var occupiedLayers: [Int:[Int]] = [:]
 func updateOccupancy(_ obj: [String:Any]) {
  var result: [Int:[Int]] = [:]
  for (i,layer) in (obj["layers"] as? [[String:Any]] ?? []).enumerated() {
   for (j,clip) in (layer["clips"] as? [[String:Any]] ?? []).enumerated() {
    if let name = str(clip["name"]), !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { result[j+1,default:[]].append(i+1) }
   }
  }
  if result != occupiedLayers { occupiedLayers = result; thumbnailGeneration = UUID() }
 }
 func topOccupiedLayer(_ column:Int) -> Int? { occupiedLayers[column]?.max() }
 @Published var speed: Double = 1
 @Published var oscPort = UserDefaults.standard.string(forKey:"Bildtakt.connection.oscPort") ?? "7000"
 @Published var showStarted: Date?
 @Published var elapsed: TimeInterval = 0
 private var transitionDefaults: [String:Double] = [:]
 private var overridden: Set<String> = []
 private var observedColumns: Set<String> = []
 private var feedbackArmed = false
 func pauseResume() { if let start = showStarted { elapsed += Date().timeIntervalSince(start); showStarted = nil } else { showStarted = Date() } }
 func resetClock() { showStarted = nil; elapsed = 0 }
 func clockText(_ date: Date) -> String { let t = Int(max(0,elapsed + (showStarted.map { date.timeIntervalSince($0) } ?? 0))); return String(format:"%02d:%02d:%02d",t/3600,t/60%60,t%60) }
 func setSpeed(_ value: Double) { guard online,!busy,value.isFinite,(0...10).contains(value) else { return }; connectionEpoch += 1; busy = true; Task { defer { busy = false }; do { let body = try JSONSerialization.data(withJSONObject:["speed":["value":value]]); _ = try await request("/composition",method:"PUT",body:body); speed = Double(str(try object(await request("/composition"))["speed"]) ?? "") ?? speed } catch { status = "Speed change failed: \(error.localizedDescription)" } } }
 func globalDirection(_ direction: Int) { guard online,!busy else { return }; let key = direction == 0 ? "backward" : direction == 2 ? "pause" : "forward"; let defaults = UserDefaults.standard; let address = defaults.string(forKey:"Bildtakt.transport."+key+".address") ?? transportAddress(key); let type = defaults.string(forKey:"Bildtakt.transport."+key+".type") ?? "None"; let value = defaults.string(forKey:"Bildtakt.transport."+key+".value") ?? "1"; var a = CueAction(); a.port = oscPort; do { guard address.hasPrefix("/"), !address.contains("\0") else { throw URLError(.badURL) }; if type == "Pulse" { try sendOSCPulse(a,address:address) } else { try sendOSC(a,address:address,type:type,value:value) }; status = "OSC sent: \(address) \(value) (unconfirmed)" } catch { status = "Global transport failed: \(error.localizedDescription)" } }
 func captureDefaults(_ obj: [String:Any]) { for (i,l) in (obj["layers"] as? [[String:Any]] ?? []).enumerated() { let key = str(l["id"]) ?? "index-\(i+1)"; if transitionDefaults[key] == nil, let tr = l["transition"] as? [String:Any], let v = Double(str(tr["duration"]) ?? ""),v.isFinite { transitionDefaults[key] = v } } }
 func feedback(_ obj: [String:Any], deck: String, baseline: Bool = false) {
  updateOccupancy(obj)
  if let v = Double(str(obj["speed"]) ?? ""),v.isFinite { speed = v }
  let cols = obj["columns"] as? [[String:Any]] ?? []
  let connected = Set(cols.compactMap { c -> String? in
   let p = c["connected"] as? [String:Any]; let value = str(p?["value"])?.lowercased() ?? ""
   if ["connected","connected & previewing","connected and previewing","3","4"].contains(value) { return str(c["id"]) }; return nil
  })
  let added = connected.subtracting(observedColumns); observedColumns = connected
  if baseline || !feedbackArmed { feedbackArmed = true; return }
  guard deck == chosen,added.count == 1,let id = added.first,let d = current,let c = d.cues.first(where: {$0.id == id}),live?.cue != id else { return }
  stopFollow(); stopActions(); live = Position(deck:deck,cue:id,label:"\(d.name) · \(c.name)"); next = d.cues.drop(while:{$0.id != id}).dropFirst().first(where:{$0.skip != true})?.id; selected = next ?? id; status = "External column detected"
 }

 @Published var countdownDeadline: Date?
 private var actionTasks: [Task<Void,Never>] = []
 @Published var actionMessage = ""
 @Published var thumbnailGeneration = UUID()
 private var previousMaster: Double?
 private var followTask: Task<Void,Never>?
 private var pollTask: Task<Void,Never>?
 var current: Deck? { decks.first { $0.id == chosen } }
 func request(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
  guard let url = URL(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/v1" + path) else { throw URLError(.badURL) }
  var req = URLRequest(url: url, timeoutInterval: 3); req.httpMethod = method; req.httpBody = body; if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
  try Task.checkCancellation()
  guard !(isLocal && localSuspended) else { throw URLError(.notConnectedToInternet) }
  let (data,response) = try await session.data(for: req)
  try Task.checkCancellation()
  guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }; return data
 }
 func object(_ data: Data) throws -> [String:Any] { guard let obj = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw URLError(.cannotParseResponse) }; return obj }
 func str(_ value: Any?) -> String? { if let s = value as? String { return s }; if let n = value as? NSNumber { return n.stringValue }; if let d = value as? [String:Any] { return str(d["value"]) }; return nil }
 func active(_ obj: [String:Any]) -> Bool { let v = str(obj["selected"])?.lowercased(); return v == "1" || v == "true" }
 func parse(_ obj: [String:Any]) throws -> ([Deck],String,[Cue]) {
  guard let raw = obj["decks"] as? [[String:Any]], !raw.isEmpty, let cols = obj["columns"] as? [[String:Any]] else { throw URLError(.cannotParseResponse) }
  let ds = raw.enumerated().map { i,d in Deck(id: str(d["id"]) ?? "index-\(i+1)", name: str(d["name"]) ?? "Deck \(i+1)", index:i+1) }
  guard let idx = raw.firstIndex(where: active) else { throw URLError(.cannotParseResponse) }
  let cs = cols.enumerated().map { i,c in Cue(id:str(c["id"]) ?? "index-\(i+1)",name:columnName(c,i+1),column:i+1) }; return (ds,ds[idx].id,cs)
 }
 func columnName(_ c: [String:Any], _ index: Int) -> String { let n = str(c["name"]) ?? ""; return n.isEmpty || n == "Column #" ? "Column \(index)" : n }
 func refresh() async throws {
  let epoch = connectionEpoch
  var obj = try object(await request("/composition"))
  if !online {
   let (firstDecks,firstActive,firstCols) = try parse(obj)
   try await Task.sleep(for:.milliseconds(350))
   obj = try object(await request("/composition"))
   let (secondDecks,secondActive,secondCols) = try parse(obj)
   guard firstActive == secondActive, firstDecks.map({$0.id+"|"+$0.name}) == secondDecks.map({$0.id+"|"+$0.name}), firstCols.map({$0.id+"|"+$0.name}) == secondCols.map({$0.id+"|"+$0.name}) else { throw URLError(.cannotParseResponse) }
  }
  let (incoming,activeID,cols) = try parse(obj)
  guard epoch == connectionEpoch else { throw CancellationError() }
  let oldDecks = decks
  let changed = chosen != activeID
  let updated = incoming.map { d in var result = d; result.cues = oldDecks.first(where: {$0.id == d.id})?.cues ?? []; if d.id == activeID { result.cues = cols.map { c in var x = c; if let old = result.cues.first(where: {$0.id == c.id}) { x.name = old.name == "Column #" ? c.name : old.name; x.notes = old.notes; x.follow = old.follow; x.actions = old.actions; x.skip = old.skip }; return x } }; return result }
  decks = updated; chosen = activeID; captureDefaults(obj); feedback(obj,deck:activeID,baseline:true)
  layerCount = (obj["layers"] as? [[String:Any]])?.count ?? 0; thumbnailGeneration = UUID()
  if changed || !online { stopFollow(); stopActions(); next = current?.cues.first(where: {$0.skip != true})?.id; selected = Self.standby; if !online { live = nil } }
  else { if let n = next, !(current?.cues ?? []).contains(where: {$0.id == n && $0.skip != true}) { next = current?.cues.first(where: {$0.skip != true})?.id }; if let sel = selected, sel != Self.standby, !cols.contains(where: {$0.id == sel}) { selected = next ?? Self.standby } }
 }
 func start() {
  watchLocalArena()
  guard pollTask == nil else { return }
  pollTask = Task { [weak self] in
   while !Task.isCancelled {
    guard let self else { return }
    if !(self.isLocal && self.localSuspended), !self.busy && !self.polling {
     self.polling = true
     let epoch = self.connectionEpoch
     do {
      if !self.online || self.decks.isEmpty { try await self.refresh() }
      else {
       let obj = try self.object(await self.request("/composition")); let (ds,activeID,cols) = try self.parse(obj)
       guard epoch == self.connectionEpoch, !Task.isCancelled else { throw CancellationError() }
       if !self.busy && activeID == self.chosen { self.feedback(obj,deck:activeID) }
       if !self.busy && (activeID != self.chosen || ds.map({$0.id+"|"+$0.name}) != self.decks.map({$0.id+"|"+$0.name}) || cols.map({$0.id}) != self.current?.cues.map({$0.id})) { try await self.refresh() }
      }
      if epoch == self.connectionEpoch && !self.busy && !Task.isCancelled { if !self.online { self.status = "Connected" }; self.online = true; self.failures = 0 }
     } catch {
      if epoch == self.connectionEpoch && !self.busy && !Task.isCancelled { self.failures = min(4,self.failures+1); self.online = false; self.status = "Arena unavailable: \(error.localizedDescription)"; self.stopFollow(); self.stopActions(); self.feedbackArmed = false; self.occupiedLayers = [:] }
     }
     self.polling = false
    }
    let delay = self.online ? 2 : min(12,2 * (1 << self.failures))
    do { try await Task.sleep(for:.seconds(delay)) } catch { return }
   }
  }
 }

 func sync() { guard !busy,!polling,!locked else { return }; localSuspended = false; failures = 0; connectionEpoch += 1; busy = true; Task { defer { busy = false }; do { try await refresh(); online = true; status = "Synchronized" } catch { online = false; status = "Sync failed: \(error.localizedDescription)" } } }
 func switchDeck(_ id: String) { guard !busy,online,let target = decks.first(where: {$0.id == id}),id != chosen else { return }; stopFollow(); stopActions(); connectionEpoch += 1; busy = true; Task { defer { busy = false }; do { _ = try await request("/composition/decks/\(target.index)/select",method:"POST"); var confirmed = false; for _ in 0..<20 { let (_,activeID,_) = try parse(object(try await request("/composition"))); if activeID == id { confirmed = true; break }; try await Task.sleep(for:.milliseconds(150)) }; guard confirmed else { throw URLError(.timedOut) }; try await refresh(); guard chosen == id else { throw URLError(.cannotParseResponse) }; next = current?.cues.first(where: {$0.skip != true})?.id; selected = next ?? Self.standby; status = "Deck ready — waiting for GO" } catch { online = false; status = "Deck switch uncertain: \(error.localizedDescription)" } } }
 func fire(_ id: String?) { if id == Self.standby { resetToStandby(); return }; guard !busy,online,let d = current,let id,let cue = d.cues.first(where: {$0.id == id}) else { return }; stopFollow(); stopActions(); connectionEpoch += 1; busy = true; Task { defer { busy = false }; do { let (_,activeID,cols) = try parse(object(try await request("/composition"))); guard activeID == d.id, cols.contains(where: {$0.id == cue.id && $0.column == cue.column}) else { throw URLError(.cannotParseResponse) }; let startsShow = next == cue.id && live == nil && cue.id == d.cues.first(where:{$0.skip != true})?.id; try await prepareActions(cue); _ = try await request("/composition/columns/\(cue.column)/connect",method:"POST"); live = Position(deck:d.id,cue:cue.id,label:"\(d.name) · \(cue.name)"); next = d.cues.drop(while: {$0.id != id}).dropFirst().first(where: {$0.skip != true})?.id; selected = next ?? id; status = "Trigger accepted — output not verified"; if startsShow && showStarted == nil && elapsed == 0 { showStarted = Date() }; feedbackArmed = false; scheduleActions(cue, deck: d.id); if cue.follow > 0, let nextID = next { followDeadline = Date().addingTimeInterval(cue.follow); followTask = Task { do { try await Task.sleep(for:.seconds(cue.follow)); while busy && !Task.isCancelled { try await Task.sleep(for:.milliseconds(25)) }; guard !Task.isCancelled, online, chosen == d.id, next == nextID else { return }; fire(nextID) } catch {} } } } catch { online = false; status = "Trigger uncertain — check Arena" } } }
 func back() { guard let d = current,let l = live,l.deck == d.id,let i = d.cues.firstIndex(where: {$0.id == l.cue}) else { return }; if i == 0 { resetToStandby() } else { fire(d.cues[i-1].id) } }
 func resetToStandby() { guard !busy,online,let d = current else { return }; stopFollow(); stopActions(); connectionEpoch += 1; busy = true; Task { defer { busy = false }; do { _ = try await request("/composition/disconnect-all",method:"POST"); live = nil; feedbackArmed = false; next = d.cues.first(where: {$0.skip != true})?.id; selected = Self.standby; status = "Standby — waiting for first GO" } catch { status = "Standby reset uncertain — check Arena" } } }
 private func stopFollow() { followTask?.cancel(); followTask = nil; followDeadline = nil }
 func clearAll() { guard !busy,online else { return }; stopActions(); connectionEpoch += 1; busy = true; Task { defer { busy = false }; do { _ = try await request("/composition/disconnect-all",method:"POST"); live = nil; feedbackArmed = false; status = "All layers disconnected" } catch { status = "Clear All uncertain — check Arena" } } }
 func muteToggle() { guard !busy,online else { return }; connectionEpoch += 1; busy = true; Task { defer { busy = false }; do {
  let obj = try object(await request("/composition")); guard let master = Double(str(obj["master"]) ?? ""), master.isFinite, (0...1).contains(master) else { throw URLError(.cannotParseResponse) }
  let target = muted ? (previousMaster ?? master) : 0
  if !muted { previousMaster = master }
  let clock = ContinuousClock(); let start = clock.now
  let duration = 0.8
  for step in 1...16 {
   try await clock.sleep(until:start.advanced(by:.seconds(duration * Double(step)/16)))
   let value = step == 16 ? target : master + (target-master)*Double(step)/16
   let body = try JSONSerialization.data(withJSONObject:["master":["value":value]])
   _ = try await request("/composition",method:"PUT",body:body)
  }
  if muted { previousMaster = nil }; muted.toggle(); status = muted ? "Master muted" : "Master restored"
 } catch { status = "Mute uncertain — check Arena" } } }
 func thumbnailURL(_ column: Int, _ layer: Int) -> URL? { guard online else { return nil }; return URL(string:host.trimmingCharacters(in:CharacterSet(charactersIn:"/")) + "/api/v1/composition/layers/\(layer)/clips/\(column)/thumbnail") }
 func cancelFollow() { stopFollow(); status = "Auto Follow cancelled" }
 func edit(_ change: (inout Cue)->Void) { guard !locked,let di = decks.firstIndex(where: {$0.id == chosen}),let ci = decks[di].cues.firstIndex(where: {$0.id == selected}) else { return }; change(&decks[di].cues[ci]); if let n = next, let d = current, let i = d.cues.firstIndex(where: {$0.id == n}), d.cues[i].skip == true { stopFollow(); next = d.cues.dropFirst(i+1).first(where: {$0.skip != true})?.id } }
 func save() { let p = NSSavePanel(); p.nameFieldStringValue = "Show.bildtakt"; if p.runModal() == .OK,let url = p.url { do { try JSONEncoder().encode(Show(decks:decks,host:host,transitionDefaults:transitionDefaults)).write(to:url,options:.atomic) } catch { status = error.localizedDescription } } }
 func open() { _ = openProject() }
 @discardableResult func openProject() -> Bool {
  guard !busy,!locked else { return false }
  connectionEpoch += 1; busy = true; defer { busy = false }
  let p = NSOpenPanel(); p.allowedContentTypes = [UTType(filenameExtension:"bildtakt") ?? .json]; p.allowsMultipleSelection = false
  guard p.runModal() == .OK,let url=p.url else { return false }
  do {
   let show = try JSONDecoder().decode(Show.self,from:Data(contentsOf:url))
   cancelFollow(); stopActions(); decks=show.decks; transitionDefaults=show.transitionDefaults ?? [:]; overridden=Set(transitionDefaults.keys); resetClock(); host=show.host
   chosen=decks.first?.id ?? ""; next=current?.cues.first(where:{$0.skip != true})?.id; selected=Self.standby; live=nil; online=false; occupiedLayers=[:]; feedbackArmed=false; localSuspended=false; failures=0; status="Project loaded — waiting for Arena"; return true
  } catch { status="Open failed: \(error.localizedDescription)"; return false }
 }

}
struct ClipThumb: View {
 let url: URL?; var body: some View { AsyncImage(url:url) { phase in
  if let image = phase.image { image.resizable().scaledToFit() } else { Image(systemName:"film").foregroundStyle(.secondary) }
 }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.black).clipShape(RoundedRectangle(cornerRadius:4)) }
}
struct Content: View {
 @StateObject var e = Engine()
 @State private var connection = false
 @State private var workspaceOpen = false
 @State private var showGuide = false
 @State private var showConnectionProfile = false
 @StateObject private var shortcuts = ShortcutStore()
 @State private var keyMonitor: Any?
 @State private var showKeys = false
 @AppStorage("Bildtakt.advanced") private var advanced = false
 @State private var speedDraft = 1.0
 @State private var speedDragging = false
 @State private var showTransportSettings = false
 var cue: Cue? { e.current?.cues.first(where: {$0.id == e.selected}) }
 var upcoming: Cue? { e.current?.cues.first(where: {$0.id == e.next}) }
 let mint = Color(red:0.63,green:0.96,blue:0.85)
 var body: some View { Group {
  if workspaceOpen { workspace } else { welcome }
 }.frame(minWidth:850,minHeight:570).preferredColorScheme(.dark)
 .task { e.start() }
 .sheet(isPresented:$showConnectionProfile) { ConnectionProfile(engine:e) }
 .sheet(isPresented:$showGuide) { UserGuide() }
 .onAppear { installKeys() }
 .onDisappear { e.stopPolling(); if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor=nil } }
 }
 var welcome: some View {
  VStack(spacing:16) {
   Spacer()
   Image(nsImage:NSApp.applicationIconImage).resizable().scaledToFit().frame(width:116,height:116)
   Text("Bildtakt").font(.largeTitle.bold()).foregroundStyle(mint)
   Text("Theatre cue control for Resolume Arena").foregroundStyle(.secondary)
   Button { workspaceOpen = true } label: { Label("Create from Running Arena",systemImage:"arrow.triangle.2.circlepath").frame(width:280) }.buttonStyle(.borderedProminent).tint(.blue).disabled(!e.online || e.busy)
   Button { if e.openProject() { workspaceOpen = true } } label: { Label("Open Bildtakt Project",systemImage:"folder").frame(width:280) }
   Button { showConnectionProfile = true } label: { Label("Arena Connection",systemImage:"network").frame(width:280) }
   Button { showGuide = true } label: { Label("User Guide",systemImage:"book").frame(width:280) }
   Text(e.online ? "● Arena available" : "● Waiting for Arena").foregroundStyle(e.online ? .green : .orange)
   Text(e.host).font(.caption.monospaced()).foregroundStyle(.secondary)
   Text(e.status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
   Spacer()
   Text("Bildtakt 0.4.0 · Created by Shagalov").font(.caption).foregroundStyle(.secondary)
  }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(24)
 }
 var workspace: some View { VStack(alignment:.leading,spacing:10) {
  HStack { Text("Bildtakt").font(.title2.bold()).foregroundStyle(mint); Spacer(); Text(e.online ? "● ONLINE" : "● OFFLINE").foregroundStyle(e.online ? .green : .orange); Button("Open",action:e.open); Button("Save",action:e.save); Toggle("Show Lock",isOn:$e.locked).toggleStyle(.switch); Button { connection.toggle() } label:{ Image(systemName:"gearshape") }.popover(isPresented:$connection) { VStack(alignment:.leading) { Text("Workspace").font(.headline); Button("Arena Connection…") { connection = false; showConnectionProfile = true }.disabled(e.locked || e.busy || e.muted); Button("Synchronize",action:e.sync).disabled(e.busy || e.locked); Button("User Guide…") { connection = false; showGuide = true }; Button("Keyboard Shortcuts…") { connection = false; showKeys = true }.disabled(e.locked); Button("Global Transport OSC…") { connection = false; showTransportSettings = true }.disabled(e.locked) }.padding(16).frame(width:380) } }
  HStack { ScrollView(.horizontal,showsIndicators:false) { HStack { ForEach(e.decks) { d in Button(d.name) { e.switchDeck(d.id) }.buttonStyle(.borderedProminent).tint(e.chosen == d.id ? Color.blue : Color.gray.opacity(0.35)).disabled(e.busy || !e.online) } } }; Spacer(); TimelineView(.periodic(from:.now,by:1)) { context in Text(e.clockText(context.date)).monospacedDigit().help("Show running time") }; Button { e.pauseResume() } label: { Image(systemName:e.showStarted == nil ? "play.circle" : "pause.circle") }.help("Start / pause show timer"); Button { e.resetClock() } label:{Image(systemName:"arrow.counterclockwise")}.help("Reset show timer"); Button("CLEAR ALL", action:e.clearAll).font(.caption.bold()).buttonStyle(.bordered).tint(.red).disabled(!e.online || e.busy).help("Disconnect all playing clips; Auto Follow continues") }
  HStack { Text("MASTER SPEED").font(.caption.bold()); Text(String(format:"%.2f×",speedDragging ? speedDraft : e.speed)).monospacedDigit(); Slider(value:Binding(get:{ speedPosition(speedDraft) },set:{ speedDraft = speedAtPosition($0) }),in:0...100,step:0.1,onEditingChanged:{ editing in speedDragging = editing; if !editing { e.setSpeed(speedDraft) } }).frame(width:150).help("Set Master Speed on release"); Button("1×") { speedDraft = 1; e.setSpeed(1) }.help("Reset speed"); Divider().frame(height:18); Button { e.globalDirection(0) } label:{Image(systemName:"play.fill").rotationEffect(.degrees(180))}.help("Global Play Backward"); Button { e.globalDirection(2) } label:{Image(systemName:"pause.fill")}.help("Global Pause"); Button { e.globalDirection(1) } label:{Image(systemName:"play.fill")}.help("Global Play Forward"); Spacer(); Text(advanced ? "ADVANCED" : "BASIC").font(.caption).foregroundStyle(.secondary) }.disabled(!e.online || e.busy)
  Divider()
  HSplitView { ScrollView { LazyVStack(alignment:.leading,spacing:4) { if e.current != nil { Button { e.selected = Engine.standby } label: { HStack { Text("000").monospacedDigit(); Text("START / STANDBY"); Spacer(); if e.selected == Engine.standby { Text("SELECTED").font(.caption2.bold()) } }.foregroundStyle(Color.secondary.opacity(0.75)).padding(9).background(e.selected == Engine.standby ? Color.blue.opacity(0.16) : Color.gray.opacity(0.045)).cornerRadius(5) }.buttonStyle(.plain).help("JUMP here to clear playback and prepare the first cue") }; ForEach(e.current?.cues ?? []) { c in Button { e.selected = c.id } label: { HStack { if let layer = e.topOccupiedLayer(c.column) { ClipThumb(url:e.thumbnailURL(c.column,layer)).id(e.thumbnailGeneration).frame(width:72,height:42) } else { Text("No preview").font(.system(size:8)).foregroundStyle(.secondary).frame(width:72,height:42).background(Color.black).cornerRadius(4) }; Text(String(format:"%03d",c.column)).monospacedDigit().foregroundStyle(.secondary); Text(c.name).lineLimit(2).opacity(c.skip == true ? 0.45 : 1); if c.skip == true { Text("SKIP").font(.caption2).foregroundStyle(.secondary) }; if !(c.actions ?? []).isEmpty { Image(systemName:"bolt.fill").font(.caption2).foregroundStyle(.secondary) }; Spacer(); if e.live?.deck == e.chosen && e.live?.cue == c.id { Text("LIVE").foregroundStyle(.green).font(.caption.bold()) }; if e.next == c.id { Text("NEXT").foregroundStyle(.yellow).font(.caption.bold()) } }.padding(7).background(e.live?.deck == e.chosen && e.live?.cue == c.id ? Color.green.opacity(0.22) : e.selected == c.id ? Color.blue.opacity(0.22) : Color.gray.opacity(0.08)).cornerRadius(5).overlay(RoundedRectangle(cornerRadius:5).strokeBorder(e.selected == c.id ? Color.blue.opacity(0.85) : Color.clear,lineWidth:1.5)) }.buttonStyle(.plain) } } }.frame(minWidth:260,idealWidth:330)
   ScrollView { VStack(alignment:.leading,spacing:12) { HStack { GroupBox("LIVE · LAST TRIGGER") { Text(e.live?.label ?? "—").font(.title3.bold()).foregroundStyle(.green).frame(maxWidth:.infinity,alignment:.leading) }; GroupBox("NEXT CUE") { Text(upcoming?.name ?? "End of deck").font(.title3.bold()).foregroundStyle(.yellow).frame(maxWidth:.infinity,alignment:.leading) } }
    GroupBox("PREVIEW — NEXT CUE") { if let n = upcoming,let layers = e.occupiedLayers[n.column], !layers.isEmpty { ScrollView(.horizontal) { HStack { ForEach(Array(layers.reversed()),id:\.self) { layer in VStack { ClipThumb(url:e.thumbnailURL(n.column,layer)).id(e.thumbnailGeneration).frame(width:125,height:75); Text("Layer \(layer)").font(.caption2).foregroundStyle(.secondary) } } } } } else { Text("No preview").foregroundStyle(.secondary).frame(maxWidth:.infinity,minHeight:65) } }
    if let c = cue { GroupBox("CUE EDITOR") { VStack(alignment:.leading) { TextField("Name",text:Binding(get:{c.name},set:{v in e.edit{$0.name=v}})); TextEditor(text:Binding(get:{c.notes},set:{v in e.edit{$0.notes=v}})).frame(minHeight:90); HStack { Text("Auto Follow (seconds, 0 = manual)"); TextField("Seconds",value:Binding(get:{c.follow},set:{v in e.edit{$0.follow=max(0,min(v,1800))}}),format:.number).frame(width:90) } ; if advanced { Toggle("Skip in GO sequence",isOn:Binding(get:{c.skip ?? false},set:{v in e.edit{$0.skip=v}})); ActionEditor(cue:c, engine:e) } }.disabled(e.locked) } }
    if !e.actionMessage.isEmpty { Text(e.actionMessage).font(.caption).foregroundStyle(.orange) }; if advanced, let deadline = e.countdownDeadline { TimelineView(.periodic(from:.now,by:0.1)) { context in HStack { Text("COUNTDOWN"); Spacer(); Text(String(format:"%.1f s",max(0,deadline.timeIntervalSince(context.date)))).monospacedDigit(); Button("Dismiss") { e.countdownDeadline = nil } } } }
    if let deadline = e.followDeadline { TimelineView(.periodic(from:.now,by:0.1)) { context in HStack { Text("AUTO FOLLOW").font(.caption.bold()); Spacer(); Text(String(format:"%.1f s",max(0,deadline.timeIntervalSince(context.date)))).font(.title2.monospacedDigit()).foregroundStyle(.yellow); Button("Cancel",action:e.cancelFollow) } } }
   }.padding(4) }.frame(minWidth:420) }
  GeometryReader { bar in HStack(spacing:10) { Button(action:e.muteToggle) { VStack { Text(e.muted ? "UNMUTE" : "MUTE"); Text(shortcuts.label(.mute)).font(.caption2) }.frame(minWidth:75,minHeight:40) }.buttonStyle(.borderedProminent).tint(.red).disabled(!e.online || e.busy); Button(action:e.back) { VStack { Text("BACK").font(.headline); Text(shortcuts.label(.back)).font(.caption2) }.frame(minWidth:135,minHeight:40) }.buttonStyle(.borderedProminent).tint(.gray).disabled(!e.online || e.busy); Button { e.fire(e.next) } label: { VStack(alignment:.leading,spacing:2) { Text("GO  ·  \(shortcuts.label(.go))").font(.title.bold()); Text(upcoming?.name ?? "End of deck").font(.caption) }.frame(width:max(180,(bar.size.width - 360) * 2 / 3),height:48,alignment:.leading).padding(.horizontal,12) }.buttonStyle(.borderedProminent).tint(.green).disabled(!e.online || e.busy || e.next == nil); Button { e.fire(e.selected) } label:{ VStack { Text("JUMP"); Text(shortcuts.label(.jump)).font(.caption2) }.frame(maxWidth:.infinity,minHeight:40) }.buttonStyle(.borderedProminent).tint(.blue).disabled(!e.online || e.busy || e.selected == nil) } }.frame(height:60)
  HStack { Text(e.status); Spacer(); Text("Bildtakt 0.4.0") }.font(.caption).foregroundStyle(.secondary)
 }.padding(16).frame(minWidth:850,minHeight:570).preferredColorScheme(.dark).sheet(isPresented:$showKeys,onDismiss:{shortcuts.recording=nil; DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }}) { ShortcutSettings(store:shortcuts) }.sheet(isPresented:$showTransportSettings) { TransportSettings() }.onChange(of:e.speed) { _, value in if !speedDragging { speedDraft = min(10,max(0,value)) } }.onAppear { speedDraft = min(10,max(0,e.speed)) } }
 func installKeys() {
  guard keyMonitor == nil else { return }
  keyMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
   if let command = shortcuts.recording { if event.isARepeat { return nil }; if event.keyCode == 53 { shortcuts.recording=nil } else { shortcuts.assign(command,event) }; return nil }
   if !workspaceOpen || showKeys || connection || showConnectionProfile || showGuide || NSApp.modalWindow != nil || event.window?.firstResponder is NSTextView || event.window?.firstResponder is NSTextField { return event }
   guard event.window?.isKeyWindow == true, let command=shortcuts.match(event) else { return event }; if event.isARepeat { return nil }
   switch command { case .go: e.fire(e.next); case .back: e.back(); case .jump: e.fire(e.selected); case .mute: e.muteToggle(); case .up: e.moveSelection(-1); case .down: e.moveSelection(1); case .cancel: e.cancelFollow(); case .clear: e.clearAll() }
   return nil
  }
 }
}
@main struct BildtaktApp: App { @AppStorage("Bildtakt.advanced") private var advanced = false; var body: some Scene { WindowGroup("Bildtakt") { Content() }.defaultSize(width:1120,height:740).windowResizability(.contentMinSize).commands { CommandMenu("View") { Button(advanced ? "Basic View" : "✓ Basic View") { advanced = false }; Button(advanced ? "✓ Advanced View" : "Advanced View") { advanced = true } }; CommandGroup(replacing:.appInfo) { Button("About Bildtakt") { AboutWindow.show() } } } } }

struct CueAction: Codable, Identifiable {
 enum Kind: String, Codable, CaseIterable { case transition = "Transition Time", osc = "Send OSC", countdown = "Countdown Timer", seek = "Clip Transport — Seek", playback = "Clip Playback — Direction" }
 var id = UUID(); var kind: Kind = .transition; var layer = 1; var value = 0.0; var delay = 0.0; var address = "/composition/master"; var destination = ""; var port = "7000"; var argumentType = "Float"; var argument = "1"
}
struct ActionEditor: View {
 let cue: Cue; @ObservedObject var engine: Engine
 func binding<T>(_ a: CueAction, _ key: WritableKeyPath<CueAction,T>) -> Binding<T> { Binding(get:{a[keyPath:key]},set:{ v in engine.edit { c in if let i = c.actions?.firstIndex(where:{$0.id == a.id}) { c.actions?[i][keyPath:key] = v } } }) }
 var body: some View { DisclosureGroup("Actions (\((cue.actions ?? []).count))") {
  ForEach(cue.actions ?? []) { a in VStack(alignment:.leading,spacing:6) {
   HStack(alignment:.center,spacing:8) {
    if a.kind == .transition || a.kind == .seek || a.kind == .playback {
     Picker("Layer",selection:binding(a,\.layer)) { ForEach(1...max(1,max(engine.layerCount,a.layer)),id:\.self) { Text("Layer \($0)").tag($0) } }.labelsHidden().frame(width:100)
    } else { Text(a.kind == .osc ? "External" : "Timer").font(.caption).frame(width:100,alignment:.leading) }
    Picker("Action",selection:binding(a,\.kind)) { ForEach(CueAction.Kind.allCases.filter { $0 != .countdown || a.kind == .countdown },id:\.self) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(minWidth:140)
    if a.kind == .playback { Picker("Direction",selection:binding(a,\.value)) { Text("Reverse").tag(0.0); Text("Forward").tag(1.0); Text("Pause").tag(2.0) }.labelsHidden().frame(width:90) }
    else if a.kind != .osc { TextField(a.kind == .seek ? "Position" : "Seconds",value:binding(a,\.value),format:.number).frame(width:72) }
    Spacer(minLength:0)
    Button { engine.edit { $0.actions?.removeAll(where:{$0.id == a.id}) } } label:{ Image(systemName:"trash") }.buttonStyle(.borderless)
   }
   if a.kind == .osc || a.kind == .seek || a.kind == .playback { HStack { TextField("Host (blank = Arena)",text:binding(a,\.destination)); TextField("UDP port",text:binding(a,\.port)).frame(width:68) } }
   if a.kind == .osc { HStack { TextField("OSC address",text:binding(a,\.address)); Picker("Argument",selection:binding(a,\.argumentType)) { ForEach(["Float","Int","String","None"],id:\.self) { Text($0).tag($0) } }.labelsHidden().frame(width:82); if a.argumentType != "None" { TextField("Value",text:binding(a,\.argument)).frame(width:72) } } }
   if a.delay != 0 { Text("Legacy delay: \(a.delay) s").font(.caption); Button("Remove delay") { engine.edit { c in if let i = c.actions?.firstIndex(where:{$0.id == a.id}) { c.actions?[i].delay = 0 } } } }; if a.kind == .transition && a.delay == 0 { Text("Applied before column trigger").font(.caption2).foregroundStyle(.secondary) }
  }.padding(8).background(Color.gray.opacity(0.1)).cornerRadius(5) }
  Button("Add Action") { engine.edit { $0.actions = ($0.actions ?? []) + [CueAction()] } }
  Text("Delayed actions cancel on new cue, deck change, standby or Clear All. OSC requires an enabled receiver.").font(.caption2).foregroundStyle(.secondary)
 } }
}
@MainActor extension Engine {
 func moveSelection(_ delta: Int) { let ids = [Self.standby] + (current?.cues.map(\.id) ?? []); guard current != nil else { return }; let i = ids.firstIndex(of:selected ?? Self.standby) ?? 0; selected=ids[max(0,min(ids.count-1,i+delta))] }
 func stopActions() { actionTasks.forEach{$0.cancel()}; actionTasks.removeAll(); countdownDeadline=nil; actionMessage="" }
 func prepareActions(_ cue: Cue) async throws {
  for a in cue.actions ?? [] { try validate(a) }
  let obj = try object(await request("/composition")); captureDefaults(obj)
  let layers = obj["layers"] as? [[String:Any]] ?? []
  for (i,l) in layers.enumerated() { let key = str(l["id"]) ?? "index-\(i+1)"; let override = (cue.actions ?? []).last(where:{$0.kind == .transition && $0.delay == 0 && $0.layer == i+1}); if let a = override { guard transitionDefaults[key] != nil else { throw URLError(.cannotParseResponse) }; overridden.insert(key); try await transition(a) } else if overridden.contains(key), let v = transitionDefaults[key] { var a = CueAction(); a.layer = i+1; a.value = v; try await transition(a); overridden.remove(key) } }
 }
 func validate(_ a: CueAction) throws {
  guard a.delay.isFinite, (0...1800).contains(a.delay), a.value.isFinite else { throw URLError(.badURL) }
  if [.transition,.seek,.playback].contains(a.kind) { guard (1...max(1,layerCount)).contains(a.layer) else { throw URLError(.badURL) } }
  switch a.kind { case .transition: guard (0...10).contains(a.value) else { throw URLError(.badURL) }; case .countdown: guard (0...1800).contains(a.value) else { throw URLError(.badURL) }; case .seek: guard (0...1).contains(a.value) else { throw URLError(.badURL) }; case .playback: guard [0.0,1.0,2.0].contains(a.value) else { throw URLError(.badURL) }; case .osc: guard a.address.hasPrefix("/"), !a.address.contains("\0") else { throw URLError(.badURL) }; _ = try oscPacket(a.address,a.argumentType,a.argument) }
  if [.osc,.seek,.playback].contains(a.kind) { guard let port=UInt16(a.port),port>0, !(a.destination.isEmpty && URL(string:host)?.host == nil) else { throw URLError(.badURL) } }
 }
 func transition(_ a: CueAction) async throws { let body=try JSONSerialization.data(withJSONObject:["transition":["duration":["value":a.value]]]); _ = try await request("/composition/layers/\(a.layer)",method:"PUT",body:body) }
 func scheduleActions(_ cue: Cue, deck: String) {
  let start=ContinuousClock().now
  for a in cue.actions ?? [] where !(a.kind == .transition && a.delay == 0) {
   actionTasks.append(Task { do {
    try await ContinuousClock().sleep(until:start.advanced(by:.seconds(a.delay)))
    guard !Task.isCancelled,online,chosen==deck,live?.cue==cue.id else { return }
    switch a.kind {
     case .transition: let obj = try object(await request("/composition")); captureDefaults(obj); let layers = obj["layers"] as? [[String:Any]] ?? []; guard layers.indices.contains(a.layer-1) else { throw URLError(.badURL) }; let key = str(layers[a.layer-1]["id"]) ?? "index-\(a.layer)"; guard transitionDefaults[key] != nil else { throw URLError(.cannotParseResponse) }; overridden.insert(key); try await transition(a)
     case .countdown: countdownDeadline=Date().addingTimeInterval(a.value)
     case .osc: try sendOSC(a,address:a.address.replacingOccurrences(of:"{layer}",with:String(a.layer)),type:a.argumentType,value:a.argument)
     case .seek: try sendOSC(a,address:"/composition/layers/\(a.layer)/clips/\(cue.column)/transport/position",type:"Float",value:String(a.value))
     case .playback: try sendOSC(a,address:"/composition/layers/\(a.layer)/clips/\(cue.column)/transport/position/behaviour/playdirection",type:"Int",value:String(Int(a.value)))
    }
   } catch { if !Task.isCancelled { actionMessage="Action failed: \(a.kind.rawValue) — \(error.localizedDescription)" } } })
  }
 }
 func sendOSCPulse(_ a:CueAction,address:String) throws {
  guard let hostName = a.destination.isEmpty ? URL(string:host)?.host : a.destination as String?, let port=UInt16(a.port),let endpoint=NWEndpoint.Port(rawValue:port) else { throw URLError(.badURL) }
  let press = try oscPacket(address,"Int","1"), release = try oscPacket(address,"Int","0")
  let conn = NWConnection(host:NWEndpoint.Host(hostName),port:endpoint,using:.udp)
  conn.start(queue:.global()); conn.send(content:press,completion:.contentProcessed { [weak self] error in
   if let error { conn.cancel(); Task { @MainActor in self?.actionMessage="OSC press failed: \(error.localizedDescription)" }; return }
   DispatchQueue.global().asyncAfter(deadline:.now()+0.08) { conn.send(content:release,completion:.contentProcessed { [weak self] error in conn.cancel(); if let error { Task { @MainActor in self?.actionMessage="OSC release failed: \(error.localizedDescription)" } } }) }
  }); DispatchQueue.global().asyncAfter(deadline:.now()+3) { conn.cancel() }
 }
 func sendOSC(_ a:CueAction,address:String,type:String,value:String) throws {
  guard let hostName = a.destination.isEmpty ? URL(string:host)?.host : a.destination as String?, let port=UInt16(a.port),let endpoint=NWEndpoint.Port(rawValue:port) else { throw URLError(.badURL) }
  let packet=try oscPacket(address,type,value)
  let conn=NWConnection(host:NWEndpoint.Host(hostName),port:endpoint,using:.udp)
  conn.start(queue:.global()); conn.send(content:packet,completion:.contentProcessed { [weak self] error in conn.cancel(); if let error { Task { @MainActor in self?.actionMessage="OSC send failed: \(error.localizedDescription)" } } })
  DispatchQueue.global().asyncAfter(deadline:.now()+3) { conn.cancel() }
 }
}
func oscPacket(_ address:String,_ type:String,_ value:String) throws -> Data {
 func string(_ s:String)->Data { var d=Data(s.utf8); d.append(0); while d.count % 4 != 0 { d.append(0) }; return d }
 var data=string(address); var word:UInt32=0
 switch type { case "Float": guard let f=Float(value),f.isFinite else { throw URLError(.badURL) }; data.append(string(",f")); word=f.bitPattern.bigEndian
 case "Int": guard let n=Int32(value) else { throw URLError(.badURL) }; data.append(string(",i")); word=UInt32(bitPattern:n).bigEndian
 case "String": guard !value.contains("\0") else { throw URLError(.badURL) }; data.append(string(",s")); data.append(string(value)); return data
 case "None": data.append(string(",")); return data
 default: throw URLError(.badURL) }
 withUnsafeBytes(of:&word) { data.append(contentsOf:$0) }; return data
}
enum ShortcutCommand:String, CaseIterable, Codable { case go="GO",back="BACK",jump="JUMP",mute="MUTE / UNMUTE",up="Select cue above",down="Select cue below",cancel="Cancel Auto Follow",clear="CLEAR ALL" }
struct KeyBinding:Codable,Equatable { var code:UInt16; var flags:UInt; var name:String; func matches(_ event:NSEvent)->Bool { code==event.keyCode && flags==event.modifierFlags.intersection([.command,.option,.control,.shift]).rawValue } }
@MainActor final class ShortcutStore:ObservableObject {
 @Published var bindings:[String:KeyBinding] = [:]; @Published var recording:ShortcutCommand?; @Published var message=""
 let storage="Bildtakt.shortcuts.v1"
 init() { if let d=UserDefaults.standard.data(forKey:storage),let map=try? JSONDecoder().decode([String:KeyBinding].self,from:d) { bindings=map } else { reset() } }
 func persist(){ if let data=try? JSONEncoder().encode(bindings) { UserDefaults.standard.set(data,forKey:storage) } }
 func reset(){ bindings=[ShortcutCommand.go.rawValue:KeyBinding(code:49,flags:0,name:"Space"),ShortcutCommand.back.rawValue:KeyBinding(code:123,flags:NSEvent.ModifierFlags.option.rawValue,name:"⌥ ←"),ShortcutCommand.jump.rawValue:KeyBinding(code:36,flags:NSEvent.ModifierFlags.option.rawValue,name:"⌥ Return"),ShortcutCommand.mute.rawValue:KeyBinding(code:46,flags:NSEvent.ModifierFlags.control.rawValue,name:"⌃ M"),ShortcutCommand.up.rawValue:KeyBinding(code:126,flags:0,name:"↑"),ShortcutCommand.down.rawValue:KeyBinding(code:125,flags:0,name:"↓")]; recording=nil; message=""; persist() }
 func label(_ command:ShortcutCommand)->String { bindings[command.rawValue]?.name ?? "—" }
 func match(_ event:NSEvent)->ShortcutCommand? { ShortcutCommand.allCases.first{bindings[$0.rawValue]?.matches(event)==true} }
 func remove(_ c:ShortcutCommand){ bindings.removeValue(forKey:c.rawValue); recording=nil; persist() }
 func assign(_ c:ShortcutCommand,_ event:NSEvent){
  let f=event.modifierFlags.intersection([.command,.option,.control,.shift]); let reserved = f.contains(.command) && [12,13,4,46,53,48,0,8,9,7,6,1,31,43].contains(event.keyCode)
  guard !reserved else { message="Reserved macOS shortcut. Choose another."; return }
  if let conflict=match(event),conflict != c { message="Already assigned to \(conflict.rawValue). Remove it first."; return }
  let names:[UInt16:String]=[49:"Space",36:"Return",76:"Enter",48:"Tab",51:"Delete",123:"←",124:"→",125:"↓",126:"↑",115:"Home",119:"End",116:"Page Up",121:"Page Down",122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12"]
  let prefix=(f.contains(.control) ? "⌃ " : "")+(f.contains(.option) ? "⌥ " : "")+(f.contains(.shift) ? "⇧ " : "")+(f.contains(.command) ? "⌘ " : "")
  let name=names[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? "Key \(event.keyCode)"
  bindings[c.rawValue]=KeyBinding(code:event.keyCode,flags:f.rawValue,name:prefix+name); recording=nil; message=""; persist()
 }
}
struct ShortcutSettings: View {
 @ObservedObject var store:ShortcutStore; @Environment(\.dismiss) var dismiss
 var body:some View { VStack(alignment:.leading,spacing:12) { Text("Keyboard Shortcuts").font(.title2.bold()); Text("Choose Assign, then press a key or combination. Esc cancels.").foregroundStyle(.secondary); ForEach(ShortcutCommand.allCases,id:\.self) { c in HStack { Text(c.rawValue); Spacer(); Text(store.recording == c ? "Press a key…" : store.label(c)).monospaced().frame(width:130); Button("Assign") { store.message=""; store.recording=c }; Button { store.remove(c) } label:{Image(systemName:"xmark.circle")} } }; if !store.message.isEmpty { Text(store.message).foregroundStyle(.orange) }; HStack { Button("Restore Defaults",action:store.reset); Spacer(); Button("Done") { dismiss() } } }.padding(20).frame(width:560) }
}

@MainActor func aboutCredits() -> NSAttributedString { let text = NSMutableAttributedString(string:"Created by Shagalov\n(つ°ヮ°)つ♡\n"); if let url = Bundle.main.url(forResource:"Shagalov",withExtension:"png"),let image = NSImage(contentsOf:url) { let attachment = NSTextAttachment(); attachment.image = image; attachment.bounds = CGRect(x:0,y:0,width:220,height:220*image.size.height/max(1,image.size.width)); text.append(NSAttributedString(attachment:attachment)) }; return text }

struct TransportSettings: View {
 @Environment(\.dismiss) var dismiss
 var body: some View { VStack(alignment:.leading,spacing:12) {
 Text("Global Transport OSC").font(.title2.bold())
 Text("In Arena: Shortcuts → Edit OSC. Select each global transport button and copy its address and type. Enable OSC Input and match the port in connection settings.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
 TransportMappingRow(title:"Backward",key:"backward",defaultValue:"1")
 TransportMappingRow(title:"Pause",key:"pause",defaultValue:"1")
 TransportMappingRow(title:"Forward",key:"forward",defaultValue:"1")
 Text("None is the tested trigger mode. Pulse sends integer 1 then 0 (experimental). UDP sends are not playback acknowledgements.").font(.caption).foregroundStyle(.secondary)
 HStack { Spacer(); Button("Done") { dismiss() } }
 }.padding(20).frame(width:620) }
}
struct TransportMappingRow: View {
 let title: String; @AppStorage private var address: String; @AppStorage private var type: String; @AppStorage private var value: String
 init(title:String,key:String,defaultValue:String) { self.title=title; _address=AppStorage(wrappedValue:transportAddress(key),"Bildtakt.transport."+key+".address"); _type=AppStorage(wrappedValue:"None","Bildtakt.transport."+key+".type"); _value=AppStorage(wrappedValue:defaultValue,"Bildtakt.transport."+key+".value") }
 var body: some View { HStack { Text(title).frame(width:80,alignment:.leading); TextField("OSC address",text:$address); Picker("Type",selection:$type) { ForEach(["Int","Float","String","None","Pulse"],id:\.self) { Text($0).tag($0) } }.labelsHidden().frame(width:90); TextField("Value",text:$value).frame(width:70) } }
}
@MainActor enum AboutWindow {
 static func show() {
  let credits = NSMutableAttributedString()
  let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.paragraphSpacing = 2; paragraph.lineSpacing = 0
  let attrs: [NSAttributedString.Key: Any] = [.font:NSFont.systemFont(ofSize:11), .paragraphStyle:paragraph]
  if let url = Bundle.main.url(forResource:"Shagalov",withExtension:"png"), let image = NSImage(contentsOf:url), image.size.width > 0, image.size.height > 0 {
   let scale = min(150 / image.size.width, 90 / image.size.height)
   let size = NSSize(width:image.size.width * scale,height:image.size.height * scale)
   let small = NSImage(size:size,flipped:false) { rect in image.draw(in:rect); return true }
   let attachment = NSTextAttachment(); attachment.image = small; attachment.bounds = NSRect(origin:.zero,size:size)
   let line = NSMutableAttributedString(attributedString:NSAttributedString(attachment:attachment)); line.addAttributes(attrs,range:NSRange(location:0,length:line.length)); credits.append(line); credits.append(NSAttributedString(string:"\n",attributes:attrs))
  }
  credits.append(NSAttributedString(string:"Created by Shagalov\n(つ°ヮ°)つ♡\n",attributes:attrs))
  NSApp.orderFrontStandardAboutPanel(options:[.credits:credits, .applicationIcon:NSImage(size:NSSize(width:1,height:1))])
 }
}
func transportAddress(_ key:String) -> String { key == "backward" ? "/composition/backwards" : key == "pause" ? "/composition/paused" : "/composition/forwards" }
func speedAtPosition(_ p:Double)->Double { p <= 35 ? p/35 : p <= 65 ? 1+(p-35)/30 : 2+(p-65)*8/35 }
func speedPosition(_ s:Double)->Double { let v=min(10,max(0,s)); return v <= 1 ? v*35 : v <= 2 ? 35+(v-1)*30 : 65+(v-2)*35/8 }

struct ConnectionProfile: View {
 @ObservedObject var engine: Engine
 @Environment(\.dismiss) private var dismiss
 @State private var remote = false
 @State private var host = "127.0.0.1"
 @State private var port = "8080"
 @State private var osc = "7000"
 @State private var checking = false
 @State private var result = ""
 var body: some View {
  VStack(alignment:.leading,spacing:16) {
   Text("Arena Connection").font(.title.bold())
   Text("REST API and OSC connection profile").foregroundStyle(.secondary)
   Picker("Location",selection:$remote) { Text("Localhost").tag(false); Text("Remote Computer").tag(true) }.pickerStyle(.segmented)
   Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:10) {
    GridRow { Text("Computer IP / Host"); TextField("Host",text:$host).disabled(!remote) }
    GridRow { Text("Webserver Port"); TextField("8080",text:$port) }
    GridRow { Text("OSC Input Port"); TextField("7000",text:$osc) }
   }
   Text("Enable Webserver / REST API and OSC Input in Arena Preferences. Syphon and physical display capture will be local; remote video monitoring will use NDI in a later version.").font(.caption).foregroundStyle(.secondary)
   Text(result).font(.caption).foregroundStyle(.secondary)
   HStack { Button("Defaults") { remote=false; host="127.0.0.1"; port="8080"; osc="7000" }; Spacer(); Button("Close") { dismiss() }; Button(checking ? "Testing…" : "Apply & Test") { apply() }.buttonStyle(.borderedProminent).disabled(checking || engine.busy || engine.locked || engine.muted) }
  }.padding(24).frame(width:510).onAppear { let u=URL(string:engine.host); host=u?.host ?? "127.0.0.1"; port=String(u?.port ?? 8080); remote = !engine.isLocal; osc=engine.oscPort }
 }
 func apply() {
  let h=remote ? host.trimmingCharacters(in:.whitespacesAndNewlines) : "127.0.0.1"
  guard let p=Int(port), (1...65535).contains(p),let o=Int(osc),(1...65535).contains(o), !h.isEmpty, !h.contains("/"), !h.contains(" ") else { result="Enter a valid host and ports (1–65535)."; return }
  var c=URLComponents(); c.scheme="http"; c.host=h; c.port=p
  guard let url=c.url else { result="Invalid host."; return }
  checking=true; result="Checking REST API…"
  Task { @MainActor in
   defer { checking=false }
   do { try await engine.applyConnection(host:url.absoluteString,osc:String(o)); result="REST API reachable. OSC delivery must be tested separately." }
   catch { result="Connection failed: \(error.localizedDescription)" }
  }
 }
}
struct UserGuide: View {
 @Environment(\.dismiss) private var dismiss
 let sections:[(String,String)] = [
 ("Connection","Enable Arena Webserver / REST API and OSC Input. Choose Localhost or enter the remote server address. Create a workspace from running Arena or open an existing .bildtakt project."),
 ("Cue list and Decks","GO triggers NEXT; BACK returns to the preceding cue; JUMP triggers SELECTED. Deck selection preserves playback until GO. Cue 000 clears playback and prepares the first cue. Green marks LIVE, blue SELECTED, yellow NEXT."),
 ("Master controls","MUTE fades composition Master (audio and video) in 0.8 seconds and restores the previous value. CLEAR ALL disconnects clips without canceling Auto Follow. Global Transport requires OSC Input. Master Speed resets with 1×."),
 ("Advanced actions","View > Advanced View shows per-layer transitions, OSC and clip transport/playback. Actions run in either view. Check saved settings on a rehearsal composition before performing."),
 ("Before the show","Check the active composition, deck, thumbnails, shortcuts and OSC. Save the project. Test GO, BACK, JUMP and recovery. Live video monitoring and .avc import are planned, not implemented in this release.")]
 var body: some View { VStack(alignment:.leading,spacing:14) { HStack { Text("Bildtakt User Guide").font(.title2.bold()); Spacer(); Button("Done") { dismiss() } }; ScrollView { VStack(alignment:.leading,spacing:18) { ForEach(sections.indices,id:\.self) { i in Text(sections[i].0).font(.headline); Text(sections[i].1).foregroundStyle(.secondary) } }.frame(maxWidth:.infinity,alignment:.leading) } }.padding(24).frame(width:620,height:460) }
}
