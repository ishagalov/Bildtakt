import SwiftUI
import AppKit

// MARK: Cue actions

struct ActionEditor: View {
 let cue: Cue; @ObservedObject var engine: Engine
 func binding<T>(_ a: CueAction, _ key: WritableKeyPath<CueAction,T>) -> Binding<T> { Binding(get:{a[keyPath:key]},set:{ v in engine.edit(cue.id) { c in if let i = c.actions?.firstIndex(where:{$0.id == a.id}) { c.actions?[i][keyPath:key] = v } } }) }
 func newAction() -> CueAction { var a = CueAction(); a.port = engine.oscPort; return a }
 func usesLayer(_ a: CueAction) -> Bool { [.transition,.seek,.playback].contains(a.kind) || (a.kind == .osc && a.address.contains("{layer}")) }
 var body: some View { DisclosureGroup("Actions (\((cue.actions ?? []).count))") {
  ForEach(cue.actions ?? []) { a in VStack(alignment:.leading,spacing:6) {
   HStack(alignment:.center,spacing:8) {
    if usesLayer(a) {
     Picker("Layer",selection:binding(a,\.layer)) { ForEach(1...max(1,max(engine.layerCount,a.layer)),id:\.self) { Text("Layer \($0)").tag($0) } }.labelsHidden().frame(width:100)
    } else { Text(a.kind == .osc ? "External" : "Timer").font(.caption).frame(width:100,alignment:.leading) }
    Picker("Action",selection:binding(a,\.kind)) { ForEach(CueAction.Kind.allCases.filter { $0 != .countdown || a.kind == .countdown },id:\.self) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(minWidth:140)
    if a.kind == .playback { Picker("Direction",selection:binding(a,\.value)) { Text("Reverse").tag(0.0); Text("Forward").tag(1.0); Text("Pause").tag(2.0) }.labelsHidden().frame(width:90) }
    else if a.kind != .osc { TextField(a.kind == .seek ? "Position" : "Seconds",value:binding(a,\.value),format:.number).frame(width:72) }
    Spacer(minLength:0)
    Button { engine.edit(cue.id) { $0.actions?.removeAll(where:{$0.id == a.id}) } } label:{ Image(systemName:"trash") }.buttonStyle(.borderless)
   }
   if a.kind == .osc || a.kind == .seek || a.kind == .playback { HStack { TextField("Host (blank = Arena)",text:binding(a,\.destination)); TextField("UDP port",text:binding(a,\.port)).frame(width:68) } }
   if a.kind == .osc { HStack { TextField("OSC address",text:binding(a,\.address)); Picker("Argument",selection:binding(a,\.argumentType)) { ForEach(["Float","Int","String","None"],id:\.self) { Text($0).tag($0) } }.labelsHidden().frame(width:82); if a.argumentType != "None" { TextField("Value",text:binding(a,\.argument)).frame(width:72) } } }
   if let problem = engine.actionProblem(a) { Text("⚠︎ \(problem) This cue will not be sent.").font(.caption).foregroundStyle(.red) }
   else if a.kind != .transition && a.kind != .countdown && a.destination.isEmpty && a.port != engine.oscPort { Text("Arena’s OSC port is set to \(engine.oscPort), this action uses \(a.port).").font(.caption).foregroundStyle(.orange) }
   if a.delay != 0 { Text("Legacy delay: \(a.delay) s").font(.caption); Button("Remove delay") { engine.edit(cue.id) { c in if let i = c.actions?.firstIndex(where:{$0.id == a.id}) { c.actions?[i].delay = 0 } } } }; if a.kind == .transition && a.delay == 0 { Text("Applied before column trigger").font(.caption2).foregroundStyle(.secondary) }
  }.padding(8).background(Color.gray.opacity(0.1)).cornerRadius(5) }
  Button("Add Action") { engine.edit(cue.id) { $0.actions = ($0.actions ?? []) + [newAction()] } }
  Text("Delayed actions cancel on new cue, deck change, standby or Clear All. OSC requires an enabled receiver.").font(.caption2).foregroundStyle(.secondary)
 } }
}

// MARK: Keyboard shortcuts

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
  let f=event.modifierFlags.intersection([.command,.option,.control,.shift]); let reserved = f.contains(.command) && [12,13,4,45,46,53,48,0,8,9,7,6,1,31,43].contains(event.keyCode)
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

// MARK: Global transport

struct TransportSettings: View {
 @Environment(\.dismiss) var dismiss
 @AppStorage("Bildtakt.clipDirectionOrder") private var clipDirectionOrder = "arena7"
 var body: some View { VStack(alignment:.leading,spacing:12) {
 Text("Global Transport OSC").font(.title2.bold())
 Text("In Arena: Shortcuts → Edit OSC. Select each global transport button and copy its address and type. Enable OSC Input and match the port in connection settings.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
 TransportMappingRow(title:"Backward",key:"backward",defaultValue:"1")
 TransportMappingRow(title:"Pause",key:"pause",defaultValue:"1")
 TransportMappingRow(title:"Forward",key:"forward",defaultValue:"1")
 Text("None sends no value. Pulse sends integer 1, then 0 after 80 ms, and releases the button in Arena. UDP sends are not playback acknowledgements.").font(.caption).foregroundStyle(.secondary)
 Divider()
 Picker("Cue action “Clip Playback”",selection:$clipDirectionOrder) { Text("Pause = 1, Forward = 2 (Arena 7)").tag("arena7"); Text("Forward = 1, Pause = 2 (older)").tag("legacy") }
 Text("Check on a test clip: if Pause plays the clip, choose the other order.").font(.caption).foregroundStyle(.secondary)
 HStack { Spacer(); Button("Done") { dismiss() } }
 }.padding(20).frame(width:620) }
}
struct TransportMappingRow: View {
 let title: String; @AppStorage private var address: String; @AppStorage private var type: String; @AppStorage private var value: String
 init(title:String,key:String,defaultValue:String) { self.title=title; _address=AppStorage(wrappedValue:transportAddress(key),"Bildtakt.transport."+key+".address"); _type=AppStorage(wrappedValue:"None","Bildtakt.transport."+key+".type"); _value=AppStorage(wrappedValue:defaultValue,"Bildtakt.transport."+key+".value") }
 var body: some View { HStack { Text(title).frame(width:80,alignment:.leading); TextField("OSC address",text:$address); Picker("Type",selection:$type) { ForEach(["Int","Float","String","None","Pulse"],id:\.self) { Text($0).tag($0) } }.labelsHidden().frame(width:90); TextField("Value",text:$value).frame(width:70) } }
}

// MARK: Connection

struct ConnectionProfile: View {
 @ObservedObject var engine: Engine
 @Environment(\.dismiss) private var dismiss
 @State private var remote = false
 @State private var host = "127.0.0.1"
 @State private var port = "8080"
 @State private var osc = "7000"
 @State private var checking = false
 @State private var result = ""
 init(engine: Engine) { self.engine = engine }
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
   HStack { Button("Defaults") { remote=false; host="127.0.0.1"; port="8080"; osc="7000" }; Spacer(); Button("Close") { dismiss() }; Button(checking ? "Testing…" : "Apply & Test") { apply() }.buttonStyle(.borderedProminent).disabled(checking || engine.busy || engine.locked) }
  }.padding(24).frame(width:510).onAppear { let u=URL(string:engine.host); host=u?.host ?? "127.0.0.1"; port=String(u?.port ?? 8080); remote = !engine.isLocal; osc=engine.oscPort }
 }
 func apply() {
  let h=remote ? host.trimmingCharacters(in:.whitespacesAndNewlines) : "127.0.0.1"
  guard let p=Int(port), (1...65535).contains(p),let o=Int(osc),(1...65535).contains(o), !h.isEmpty, !h.contains("/"), !h.contains(" ") else { result="Enter a valid host and ports (1–65535)."; return }
  let address = h.contains(":") && !h.hasPrefix("[") ? "[\(h)]" : h
  guard let url=URL(string:"http://\(address):\(p)"), url.host != nil else { result="Invalid host."; return }
  checking=true; result="Checking REST API…"
  Task { @MainActor in
   defer { checking=false }
   do { try await engine.applyConnection(host:url.absoluteString,osc:String(o)); result="REST API reachable. OSC delivery must be tested separately." }
   catch { result="Connection failed: \(error.localizedDescription)" }
  }
 }
}

// MARK: About and guide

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

struct UserGuide: View {
 @Environment(\.dismiss) private var dismiss
 let sections:[(String,String)] = [
 ("Connection","Enable Arena Webserver / REST API and OSC Input. Choose Localhost or enter the remote server address. Create a workspace from running Arena or open an existing .bildtakt project. After a short connection loss NEXT stays where it was; check it before GO. If Arena has a different composition open, the project is kept and playback stays blocked."),
 ("Cue list and Decks","GO triggers NEXT; BACK returns to the preceding cue that is not skipped; JUMP triggers SELECTED. Deck selection preserves playback until GO. Cue 000 clears playback and prepares the first cue. Green marks LIVE, blue SELECTED, yellow NEXT."),
 ("Master controls","MUTE fades composition Master (audio and video) in 0.8 seconds and restores the previous value. CLEAR ALL disconnects clips without canceling Auto Follow. Global Transport requires OSC Input. Master Speed resets with 1×."),
 ("Advanced actions","View > Advanced View shows per-layer transitions, OSC and clip transport/playback. Actions run in either view. Check saved settings on a rehearsal composition before performing."),
 ("Before the show","Check the active composition, deck, thumbnails, shortcuts and OSC. Save the project. While you edit text, the GO key types; press Esc or click a cue to leave the text. Before quitting Arena, choose Arena > Disconnect. Test GO, BACK, JUMP and recovery. Live video monitoring and .avc import are planned, not implemented in this release.")]
 var body: some View { VStack(alignment:.leading,spacing:14) { HStack { Text("Bildtakt User Guide").font(.title2.bold()); Spacer(); Button("Done") { dismiss() } }; ScrollView { VStack(alignment:.leading,spacing:18) { ForEach(sections.indices,id:\.self) { i in Text(sections[i].0).font(.headline); Text(sections[i].1).foregroundStyle(.secondary) } }.frame(maxWidth:.infinity,alignment:.leading) } }.padding(24).frame(width:620,height:460) }
}
