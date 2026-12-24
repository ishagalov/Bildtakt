import SwiftUI
import AppKit

@main struct BildtaktApp: App {
 @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
 @AppStorage("Bildtakt.advanced") private var advanced = false
 // The engine belongs to the application: closing the window does not lose the show.
 @StateObject private var engine = Engine()
 var body: some Scene {
  WindowGroup("Bildtakt") { Content(e:engine).onAppear { delegate.engine = engine } }
   .defaultSize(width:1120,height:740).windowResizability(.contentMinSize)
   .commands {
    CommandGroup(replacing:.newItem) {
     Button("New from Arena") { engine.newFromArena() }.keyboardShortcut("n").disabled(engine.locked)
     Button("Open…") { if engine.openProject() { engine.workspaceOpen = true } }.keyboardShortcut("o").disabled(engine.locked)
     Divider()
     Button("Save") { engine.save() }.keyboardShortcut("s").disabled(!engine.workspaceOpen)
     Button("Save As…") { engine.save(as:true) }.keyboardShortcut("s",modifiers:[.command,.shift]).disabled(!engine.workspaceOpen)
    }
    CommandMenu("View") { Button(advanced ? "Basic View" : "✓ Basic View") { advanced = false }; Button(advanced ? "✓ Advanced View" : "Advanced View") { advanced = true } }
    CommandMenu("Arena") {
     Button("Synchronize",action:engine.sync).disabled(engine.busy || engine.locked)
     if engine.paused { Button("Connect",action:engine.resumeConnection) } else { Button("Disconnect",action:engine.pauseConnection) }
    }
    CommandGroup(replacing:.appInfo) { Button("About Bildtakt") { AboutWindow.show() } }
   }
 }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
 weak var engine: Engine?
 func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { (engine?.confirmQuit() ?? true) ? .terminateNow : .terminateCancel }
}

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"

struct ClipThumb: View {
 let engine: Engine
 let key: ThumbnailKey?
 @State private var image: NSImage?
 var body: some View {
  Group { if let image { Image(nsImage:image).resizable().scaledToFit() } else { Image(systemName:"film").foregroundStyle(.secondary) } }
   .frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.black).clipShape(RoundedRectangle(cornerRadius:4))
   .task(id:key) {
    guard let key else { image = nil; return }
    let loaded = await engine.image(key)
    if !Task.isCancelled { image = loaded }
   }
 }
}
/// Holds the main window, so that hotkeys work only there.
final class WindowBox { weak var window: NSWindow? }
struct WindowReader: NSViewRepresentable {
 let found: (NSWindow?) -> Void
 final class Probe: NSView {
  var found: ((NSWindow?) -> Void)?
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); found?(window) }
 }
 func makeNSView(context: Context) -> Probe { let view = Probe(); view.found = found; return view }
 func updateNSView(_ view: Probe, context: Context) {}
}
struct Content: View {
 @ObservedObject var e: Engine
 @State private var connection = false
 @State private var editingText = false
 @State private var windowBox = WindowBox()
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
  if e.workspaceOpen { workspace } else { welcome }
 }.frame(minWidth:850,minHeight:570).preferredColorScheme(.dark)
 .background(WindowReader { windowBox.window = $0 })
 .onReceive(NotificationCenter.default.publisher(for:NSWindow.didUpdateNotification)) { _ in let editing = e.isEditingText; if editing != editingText { editingText = editing } }
 .task { if !e.paused { e.start() } }
 .sheet(isPresented:$showConnectionProfile) { ConnectionProfile(engine:e) }
 .sheet(isPresented:$showGuide) { UserGuide() }
 .onAppear { installKeys() }
 .onDisappear { e.stopPolling("Window closed"); if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor=nil } }
 }
 var welcome: some View {
  VStack(spacing:16) {
   Spacer()
   Image(nsImage:NSApp.applicationIconImage).resizable().scaledToFit().frame(width:116,height:116)
   Text("Bildtakt").font(.largeTitle.bold()).foregroundStyle(mint)
   Text("Theatre cue control for Resolume Arena").foregroundStyle(.secondary)
   Button { e.workspaceOpen = true } label: { Label("Create from Running Arena",systemImage:"arrow.triangle.2.circlepath").frame(width:280) }.buttonStyle(.borderedProminent).tint(.blue).disabled(!e.online || e.busy)
   Button { if e.openProject() { e.workspaceOpen = true } } label: { Label("Open Bildtakt Project",systemImage:"folder").frame(width:280) }
   if e.hasAutosave { Button { e.restoreAutosave() } label: { Label("Restore Unsaved Work",systemImage:"clock.arrow.circlepath").frame(width:280) } }
   Button { showConnectionProfile = true } label: { Label("Arena Connection",systemImage:"network").frame(width:280) }
   Button { showGuide = true } label: { Label("User Guide",systemImage:"book").frame(width:280) }
   Text(e.online ? "● Arena available" : "● Waiting for Arena").foregroundStyle(e.online ? .green : .orange)
   Text(e.host).font(.caption.monospaced()).foregroundStyle(.secondary)
   Text(e.status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
   if !e.notice.isEmpty { Text(e.notice).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center) }
   Spacer()
   Text("Bildtakt \(appVersion) · Created by Shagalov").font(.caption).foregroundStyle(.secondary)
  }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(24)
 }
 var workspace: some View { VStack(alignment:.leading,spacing:10) {
  HStack { Text("Bildtakt").font(.title2.bold()).foregroundStyle(mint); Text(e.projectName).foregroundStyle(.secondary).lineLimit(1); Spacer(); Text(e.online ? "● ONLINE" : "● OFFLINE").foregroundStyle(e.online ? .green : .orange); Button("Open") { e.openProject() }.disabled(e.locked); Button("Save") { e.save() }; Toggle("Show Lock",isOn:$e.locked).toggleStyle(.switch); Button { connection.toggle() } label:{ Image(systemName:"gearshape") }.popover(isPresented:$connection) { VStack(alignment:.leading) { Text("Workspace").font(.headline); Button("Arena Connection…") { connection = false; showConnectionProfile = true }.disabled(e.locked || e.busy); Button("Synchronize",action:e.sync).disabled(e.busy || e.locked); if e.paused { Button("Connect to Arena",action:e.resumeConnection) } else { Button("Disconnect from Arena",action:e.pauseConnection).disabled(e.busy || e.fading).help("Release Arena, for example before quitting it") }; Button("User Guide…") { connection = false; showGuide = true }; Button("Keyboard Shortcuts…") { connection = false; showKeys = true }.disabled(e.locked); Button("Global Transport OSC…") { connection = false; showTransportSettings = true }.disabled(e.locked) }.padding(16).frame(width:380) } }
  if e.mismatch { HStack { Image(systemName:"exclamationmark.triangle.fill"); Text("Arena has a different composition open. Your project is unchanged. Open its composition in Arena, or start a new list."); Spacer(); Button("Use Arena’s Composition") { e.newFromArena() }.disabled(e.locked) }.foregroundStyle(.orange).padding(8).background(Color.orange.opacity(0.12)).cornerRadius(5) }
  if !e.notice.isEmpty { HStack { Text(e.notice).fontWeight(.semibold); Spacer(); Button { e.notice = "" } label: { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss message") }.foregroundStyle(.orange).padding(8).background(Color.orange.opacity(0.12)).cornerRadius(5) }
  HStack { ScrollView(.horizontal,showsIndicators:false) { HStack { ForEach(e.decks) { d in Button(d.name) { e.switchDeck(d.id) }.buttonStyle(.borderedProminent).tint(e.chosen == d.id ? Color.blue : Color.gray.opacity(0.35)).disabled(e.busy) } } }; Spacer(); TimelineView(.periodic(from:.now,by:1)) { _ in Text(e.clockText()).monospacedDigit().help("Show running time") }; Button { e.pauseResume() } label: { Image(systemName:e.clockRunning ? "pause.circle" : "play.circle") }.help("Start / pause show timer"); Button { e.resetClock() } label:{Image(systemName:"arrow.counterclockwise")}.help("Reset show timer"); Button("CLEAR ALL", action:e.clearAll).font(.caption.bold()).buttonStyle(.bordered).tint(.red).disabled(!e.online || e.busy).help("Disconnect all playing clips; Auto Follow continues") }
  HStack { Text("MASTER SPEED").font(.caption.bold()); Text(String(format:"%.2f×",speedDragging ? speedDraft : e.speed)).monospacedDigit(); Slider(value:Binding(get:{ speedPosition(speedDraft) },set:{ speedDraft = speedAtPosition($0) }),in:0...100,step:0.1,onEditingChanged:{ editing in speedDragging = editing; if !editing { e.setSpeed(speedDraft) } }).frame(width:150).help("Set Master Speed on release"); Button("1×") { speedDraft = 1; e.setSpeed(1) }.help("Reset speed"); Divider().frame(height:18); Button { e.globalDirection(0) } label:{Image(systemName:"play.fill").rotationEffect(.degrees(180))}.help("Global Play Backward"); Button { e.globalDirection(2) } label:{Image(systemName:"pause.fill")}.help("Global Pause"); Button { e.globalDirection(1) } label:{Image(systemName:"play.fill")}.help("Global Play Forward"); Spacer(); Text(advanced ? "ADVANCED" : "BASIC").font(.caption).foregroundStyle(.secondary) }.disabled(!e.online || e.busy)
  Divider()
  HSplitView { ScrollView { LazyVStack(alignment:.leading,spacing:4) { if e.current != nil { Button { select(Engine.standby) } label: { HStack { Text("000").monospacedDigit(); Text("START / STANDBY"); Spacer(); if e.selected == Engine.standby { Text("SELECTED").font(.caption2.bold()) } }.foregroundStyle(Color.secondary.opacity(0.75)).padding(9).background(e.selected == Engine.standby ? Color.blue.opacity(0.16) : Color.gray.opacity(0.045)).cornerRadius(5) }.buttonStyle(.plain).help("JUMP here to clear playback and prepare the first cue") }; ForEach(e.current?.cues ?? []) { c in Button { select(c.id) } label: { HStack { if let layer = e.topOccupiedLayer(c.column) { ClipThumb(engine:e,key:e.thumbnail(c.column,layer)).frame(width:72,height:42) } else { Text("No preview").font(.system(size:8)).foregroundStyle(.secondary).frame(width:72,height:42).background(Color.black).cornerRadius(4) }; Text(String(format:"%03d",c.column)).monospacedDigit().foregroundStyle(.secondary); Text(c.name).lineLimit(2).opacity(c.skip == true ? 0.45 : 1); if c.skip == true { Text("SKIP").font(.caption2).foregroundStyle(.secondary) }; if !(c.actions ?? []).isEmpty { Image(systemName:"bolt.fill").font(.caption2).foregroundStyle(.secondary) }; Spacer(); if e.live?.deck == e.chosen && e.live?.cue == c.id { Text("LIVE").foregroundStyle(.green).font(.caption.bold()) }; if e.next == c.id { Text("NEXT").foregroundStyle(.yellow).font(.caption.bold()) } }.padding(7).background(e.live?.deck == e.chosen && e.live?.cue == c.id ? Color.green.opacity(0.22) : e.selected == c.id ? Color.blue.opacity(0.22) : Color.gray.opacity(0.08)).cornerRadius(5).overlay(RoundedRectangle(cornerRadius:5).strokeBorder(e.selected == c.id ? Color.blue.opacity(0.85) : Color.clear,lineWidth:1.5)) }.buttonStyle(.plain) } } }.frame(minWidth:260,idealWidth:330)
   ScrollView { VStack(alignment:.leading,spacing:12) { HStack { GroupBox("LIVE · LAST TRIGGER") { Text(e.live?.label ?? "—").font(.title3.bold()).foregroundStyle(.green).frame(maxWidth:.infinity,alignment:.leading) }; GroupBox("NEXT CUE") { Text(upcoming?.name ?? "End of deck").font(.title3.bold()).foregroundStyle(.yellow).frame(maxWidth:.infinity,alignment:.leading) } }
    GroupBox("PREVIEW — NEXT CUE") { if let n = upcoming,let layers = e.occupiedLayers[n.column], !layers.isEmpty { ScrollView(.horizontal) { HStack { ForEach(Array(layers.reversed()),id:\.self) { layer in VStack { ClipThumb(engine:e,key:e.thumbnail(n.column,layer)).frame(width:125,height:75); Text("Layer \(layer)").font(.caption2).foregroundStyle(.secondary) } } } } } else { Text("No preview").foregroundStyle(.secondary).frame(maxWidth:.infinity,minHeight:65) } }
    if let c = cue { GroupBox("CUE EDITOR") { VStack(alignment:.leading) { TextField("Name",text:Binding(get:{c.name},set:{v in e.edit(c.id) { $0.name=v; $0.renamed=true }})); TextEditor(text:Binding(get:{c.notes},set:{v in e.edit(c.id) { $0.notes=v }})).frame(minHeight:90); HStack { Text("Auto Follow (seconds, 0 = manual)"); TextField("Seconds",value:Binding(get:{c.follow},set:{v in e.edit(c.id) { $0.follow=v.isFinite ? max(0,min(v,ShowLogic.maximumFollow)) : 0 }}),format:.number).frame(width:90) } ; if advanced { Toggle("Skip in GO sequence",isOn:Binding(get:{c.skip ?? false},set:{v in e.edit(c.id) { $0.skip=v }})); ActionEditor(cue:c, engine:e) } }.disabled(e.locked) }.id(c.id) }
    if !e.actionMessage.isEmpty { Text(e.actionMessage).font(.caption).foregroundStyle(.orange) }; if advanced, let deadline = e.countdownDeadline { TimelineView(.periodic(from:.now,by:0.1)) { context in HStack { Text("COUNTDOWN"); Spacer(); Text(String(format:"%.1f s",max(0,deadline.timeIntervalSince(context.date)))).monospacedDigit(); Button("Dismiss") { e.countdownDeadline = nil } } } }
    if let deadline = e.followDeadline { TimelineView(.periodic(from:.now,by:0.1)) { context in HStack { Text("AUTO FOLLOW").font(.caption.bold()); Spacer(); Text(String(format:"%.1f s",max(0,deadline.timeIntervalSince(context.date)))).font(.title2.monospacedDigit()).foregroundStyle(.yellow); Button("Cancel",action:e.cancelFollow) } } }
   }.padding(4) }.frame(minWidth:420) }
  GeometryReader { bar in HStack(spacing:10) { Button(action:e.muteToggle) { VStack { Text(e.muted ? "UNMUTE" : "MUTE"); Text(shortcuts.label(.mute)).font(.caption2) }.frame(minWidth:75,minHeight:40) }.buttonStyle(.borderedProminent).tint(.red).disabled(!e.online || e.busy || e.fading); Button(action:e.back) { VStack { Text("BACK").font(.headline); Text(shortcuts.label(.back)).font(.caption2) }.frame(minWidth:135,minHeight:40) }.buttonStyle(.borderedProminent).tint(.gray).disabled(!e.canGoBack); Button { e.go() } label: { VStack(alignment:.leading,spacing:2) { Text("GO  ·  \(shortcuts.label(.go))").font(.title.bold()); Text(upcoming?.name ?? "End of deck").font(.caption) }.frame(width:max(180,(bar.size.width - 360) * 2 / 3),height:48,alignment:.leading).padding(.horizontal,12) }.buttonStyle(.borderedProminent).tint(.green).disabled(!e.online || e.busy || e.next == nil); Button { e.fire(e.selected) } label:{ VStack { Text("JUMP"); Text(shortcuts.label(.jump)).font(.caption2) }.frame(maxWidth:.infinity,minHeight:40) }.buttonStyle(.borderedProminent).tint(.blue).disabled(!e.online || e.busy || e.selected == nil) } }.frame(height:60)
  HStack { Text(e.status); Spacer(); if editingText { Text("KEYBOARD: TEXT EDITING — Esc returns to GO").bold().foregroundStyle(.yellow) }; Text("Bildtakt \(appVersion)") }.font(.caption).foregroundStyle(.secondary)
 }.padding(16).frame(minWidth:850,minHeight:570).preferredColorScheme(.dark).sheet(isPresented:$showKeys,onDismiss:{shortcuts.recording=nil; DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }}) { ShortcutSettings(store:shortcuts) }.sheet(isPresented:$showTransportSettings) { TransportSettings() }.onChange(of:e.speed) { _, value in if !speedDragging { speedDraft = min(10,max(0,value)) } }.onChange(of:e.speedReset) { if !speedDragging { speedDraft = min(10,max(0,e.speed)) } }.onAppear { speedDraft = min(10,max(0,e.speed)) } }
 /// Clicking a cue also ends text editing, so that the GO key works again.
 func select(_ id:String) { windowBox.window?.makeFirstResponder(nil); e.selected = id }
 func installKeys() {
  guard keyMonitor == nil else { return }
  keyMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
   if let command = shortcuts.recording { if event.isARepeat { return nil }; if event.keyCode == 53 { shortcuts.recording=nil } else { shortcuts.assign(command,event) }; return nil }
   guard e.workspaceOpen, let window = windowBox.window, event.window === window, window.isKeyWindow, window.attachedSheet == nil, !connection, NSApp.modalWindow == nil else { return event }
   if e.isEditingText { if event.keyCode == 53 { window.makeFirstResponder(nil); return nil }; return event }
   guard let command=shortcuts.match(event) else { return event }; if event.isARepeat { return nil }
   switch command { case .go: e.go(); case .back: e.back(); case .jump: e.fire(e.selected); case .mute: e.muteToggle(); case .up: e.moveSelection(-1); case .down: e.moveSelection(1); case .cancel: e.cancelFollow(); case .clear: e.clearAll() }
   return nil
  }
 }
}
