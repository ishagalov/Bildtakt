import Foundation
import Network

func oscPacket(_ address: String, _ type: String, _ value: String) throws -> Data {
 func string(_ s: String) -> Data { var d = Data(s.utf8); d.append(0); while d.count % 4 != 0 { d.append(0) }; return d }
 var data = string(address)
 var word: UInt32 = 0
 switch type {
 case "Float":
  // German and Russian keyboards produce a decimal comma.
  guard let f = Float(value.replacingOccurrences(of: ",", with: ".")), f.isFinite else { throw URLError(.badURL) }
  data.append(string(",f")); word = f.bitPattern.bigEndian
 case "Int":
  guard let n = Int32(value) else { throw URLError(.badURL) }
  data.append(string(",i")); word = UInt32(bitPattern: n).bigEndian
 case "String":
  guard !value.contains("\0") else { throw URLError(.badURL) }
  data.append(string(",s")); data.append(string(value)); return data
 case "None": data.append(string(",")); return data
 default: throw URLError(.badURL)
 }
 withUnsafeBytes(of: &word) { data.append(contentsOf: $0) }
 return data
}

/// Sends one UDP packet and, for Pulse, a second one 80 ms later. Completion is not an acknowledgement from Arena.
func sendOSCPackets(_ first: Data, then second: Data? = nil, host: String, port: UInt16, onError: @escaping @Sendable (String) -> Void) throws {
 guard port > 0, let endpoint = NWEndpoint.Port(rawValue: port) else { throw URLError(.badURL) }
 let connection = NWConnection(host: NWEndpoint.Host(host), port: endpoint, using: .udp)
 connection.start(queue: .global())
 connection.send(content: first, completion: .contentProcessed { error in
  if let error { connection.cancel(); onError(error.localizedDescription); return }
  guard let second else { connection.cancel(); return }
  DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) {
   connection.send(content: second, completion: .contentProcessed { error in
    connection.cancel()
    if let error { onError(error.localizedDescription) }
   })
  }
 })
 DispatchQueue.global().asyncAfter(deadline: .now() + 3) { connection.cancel() }
}
