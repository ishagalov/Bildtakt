import SwiftUI

/// The clips of the next cue. With layer groups in Arena, each group is a column and its layers are
/// stacked as in Arena, the top layer on top. Without groups the clips stand in one row.
struct PreviewPanel: View {
 @ObservedObject var engine: Engine
 let column: Int
 /// Size of the pane around the preview, for "Fit All".
 let pane: CGSize
 @AppStorage("Bildtakt.preview.width") private var chosenWidth = 125.0
 @AppStorage("Bildtakt.preview.fit") private var fit = true

 init(engine: Engine, column: Int, pane: CGSize) { self.engine = engine; self.column = column; self.pane = pane }

 private var occupied: Set<Int> { Set(engine.occupiedLayers[column] ?? []) }
 private var row: [Int] { Array((engine.occupiedLayers[column] ?? []).reversed()) }

 private var fittedWidth: Double {
  let width = Double(pane.width) - 40
  // The editor below should stay visible, so the preview takes at most about half of the pane.
  let height = max(150, Double(pane.height) * 0.5)
  if engine.groups.isEmpty { return min(125, ShowLogic.fittedPreviewWidth(width: width, height: height, columns: row.map { _ in (clips: 1, empty: 0) })) }
  let filled = occupied
  return ShowLogic.fittedPreviewWidth(width: width, height: height, columns: engine.groups.map { group in
   let clips = group.layers.filter { filled.contains($0.index) }.count
   return (clips: clips, empty: group.layers.count - clips)
  })
 }

 var body: some View {
  let width = fit ? fittedWidth : chosenWidth
  VStack(alignment: .leading, spacing: 8) {
   HStack {
    Image(systemName: "photo").font(.caption2).foregroundStyle(.secondary)
    Slider(value: Binding(get: { width }, set: { chosenWidth = $0; fit = false }), in: ShowLogic.previewWidths)
     .frame(maxWidth: 180).accessibilityLabel("Preview size")
    Button("Fit All") { fit = true }.disabled(fit).help("Choose the size so that all clips are visible")
    Spacer()
   }.controlSize(.small)
   ScrollView(.horizontal) {
    if engine.groups.isEmpty {
     HStack(alignment: .top) {
      ForEach(row, id: \.self) { layer in
       VStack {
        clip(layer, width: width)
        Text("Layer \(layer)" + (engine.effectMarks.contains("\(layer)") ? " fx" : "")).font(.caption2).foregroundStyle(.secondary)
       }
      }
     }
    } else {
     HStack(alignment: .bottom, spacing: ShowLogic.previewGap) {
      ForEach(engine.arrangedGroups) { group in stack(group, width: width) }
     }
    }
   }
  }.frame(maxWidth: .infinity, alignment: .leading)
 }

 private func stack(_ group: PreviewGroup, width: Double) -> some View {
  let filled = occupied
  return VStack(alignment: .leading, spacing: ShowLogic.previewRowGap) {
   ForEach(Array(group.layers.reversed())) { layer in
    HStack(spacing: 4) {
     Text("\(layer.index)" + (layer.hasEffects ? " fx" : "")).font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
      .lineLimit(1).frame(width: ShowLogic.previewLabel - 4, alignment: .trailing)
     if filled.contains(layer.index) { clip(layer.index, width: width) }
     else { Capsule().fill(Color.gray.opacity(0.22)).frame(width: width, height: 3) }
    }
    .frame(minHeight: ShowLogic.previewStrip)
    .help(layer.name + (layer.hasEffects ? " — layer effect active" : ""))
   }
   HStack(spacing: 4) {
    if !engine.locked { mover(group, -1, "chevron.left", "Move left") }
    Text(group.name + (group.hasEffects ? " fx" : "")).font(.caption.bold()).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity)
     .help(group.name + (group.hasEffects ? " — group effect active" : ""))
    if !engine.locked { mover(group, 1, "chevron.right", "Move right") }
   }.padding(.leading, ShowLogic.previewLabel).frame(width: width + ShowLogic.previewLabel, height: ShowLogic.previewFooter - 8)
  }
 }

 private func mover(_ group: PreviewGroup, _ step: Int, _ symbol: String, _ label: String) -> some View {
  let end = step < 0 ? engine.arrangedGroups.first?.id : engine.arrangedGroups.last?.id
  return Button { engine.moveGroup(group.id, by: step) } label: { Image(systemName: symbol).font(.caption2) }
   .buttonStyle(.borderless).disabled(end == group.id).help(label).accessibilityLabel("\(label): \(group.name)")
 }

 private func clip(_ layer: Int, width: Double) -> some View {
  ClipThumb(engine: engine, key: engine.thumbnail(column, layer))
   .frame(width: width, height: width * 9 / 16)
   .overlay(alignment: .topTrailing) {
    if engine.effectMarks.contains("\(layer)-\(column)") {
     Text("fx").font(.system(size: 9, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 4).padding(.vertical, 1)
      .background(Color.black.opacity(0.7)).clipShape(RoundedRectangle(cornerRadius: 3)).padding(3).help("Clip effect active")
    }
   }
 }
}
