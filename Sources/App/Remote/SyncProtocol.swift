import CryptoKit
import Foundation

// Input source sync between the gksdud of several machines. What goes over is the source a switch ends in, never the key:
// a keyboard reaches the other machine through Universal Control or a remote desktop app in its own way, with its own
// delay, and a state can be applied twice or late without switching twice.
enum SyncMode: String, CaseIterable {
    case off, remote, always
    var title: String { self == .off ? "끔" : self == .remote ? "원격 조작 중" : "항상" }
}

// The newest switch wins on every machine: by its clock, then by the machine that made it.
struct SyncState: Codable, Equatable {
    var clock: UInt64
    var origin: String
    var source: String
    var language: String
    func newer(than other: SyncState) -> Bool { clock != other.clock ? clock > other.clock : origin > other.origin }
}

struct SyncMessage: Codable, Equatable {
    var device: String
    var name: String
    var clock: UInt64
    // A switch just made (`fresh`), or the newest one the sender knows, sent now and then for a machine that missed it.
    var state: SyncState?
    var fresh: Bool
    // Made while one machine was typing on another, or said again by the one that is typing there now.
    var session: Bool
    // From a machine asking to be connected, sealed with the token this one handed it: where it is reached.
    var join: [String]? = nil
    // Half of the key of two machines: the asking machine's with what it asks, the other's once a person there accepts.
    // The key is made of the two, and is on neither machine before that.
    var half: String? = nil
    // From a machine that does not hear the one it writes to, as after its sync was turned off and on: answer now.
    var greet: Bool? = nil
    // Sealed with what is left of a key that was dropped: the sender removed this machine (true), or heard that this
    // machine removed it (false).
    var leave: Bool? = nil
}

// Another machine this one syncs with. `key` seals what goes between the two. It is made when a person accepts the
// connection, is known to no third machine, and is dropped on both when either removes the other.
struct SyncPeer: Codable, Equatable {
    var id: String
    var name: String
    var hosts: [String]
    var key: String
}

// A machine removed here that may not have heard so. Its key is gone: `key` is what is left of it, which tells that
// machine and reads nothing.
struct SyncLeft: Codable, Equatable {
    var id: String
    var hosts: [String]
    var key: String
}

// What a machine with its device list open tells the others that look for it: who it is, where it is reached and the
// token to ask it with, good while that list stays open.
struct SyncOffer: Codable, Equatable {
    static let prefix = "gksdud-sync:"
    var id: String
    var name: String
    var hosts: [String]
    var token: String
    var text: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return Self.prefix + SyncCipher.written(data)
    }
    init(id: String, name: String, hosts: [String], token: String) { self.id = id; self.name = name; self.hosts = hosts; self.token = token }
    init?(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.prefix) else { return nil }
        guard let data = SyncCipher.data(String(text.dropFirst(Self.prefix.count))), let offer = try? JSONDecoder().decode(SyncOffer.self, from: data),
              !offer.id.isEmpty, !offer.token.isEmpty, !offer.hosts.isEmpty, offer.hosts.count <= 16 else { return nil }
        self = offer
    }
}

// What goes over the port.
enum SyncPacket: Equatable {
    // Sealed with the key of two machines, with what is left of one that was dropped, or with the token of an offer
    // while one machine asks the other.
    case message(SyncMessage, key: String)
    // A machine with its device list open asks who else has, and is answered with an offer.
    case probe
    case offer(String)
}

// Only a machine with the key reads a message.
struct SyncCipher {
    private let key: SymmetricKey
    init(_ secret: String) { key = SymmetricKey(data: SHA256.hash(data: Data(("gksdud-sync-1:" + secret).utf8))) }
    func seal(_ message: SyncMessage) -> Data? {
        guard let plain = try? JSONEncoder().encode(message) else { return nil }
        return try? ChaChaPoly.seal(plain, using: key).combined
    }
    func open(_ data: Data) -> SyncMessage? {
        guard let box = try? ChaChaPoly.SealedBox(combined: data), let plain = try? ChaChaPoly.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(SyncMessage.self, from: plain)
    }
    static func written(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func data(_ text: String) -> Data? {
        var body = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        return Data(base64Encoded: body)
    }
    static func random(_ count: Int) -> String {
        var random = SystemRandomNumberGenerator()
        return written(Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &random) }))
    }
    // What an offer's token seals with, apart from the keys.
    static func invitation(_ token: String) -> String { "invitation:" + token }
    // A machine's half of a key, made for one asking or one accepting: what it keeps, and what it sends.
    static func half() -> (secret: Curve25519.KeyAgreement.PrivateKey, text: String) {
        let secret = Curve25519.KeyAgreement.PrivateKey()
        return (secret, written(secret.publicKey.rawRepresentation))
    }
    // The key of two machines, the same on both: from the half each kept and the half the other sent, for this token
    // and these two alone.
    static func pair(_ secret: Curve25519.KeyAgreement.PrivateKey, with half: String, token: String, asker: String, accepter: String) -> String? {
        guard let raw = data(half), let other = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw),
              let shared = try? secret.sharedSecretFromKeyAgreement(with: other) else { return nil }
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(token.utf8), sharedInfo: Data("gksdud-sync-pair:\(asker):\(accepter)".utf8), outputByteCount: 32)
        return key.withUnsafeBytes { written(Data($0)) }
    }
    // What is left of a key that was dropped. It reads nothing sealed with the key and does not lead back to it.
    static func parting(_ key: String) -> String { written(Data(SHA256.hash(data: Data(("gksdud-sync-leave:" + key).utf8)))) }
}

// What this machine knows of the group's switches. The clock follows the wall clock and every message heard, so a switch
// made after hearing another always counts as newer.
struct SyncLedger {
    // What the machine typing here said before this one noticed it is being typed on waits this long for that. That
    // machine says it again sooner.
    static let hold: TimeInterval = 30
    let device: String
    private(set) var clock: UInt64
    // The newest state taken here, made here or elsewhere.
    private(set) var newest: SyncState?
    private var held: (state: SyncState, at: TimeInterval)?
    init(device: String, nowMs: UInt64) { self.device = device; clock = nowMs }
    mutating func publish(source: String, language: String, nowMs: UInt64) -> SyncState {
        // A clock at the end, as a machine gone wrong could send, stays there.
        clock = max(clock, nowMs); if clock < .max { clock += 1 }
        let state = SyncState(clock: clock, origin: device, source: source, language: language)
        newest = state; held = nil
        return state
    }
    enum Verdict { case ignore, adopt, hold }
    // A switch is heard from the machine that made it, or as this machine's own said back to it: one machine does not
    // pass on another's. `mode` is off while this machine takes no switches, such as on the lock screen.
    mutating func receive(_ message: SyncMessage, mode: SyncMode, inSession: Bool, now: TimeInterval) -> Verdict {
        clock = max(clock, message.clock)
        guard message.device != device, let state = message.state else { return .ignore }
        clock = max(clock, state.clock)
        guard state.origin == message.device || state.origin == device, newest.map(state.newer(than:)) ?? true else { return .ignore }
        switch mode {
        case .off: return .ignore
        case .always:
            newest = state; held = nil
            return .adopt
        case .remote:
            // Only between the machines of a remote session.
            guard message.session else { return .ignore }
            // One that comes late does not take the place of a newer one waiting. The same one said again waits on.
            guard inSession else {
                if let held, held.state.newer(than: state) { return .ignore }
                held = (state, now); return .hold
            }
            newest = state; held = nil
            return .adopt
        }
    }
    // What a machine is told now and then, for one that missed a switch: the newest here if it or this machine made it.
    // A third machine's switch is its own to tell, and an older one made here would take the machine told somewhere
    // none of the others is.
    func told(_ peer: String) -> SyncState? {
        guard let newest, newest.origin == peer || newest.origin == device else { return nil }
        return newest
    }
    // The first remote input comes after the source the controlling machine sent on its way in, any time later.
    mutating func sessionBegan(now: TimeInterval) -> SyncState? {
        defer { held = nil }
        guard let held, now - held.at < Self.hold, newest.map(held.state.newer(than:)) ?? true else { return nil }
        newest = held.state
        return held.state
    }
}

// The settings, kept with the others.
// What the settings were last read as. Every packet, from anyone, has each key tried on it, so the lists are read again
// only when they change.
final class SyncCache {
    var peers: (data: Data, list: [SyncPeer])?
    var left: (data: Data, list: [SyncLeft])?
}
struct SyncStore {
    let defaults: UserDefaults
    var cache: SyncCache?
    var peers: [SyncPeer] {
        get {
            guard let data = defaults.data(forKey: "sync.devices") else { return [] }
            if let kept = cache?.peers, kept.data == data { return kept.list }
            let list = (try? JSONDecoder().decode([SyncPeer].self, from: data)) ?? []
            cache?.peers = (data, list)
            return list
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "sync.devices") }
    }
    var left: [SyncLeft] {
        get {
            guard let data = defaults.data(forKey: "sync.left") else { return [] }
            if let kept = cache?.left, kept.data == data { return kept.list }
            let list = (try? JSONDecoder().decode([SyncLeft].self, from: data)) ?? []
            cache?.left = (data, list)
            return list
        }
        nonmutating set { if newValue.isEmpty { defaults.removeObject(forKey: "sync.left") } else { defaults.set(try? JSONEncoder().encode(newValue), forKey: "sync.left") } }
    }
    var device: String {
        if let id = defaults.string(forKey: "sync.device") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "sync.device")
        return id
    }
    // More machines to look for than Tailscale lists, for trying this out where there is no tailnet.
    var probes: [String] { defaults.stringArray(forKey: "sync.probe") ?? [] }
}

// The Tailscale on this Mac.
enum Tailnet {
    static let tools = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale"]
    // The addresses of the other Macs of the tailnet that are on. Tailscale knows them without asking the network.
    static func macs() -> [String] {
        guard let tool = tools.first(where: FileManager.default.isExecutableFile(atPath:)) else { return [] }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = ["status", "--json"]
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice; process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return macs(in: data)
    }
    static func macs(in status: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: status) as? [String: Any], let peers = root["Peer"] as? [String: Any] else { return [] }
        let found = peers.values.compactMap { $0 as? [String: Any] }.filter { $0["OS"] as? String == "macOS" && $0["Online"] as? Bool == true }
        return Array(found.compactMap { ($0["TailscaleIPs"] as? [String])?.first }.sorted().prefix(32))
    }
    // An address Tailscale gives out. What is sent there goes to that machine alone, sealed by Tailscale.
    static func holds(_ address: Data) -> Bool {
        let bytes = [UInt8](SyncLink.machine(address))
        guard bytes.count == 16 else { return false }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff { return bytes[12] == 100 && bytes[13] & 0xc0 == 64 }
        return Array(bytes[0..<6]) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]
    }
}

// One UDP socket for both directions and both address families. Addresses are sockaddr_in6 bytes.
final class SyncLink {
    static let port: UInt16 = 26475
    private var descriptor: Int32 = -1
    private var source: DispatchSourceRead?
    var receive: ((Data, Data) -> Void)?
    var isOpen: Bool { descriptor >= 0 }
    deinit { close() }
    func open() -> Bool {
        guard !isOpen else { return true }
        let socket = Darwin.socket(AF_INET6, SOCK_DGRAM, 0)
        guard socket >= 0 else { return false }
        var off: Int32 = 0
        setsockopt(socket, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
        // The programs this app runs must not hold the port.
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC); _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = Self.port.bigEndian; address.sin6_addr = in6addr_any
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        guard bound == 0 else { Darwin.close(socket); return false }
        descriptor = socket
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .main)
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
        self.source = source
        return true
    }
    func close() {
        source?.cancel(); source = nil; descriptor = -1
    }
    private func read() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        // A few at a time: whatever is left calls this again, after the keys and the rest of what the app has to do.
        for _ in 0..<32 where descriptor >= 0 {
            var from = sockaddr_in6(), length = socklen_t(MemoryLayout<sockaddr_in6>.size)
            let count = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length) }
            }
            guard count > 0 else { return }
            from.sin6_flowinfo = 0
            receive?(Data(buffer[0..<count]), Data(bytes: &from, count: MemoryLayout<sockaddr_in6>.size))
        }
    }
    func send(_ data: Data, to address: Data) {
        guard isOpen, address.count == MemoryLayout<sockaddr_in6>.size else { return }
        data.withUnsafeBytes { bytes in
            address.withUnsafeBytes { target in
                _ = sendto(descriptor, bytes.baseAddress, bytes.count, 0, target.bindMemory(to: sockaddr.self).baseAddress, socklen_t(address.count))
            }
        }
    }
    // A port of its own after the name, for a machine reached through a forwarded port: name:port or [IPv6 address]:port.
    static func split(_ host: String) -> (name: String, port: UInt16) {
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") {
            let rest = host[host.index(after: end)...]
            return (String(host[host.index(after: host.startIndex)..<end]), rest.hasPrefix(":") ? UInt16(rest.dropFirst()) ?? port : port)
        }
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, let number = UInt16(parts[1]) { return (String(parts[0]), number) }
        return (host, port)
    }
    // Every address of a host name or a written address, IPv4 ones as IPv6 holds them. This waits for the name server.
    static func resolve(_ host: String) -> [Data] {
        var hints = addrinfo()
        hints.ai_family = AF_INET6; hints.ai_socktype = SOCK_DGRAM; hints.ai_flags = AI_V4MAPPED | AI_ALL
        var list: UnsafeMutablePointer<addrinfo>?
        let (name, port) = split(host)
        guard getaddrinfo(name, String(port), &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var result: [Data] = [], next = list
        while let info = next {
            if info.pointee.ai_family == AF_INET6, let found = info.pointee.ai_addr, Int(info.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var address = found.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                address.sin6_flowinfo = 0
                let data = Data(bytes: &address, count: MemoryLayout<sockaddr_in6>.size)
                if !result.contains(data) { result.append(data) }
            }
            next = info.pointee.ai_next
        }
        return Array(result.prefix(4))
    }
    // The machine an address belongs to, whichever port and interface it came by.
    static func machine(_ address: Data) -> Data {
        guard address.count == MemoryLayout<sockaddr_in6>.size else { return address }
        return address.withUnsafeBytes { withUnsafeBytes(of: $0.load(as: sockaddr_in6.self).sin6_addr) { Data($0) } }
    }
    static func text(_ address: Data) -> String {
        guard address.count == MemoryLayout<sockaddr_in6>.size else { return "" }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let found = address.withUnsafeBytes { getnameinfo($0.bindMemory(to: sockaddr.self).baseAddress, socklen_t(address.count), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) }
        guard found == 0 else { return "" }
        let text = String(cString: name)
        return text.hasPrefix("::ffff:") ? String(text.dropFirst(7)) : text
    }
    // An address as it is written to be reached again: with its port when that is not the usual one.
    static func written(_ address: Data) -> String {
        let name = text(address)
        guard !name.isEmpty, address.count == MemoryLayout<sockaddr_in6>.size else { return "" }
        let number = address.withUnsafeBytes { UInt16(bigEndian: $0.load(as: sockaddr_in6.self).sin6_port) }
        return number == port ? name : name.contains(":") ? "[\(name)]:\(number)" : "\(name):\(number)"
    }
    // What another machine can write to reach this one: its Tailscale address, or without Tailscale its name and the
    // addresses it has.
    static func localNames() -> [String] {
        var names: [String] = [], tailnet: [String] = []
        var host = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        if gethostname(&host, host.count - 1) == 0, case let name = String(cString: host), !name.isEmpty { names.append(name) }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return names }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next {
            next = entry.pointee.ifa_next
            let interface = String(cString: entry.pointee.ifa_name)
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0, entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  // Not the bridges this Mac makes for its virtual machines.
                  !interface.hasPrefix("bridge") else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let name = String(cString: text)
            if interface.hasPrefix("utun"), resolve(name).first.map(Tailnet.holds) == true { tailnet.append(name) }
            else if !name.hasPrefix("169.254.") && !names.contains(name) { names.append(name) }
        }
        return tailnet.isEmpty ? names : tailnet
    }
}
