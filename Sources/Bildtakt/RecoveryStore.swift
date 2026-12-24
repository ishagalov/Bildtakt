import Foundation

/// Copies of unsaved work in Application Support/Bildtakt.
struct RecoveryStore {
 let folder: URL
 static var standard: RecoveryStore {
  let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
  return RecoveryStore(folder: base.appendingPathComponent("Bildtakt", isDirectory: true))
 }
 var autosave: URL { folder.appendingPathComponent("Unsaved.bildtakt") }
 var hasAutosave: Bool { FileManager.default.fileExists(atPath: autosave.path) }

 func writeAutosave(_ show: Show) throws { try write(show, to: autosave) }
 func removeAutosave() { try? FileManager.default.removeItem(at: autosave) }

 /// A dated copy, made before programming would be dropped. The 20 newest are kept.
 @discardableResult func writeCopy(_ show: Show) throws -> URL {
  let format = DateFormatter()
  format.locale = Locale(identifier: "en_US_POSIX")
  format.dateFormat = "yyyy-MM-dd HH-mm-ss-SSS"
  let url = folder.appendingPathComponent("Recovery \(format.string(from: Date())).bildtakt")
  try write(show, to: url)
  let copies = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
   .filter { $0.lastPathComponent.hasPrefix("Recovery ") }
   .sorted { $0.lastPathComponent > $1.lastPathComponent }
  copies.dropFirst(20).forEach { try? FileManager.default.removeItem(at: $0) }
  return url
 }

 private func write(_ show: Show, to url: URL) throws {
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try JSONEncoder().encode(show).write(to: url, options: .atomic)
 }
}
