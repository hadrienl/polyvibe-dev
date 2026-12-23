import Foundation
import IrohLib

// Essai de #512, jetable. Rien d'autre qu'un écho : aucun lien avec Polyvibe ni ses données.
// Les adresses IP ne sont jamais écrites : le journal de la CI est public.
//
//   probe serve   --seed S --name N [--seconds 600]
//   probe connect --seed S --name N [--count 40] [--expect direct|relay] [--wait 300]

setvbuf(stdout, nil, _IONBF, 0)
let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
  guard let i = arguments.firstIndex(of: "--" + name), i + 1 < arguments.count else { return nil }
  return arguments[i + 1]
}
let seed = option("seed") ?? "x"
let name = option("name") ?? "?"
let alpn = Data("polyvibe-spike-512/echo/1".utf8)
let clock = ContinuousClock()

/// Une clé jetable que les deux programmes déduisent du numéro d'exécution : sans valeur.
func throwawayKey(_ seed: String) -> Data {
  var state: UInt64 = 0xcbf2_9ce4_8422_2325
  for byte in seed.utf8 { state = (state ^ UInt64(byte)) &* 0x100_0000_01b3 }
  return Data(
    (0..<32).map { i in
      state = (state ^ UInt64(i + 1)) &* 0x100_0000_01b3
      return UInt8(truncatingIfNeeded: state >> 32)
    })
}
func ms(_ d: Duration) -> Double {
  Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}
func text(_ v: Double) -> String { String(Int(v.rounded())) }
func kind(_ c: Connection) -> String {
  guard let p = c.paths().first(where: \.isSelected) else { return "none" }
  return p.isRelay ? "relay" : "direct"
}
func describe(_ e: any Error) -> String { (e as? IrohError)?.message() ?? String(describing: e) }
struct Timeout: Error {}
func limited<T: Sendable>(_ s: Double, _ work: @escaping @Sendable () async throws -> T)
  async throws -> T
{
  try await withThrowingTaskGroup(of: T.self) { group in
    group.addTask { try await work() }
    group.addTask {
      try await Task.sleep(for: .seconds(s))
      throw Timeout()
    }
    defer { group.cancelAll() }
    return try await group.next()!
  }
}
func frame(_ d: Data) -> Data {
  var n = UInt32(d.count).bigEndian
  return Data(bytes: &n, count: 4) + d
}
func read(_ r: RecvStream) async throws -> Data {
  let n = try await r.readExact(size: 4).reduce(0) { $0 << 8 | UInt32($1) }
  guard n <= 4 << 20 else { throw Timeout() }
  return try await r.readExact(size: n)
}

func serve(_ incoming: Incoming) async {
  do {
    let c = try await incoming.accept().connect()
    let s = try await c.acceptBi()
    let peer = String(decoding: try await read(s.recv()), as: UTF8.self)
      .filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(40)
    print("SERVED \(name) <- \(peer) key \(c.remoteId().fmtShort()) \(kind(c))")
    do {
      while true { try await s.send().writeAll(buf: frame(try await read(s.recv()))) }
    } catch { print("GONE \(name) <- \(peer) \(kind(c))") }
  } catch { print("serve error: \(describe(error))") }
}

func client() async throws {
  let count = Int(option("count") ?? "40")!
  let deadline = clock.now + .seconds(Double(option("wait") ?? "300")!)
  let target = try SecretKey.fromBytes(bytes: throwawayKey(seed)).public()
  // Sans `--relay`, l'annuaire de n0 (DNS) donne le relais ; avec, chaque relais est essayé.
  let relays = option("relay")?.split(separator: ",").map(String.init) ?? []
  var turn = 0
  while true {
    let relay = relays.isEmpty ? nil : relays[turn % relays.count]
    turn += 1
    let endpoint = try await Endpoint.bind(options: EndpointOptions(preset: presetN0()))
    do {
      let start = clock.now
      let c = try await limited(20) {
        try await endpoint.connect(
          addr: EndpointAddr(id: target, relayUrl: relay, addresses: []), alpn: alpn)
      }
      let connected = ms(clock.now - start)
      let first = kind(c)
      let s = try await c.openBi()
      try await s.send().writeAll(buf: frame(Data(name.utf8)))
      var times: [Double] = []
      var kinds: [String] = []
      let body = Data(repeating: 7, count: 256)
      for _ in 0..<count {
        let t = clock.now
        let back = try await limited(15) {
          try await s.send().writeAll(buf: frame(body))
          return try await read(s.recv())
        }
        guard back == body else { throw Timeout() }
        times.append(ms(clock.now - t))
        kinds.append(kind(c))
        try await Task.sleep(for: .milliseconds(250))
      }
      let big = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0) })
      let t = clock.now
      let same = try await limited(60) {
        async let sent: Void = s.send().writeAll(buf: frame(big))
        let back = try await read(s.recv())
        try await sent
        return back == big
      }
      let bigTime = ms(clock.now - t)
      let sorted = times.sorted()
      print(
        "RESULT \(name) connect_ms=\(text(connected)) first_path=\(first) last_path=\(kind(c)) "
          + "echoes=\(times.count) relay_echoes=\(kinds.filter { $0 == "relay" }.count) "
          + "p50_ms=\(text(sorted[sorted.count / 2])) p95_ms=\(text(sorted[sorted.count * 95 / 100])) "
          + "1MiB_roundtrip_ms=\(text(bigTime)) intact=\(same)")
      let last = kind(c)
      try c.close(errorCode: 0, reason: Data("done".utf8))
      try await endpoint.close()
      if let expected = option("expect"), expected != last || !same {
        print("UNEXPECTED: wanted \(expected)")
        exit(3)
      }
      exit(0)
    } catch {
      print("not yet: \(describe(error))")
      try? await endpoint.close()
      guard clock.now < deadline else { exit(2) }
      try await Task.sleep(for: .seconds(5))
    }
  }
}

if arguments.dropFirst().first == "serve" {
  let endpoint = try await Endpoint.bind(
    options: EndpointOptions(
      preset: presetN0(), secretKey: throwawayKey(seed), alpns: [alpn]))
  await endpoint.online()
  print("ONLINE \(name) \(endpoint.id().fmtShort()) relay \(endpoint.addr().relayUrl() ?? "none")")
  Task { while let i = await endpoint.acceptNext() { Task { await serve(i) } } }
  try await Task.sleep(for: .seconds(Double(option("seconds") ?? "600")!))
  try await endpoint.close()
} else {
  try await client()
}
