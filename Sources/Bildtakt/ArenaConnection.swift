import AppKit

struct ThumbnailKey: Hashable { var url: URL; var stamp: String }

/// A parsed response that is only read after it leaves the background task.
private struct ParsedObject: @unchecked Sendable { let value: [String: Any] }

/// All HTTP traffic to Arena, thumbnails included.
/// Each request uses its own short session and closes its connection afterwards, so Bildtakt never
/// holds an idle connection open while Arena is trying to quit.
@MainActor final class ArenaConnection {
 private let protocolClasses: [AnyClass]?
 private var sessions: [UUID: URLSession] = [:]
 private let images = NSCache<NSString, NSImage>()
 private var activeThumbnails = 0
 private var waitingThumbnails: [CheckedContinuation<Void, Never>] = []

 /// `protocolClasses` lets the tests answer in place of Arena.
 init(protocolClasses: [AnyClass]? = nil) { self.protocolClasses = protocolClasses; images.countLimit = 400 }

 func load(_ url: URL, method: String = "GET", body: Data? = nil) async throws -> Data {
  try Task.checkCancellation()
  var request = URLRequest(url: url, timeoutInterval: 3)
  request.httpMethod = method
  request.httpBody = body
  if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
  let (id, session) = openSession()
  defer { sessions[id] = nil; session.finishTasksAndInvalidate() }
  return try await fetch(request, in: session)
 }

 private func openSession() -> (UUID, URLSession) {
  let config = URLSessionConfiguration.ephemeral
  config.timeoutIntervalForRequest = 3
  config.timeoutIntervalForResource = 3
  config.waitsForConnectivity = false
  if let protocolClasses { config.protocolClasses = protocolClasses }
  let id = UUID(), session = URLSession(configuration: config)
  sessions[id] = session
  return (id, session)
 }

 private func fetch(_ request: URLRequest, in session: URLSession) async throws -> Data {
  let (data, response) = try await session.data(for: request)
  try Task.checkCancellation()
  guard let http = response as? HTTPURLResponse else { throw BildtaktError.unreadableResponse }
  guard (200..<300).contains(http.statusCode) else { throw BildtaktError.http(http.statusCode) }
  return data
 }

 /// Large compositions are parsed away from the main thread.
 func object(_ url: URL) async throws -> [String: Any] {
  let data = try await load(url)
  let parsed = try await Task.detached(priority: .userInitiated) { () throws -> ParsedObject in
   guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BildtaktError.unreadableResponse }
   return ParsedObject(value: object)
  }.value
  try Task.checkCancellation()
  return parsed.value
 }

 /// Small responses, one after another over one connection. Stops as soon as `proceed` says so.
 func objects(_ urls: [URL], while proceed: () -> Bool) async throws -> [[String: Any]] {
  let (id, session) = openSession()
  defer { sessions[id] = nil; session.finishTasksAndInvalidate() }
  var result: [[String: Any]] = []
  for url in urls {
   guard proceed(), !Task.isCancelled else { throw CancellationError() }
   let data = try await fetch(URLRequest(url: url, timeoutInterval: 3), in: session)
   guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BildtaktError.unreadableResponse }
   result.append(object)
  }
  return result
 }

 func cancelAll() {
  let open = Array(sessions.values)
  sessions.removeAll()
  open.forEach { $0.invalidateAndCancel() }
 }

 /// At most two thumbnails load at a time, so they cannot crowd out a cue.
 func image(_ key: ThumbnailKey) async -> NSImage? {
  let name = "\(key.url.absoluteString)|\(key.stamp)" as NSString
  if let known = images.object(forKey: name) { return known }
  if activeThumbnails < 2 { activeThumbnails += 1 } else { await withCheckedContinuation { waitingThumbnails.append($0) } }
  defer { if waitingThumbnails.isEmpty { activeThumbnails -= 1 } else { waitingThumbnails.removeFirst().resume() } }
  guard !Task.isCancelled, let data = try? await load(key.url), let image = NSImage(data: data) else { return nil }
  images.setObject(image, forKey: name)
  return image
 }
}
