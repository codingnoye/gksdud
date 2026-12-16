import AppKit
import Carbon
import CryptoKit

#if TESTS
func runSyncTests() {
    // Messages between machines with the same key, and no others.
    let cipher = SyncCipher("abcde-fghjk"), state = SyncState(clock: 5, origin: "A", source: "com.apple.keylayout.ABC", language: "en")
    let message = SyncMessage(device: "A", name: "Mac", clock: 5, state: state, fresh: true, session: false)
    let sealed = cipher.seal(message)!
    precondition(cipher.open(sealed) == message && SyncCipher("abcde-fghjx").open(sealed) == nil)
    var bent = sealed; bent[bent.count - 1] ^= 1
    precondition(cipher.open(bent) == nil && cipher.open(Data([1, 2, 3])) == nil && cipher.seal(message) != sealed, "A changed or short message is dropped")
    let secret = SyncCipher.random(16)
    precondition(secret.count == 22 && secret != SyncCipher.random(16) && SyncCipher.random(32).count == 43 && !secret.contains("=") && !secret.contains("/"))

    // The newest switch wins, whichever order the two arrive in.
    func heard(_ state: SyncState, from device: String, fresh: Bool = true, session: Bool = false) -> SyncMessage {
        SyncMessage(device: device, name: device, clock: state.clock, state: state, fresh: fresh, session: session)
    }
    var a = SyncLedger(device: "A", nowMs: 1000), b = SyncLedger(device: "B", nowMs: 900), c = SyncLedger(device: "C", nowMs: 1000)
    let first = a.publish(source: "ko", language: "ko", nowMs: 1000)
    precondition(first.clock == 1001 && b.receive(heard(first, from: "A"), mode: .always, inSession: false, now: 0) == .adopt)
    precondition(b.receive(heard(first, from: "A"), mode: .always, inSession: false, now: 0) == .ignore, "The same switch again, as each is sent twice")
    let second = b.publish(source: "en", language: "en", nowMs: 950)
    precondition(second.clock > first.clock, "A switch made after hearing another is newer whatever this machine's clock says")
    precondition(c.receive(heard(second, from: "B"), mode: .always, inSession: false, now: 0) == .adopt
        && c.receive(heard(first, from: "A"), mode: .always, inSession: false, now: 0) == .ignore && c.newest == second, "The older one arriving late")
    precondition(a.receive(heard(second, from: "B"), mode: .always, inSession: false, now: 0) == .adopt && a.newest == second)
    // Two at the same moment: every machine keeps the same one.
    var d = SyncLedger(device: "D", nowMs: 5000), e = SyncLedger(device: "E", nowMs: 5000)
    let fromD = d.publish(source: "ko", language: "ko", nowMs: 5000), fromE = e.publish(source: "en", language: "en", nowMs: 5000)
    precondition(fromD.clock == fromE.clock && d.receive(heard(fromE, from: "E"), mode: .always, inSession: false, now: 0) == .adopt
        && e.receive(heard(fromD, from: "D"), mode: .always, inSession: false, now: 0) == .ignore && d.newest == e.newest)
    // A switch is heard from the machine that made it. Another machine does not pass it on, and is not heard if it does.
    var third = SyncLedger(device: "T", nowMs: 5000)
    precondition(third.receive(heard(fromE, from: "D"), mode: .always, inSession: false, now: 0) == .ignore && third.newest == nil && third.clock >= fromE.clock)
    precondition(d.told("E") == fromE && e.told("D") == fromE && e.told("T") == fromE && third.told("D") == nil, "Its own, or the one it is told's")
    precondition(d.told("T") == nil, "Not a third machine's, nor its own older one: that would take the machine told where neither of the others is")
    // Its own switch said back by another machine is nothing new, unless it has forgotten it, as after it started again.
    precondition(e.receive(heard(fromE, from: "D"), mode: .always, inSession: false, now: 0) == .ignore)
    var restarted = SyncLedger(device: "E", nowMs: 1000)
    precondition(restarted.receive(heard(fromE, from: "D", fresh: false), mode: .always, inSession: false, now: 0) == .adopt && restarted.newest == fromE && restarted.told("D") == fromE)
    // What a machine says now and then brings one that missed a switch up to date.
    var late = SyncLedger(device: "L", nowMs: 9000)
    precondition(late.receive(heard(second, from: "B", fresh: false), mode: .always, inSession: false, now: 0) == .adopt && late.clock >= second.clock)
    precondition(late.receive(SyncMessage(device: "B", name: "B", clock: 20_000, state: nil, fresh: false, session: false), mode: .always, inSession: false, now: 0) == .ignore
        && late.clock == 20_000)
    // During remote sessions only: a session's switches, on the machines of the session.
    var host = SyncLedger(device: "H", nowMs: 1000), idle = SyncLedger(device: "I", nowMs: 1000)
    let entered = a.publish(source: "ko", language: "ko", nowMs: 2000)
    precondition(host.receive(heard(entered, from: "A"), mode: .remote, inSession: true, now: 0) == .ignore, "A switch made outside a session")
    precondition(host.receive(heard(entered, from: "A", fresh: false), mode: .remote, inSession: true, now: 0) == .ignore)
    precondition(host.receive(heard(entered, from: "A", fresh: false, session: true), mode: .remote, inSession: true, now: 0) == .adopt, "Said again by the machine typing here")
    let typed = a.publish(source: "en", language: "en", nowMs: 2100)
    precondition(host.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: true, now: 0) == .adopt)
    precondition(idle.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: false, now: 10) == .hold && idle.newest == nil, "A machine outside the session")
    precondition(idle.sessionBegan(now: 45) == nil, "Held only for a while")
    _ = idle.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: false, now: 10)
    precondition(idle.receive(heard(typed, from: "A", fresh: false, session: true), mode: .remote, inSession: false, now: 35) == .hold
        && idle.sessionBegan(now: 45) == typed, "Said again, it waits on")
    var entering = SyncLedger(device: "N", nowMs: 1000)
    _ = entering.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: false, now: 10)
    precondition(entering.sessionBegan(now: 11) == typed && entering.newest == typed && entering.sessionBegan(now: 11.1) == nil, "The switch sent on the way in applies with the first remote input")
    // An older switch that comes late does not take the place of the newer one waiting.
    var waiting = SyncLedger(device: "W", nowMs: 1000)
    _ = waiting.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: false, now: 10)
    precondition(waiting.receive(heard(entered, from: "A", fresh: false, session: true), mode: .remote, inSession: false, now: 11) == .ignore
        && waiting.sessionBegan(now: 12) == typed)
    var locked = SyncLedger(device: "K", nowMs: 1000)
    precondition(locked.receive(heard(typed, from: "A", session: true), mode: .off, inSession: true, now: 0) == .ignore && locked.newest == nil, "Not taken on the lock screen")

    // Written addresses, IPv4 as IPv6 holds it.
    let v4 = SyncLink.resolve("192.0.2.7"), v6 = SyncLink.resolve("2001:db8::7")
    precondition(v4.count == 1 && SyncLink.text(v4[0]) == "192.0.2.7" && v6.count == 1 && SyncLink.text(v6[0]) == "2001:db8::7")
    precondition(SyncLink.machine(v4[0]) != SyncLink.machine(v6[0]) && SyncLink.machine(v4[0]).count == 16)
    let forwarded = SyncLink.resolve("192.0.2.7:4000"), bracketed = SyncLink.resolve("[2001:db8::7]:4000")
    precondition(forwarded.count == 1 && forwarded != v4 && SyncLink.machine(forwarded[0]) == SyncLink.machine(v4[0]) && SyncLink.text(forwarded[0]) == "192.0.2.7"
        && bracketed.count == 1 && bracketed != v6 && SyncLink.machine(bracketed[0]) == SyncLink.machine(v6[0]), "A port of its own")
    precondition(SyncLink.split("mac.local") == ("mac.local", SyncLink.port) && SyncLink.split("mac.local:70000") == ("mac.local:70000", SyncLink.port))

    // Two machines, each with its own sources.
    Sync.system = false
    let korean = InputSourceIdentity(id: "com.apple.inputmethod.Korean.2SetKorean", language: "ko"),
        abc = InputSourceIdentity(id: "com.apple.keylayout.ABC", language: "en"), us = InputSourceIdentity(id: "com.apple.keylayout.US", language: "en"),
        japanese = InputSourceIdentity(id: "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", language: "ja")
    final class Machine {
        let defaults: UserDefaults, name: String, engine: Engine, delegate: AppDelegate
        struct Sent {
            var packet: SyncPacket, to: [Data]
            var message: SyncMessage { if case .message(let message, _) = packet { return message } else { preconditionFailure("Not a message") } }
            var key: String? { if case .message(_, let key) = packet { return key } else { return nil } }
        }
        var source: InputSourceIdentity, selected: [String] = [], sent: [Sent] = []
        var sync: Sync { delegate.sync }
        var id: String { delegate.sync.ledger.device }
        var peers: [SyncPeer] { delegate.sync.store.peers }
        var front = false, time: TimeInterval = 1000, wall: UInt64 = 1_800_000_000_000
        let address: Data
        init(_ label: String, at host: String, sources: [InputSourceIdentity], mode: SyncMode, device: String? = nil) {
            address = SyncLink.resolve(host)[0]
            name = "io.gksdud.sync-tests.\(label).\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: name)!
            if let device { defaults.set(device, forKey: "sync.device") }
            engine = Engine(defaults: defaults, discover: { [] })
            engine.accessibilityTrusted = { true }; engine.sessionAway = { false }
            delegate = AppDelegate(engine: engine)
            defaults.set(true, forKey: "active"); defaults.set(mode.rawValue, forKey: "sync")
            source = sources[0]
            delegate.sourceCache = (list: sources, layouts: Set(sources.filter { $0.language == "en" }.map(\.id)))
            delegate.remoteFront = { [unowned self] in self.front }
            delegate.sync.current = { [unowned self] in self.source }
            delegate.sync.now = { [unowned self] in self.time }
            delegate.sync.wallMs = { [unowned self] in self.wall }
            delegate.sync.select = { [unowned self] target, _ in self.selected.append(target.id); self.source = target; self.delegate.sync.observe(target) }
            delegate.sync.deliver = { [unowned self] packet, targets in self.sent.append(Sent(packet: packet, to: targets)) }
            delegate.sync.localNames = { [host] }
            delegate.sync.update()
        }
        deinit { defaults.removePersistentDomain(forName: name) }
        func change(_ target: InputSourceIdentity) { source = target; delegate.sync.observe(target) }
    }
    let addressC = SyncLink.resolve("192.0.2.3")[0]
    // What one machine sent since the last time, as far as it went to the other.
    func pass(_ from: Machine, to: Machine) {
        let sent = from.sent; from.sent = []
        for item in sent where item.to.contains(to.address) { to.sync.take(item.packet, from: from.address) }
    }
    func spread(_ from: Machine, to machines: [Machine]) {
        let sent = from.sent; from.sent = []
        for item in sent { for machine in machines where item.to.contains(machine.address) { machine.sync.take(item.packet, from: from.address) } }
    }
    // Probes and offers aside, which go out whenever a device list is open.
    func quiet(_ machine: Machine) { machine.sent.removeAll { if case .message = $0.packet { return false } else { return true } } }
    // What a machine with its list open hands the one at this address.
    func offer(of host: Machine, to address: Data) -> SyncOffer {
        host.sync.candidatesForTests([address]); host.sent = []
        host.sync.take(.probe, from: address)
        guard host.sent.count == 1, host.sent[0].to == [address], case .offer(let text) = host.sent[0].packet, let offer = SyncOffer(text: text) else { preconditionFailure("Answered with an offer") }
        host.sent = []
        return offer
    }
    // With the device list open on both, one machine finds the other and asks with its half of a key. Nothing comes of
    // it until a person accepts there: then the other half comes back, and each is connected once it hears the other
    // with the key.
    func connect(_ joiner: Machine, to host: Machine) {
        joiner.sync.pairing = true; host.sync.pairing = true
        let offer = offer(of: host, to: joiner.address)
        joiner.sync.candidatesForTests([host.address]); joiner.sync.take(.offer(offer.text), from: host.address)
        for name in offer.hosts { joiner.sync.resolvedForTests(name, [host.address]) }
        precondition(joiner.sync.connect(host.id) && joiner.sync.joining[host.id] != nil)
        quiet(joiner)
        let ask = joiner.sent.last!
        precondition(ask.to == [host.address] && ask.key == SyncCipher.invitation(offer.token) && ask.message.join == joiner.sync.localNames()
            && ask.message.half?.count == 43 && ask.message.state == nil)
        pass(joiner, to: host)
        precondition(host.sent.isEmpty && host.sync.asking[joiner.id]?.message.half == ask.message.half && host.sync.settling.isEmpty
            && !host.peers.contains { $0.id == joiner.id }, "Listed, not let in, and no key anywhere")
        precondition(host.sync.accept(joiner.id) && host.sync.asking.isEmpty && !host.sync.accept(joiner.id)); quiet(host)
        precondition(host.sent.count == 1 && host.sent[0].to == [joiner.address] && host.sent[0].key == SyncCipher.invitation(offer.token)
            && host.sent[0].message.half?.count == 43 && host.sent[0].message.half != ask.message.half && host.sent[0].message.state == nil
            && host.sync.settling[joiner.id] != nil && !host.peers.contains { $0.id == joiner.id }, "Its half goes back, and it is connected once the other is heard with the key")
        pass(host, to: joiner); quiet(joiner)
        guard let made = joiner.peers.last, made.id == host.id, made.key.count == 43 else { preconditionFailure("The key, made of the two halves") }
        precondition(joiner.sync.joining.isEmpty && joiner.sent.count == 1 && joiner.sent[0].to == [host.address] && joiner.sent[0].key == made.key && joiner.sent[0].message.greet == true)
        pass(joiner, to: host); quiet(host)
        precondition(host.sync.settling.isEmpty && host.peers.last?.id == joiner.id && host.peers.last?.key == made.key && host.sent.count == 1 && host.sent[0].key == made.key)
        pass(host, to: joiner); quiet(joiner); pass(joiner, to: host); quiet(host)
        precondition(host.sent.isEmpty && made == SyncPeer(id: host.id, name: host.sync.name, hosts: offer.hosts, key: made.key)
            && joiner.sync.devices[host.id] != nil && host.sync.devices[joiner.id] != nil, "Asked once, accepted once")
        joiner.sync.pairing = false; host.sync.pairing = false; joiner.sent = []; host.sent = []
    }
    let one = Machine("one", at: "192.0.2.1", sources: [korean, abc, japanese], mode: .always), two = Machine("two", at: "192.0.2.2", sources: [korean, us], mode: .always)
    precondition(one.delegate.sync.shared == nil && one.sent.isEmpty, "Nothing goes out with no machine known")
    // A machine that was not added is not heard, whatever it seals with.
    one.sync.take(.message(SyncMessage(device: two.id, name: "two", clock: 1, state: nil, fresh: false, session: false), key: "none"), from: two.address)
    one.sync.take(.message(SyncMessage(device: "other", name: "other", clock: 1, state: nil, fresh: false, session: false, join: ["192.0.2.8"], half: SyncCipher.half().text),
                           key: SyncCipher.invitation("guess")), from: addressC)
    precondition(one.sent.isEmpty && one.sync.devices.isEmpty && one.peers.isEmpty && one.sync.asking.isEmpty)
    one.sync.pairing = true
    let own = offer(of: one, to: one.address)
    precondition(own.token.count == 22 && own.hosts == ["192.0.2.1"])
    one.sync.take(.offer(own.text), from: one.address)
    precondition(one.sync.found.isEmpty && !one.sync.connect(one.id), "Its own offer")
    one.sync.pairing = false
    // Two asks one.
    connect(two, to: one)
    let pair = two.peers[0].key
    precondition(one.sync.devices.count == 1 && two.peers == [SyncPeer(id: one.id, name: one.sync.name, hosts: ["192.0.2.1"], key: pair)]
        && one.peers == [SyncPeer(id: two.id, name: two.sync.name, hosts: ["192.0.2.2"], key: pair)], "A key of their own")
    one.change(abc)
    precondition(one.sent.count == 1 && one.sent[0].message.fresh && one.sent[0].message.state?.source == abc.id && one.delegate.sync.shared == abc.id)
    pass(one, to: two)
    precondition(two.selected == [us.id] && two.sent.isEmpty && two.delegate.sync.shared == us.id, "Its own English, and the switch that follows is not sent back")
    two.change(us); precondition(two.sent.isEmpty, "The same source seen again")
    one.change(japanese); pass(one, to: two)
    precondition(two.selected == [us.id] && two.delegate.sync.shared == nil, "A language this machine has no source for")
    two.change(korean); pass(two, to: one)
    precondition(one.selected == [korean.id] && one.source == korean)
    // A switch made here right after one that came from another machine is news all the same.
    one.change(abc); pass(one, to: two)
    precondition(two.selected == [us.id, us.id] && two.sent.isEmpty)
    two.change(korean)
    precondition(two.sent.count == 1 && two.sent[0].message.state?.source == korean.id)
    pass(two, to: one); precondition(one.selected == [korean.id, korean.id])
    // Paused, off or on the lock screen, nothing is sent or taken.
    two.engine.paused = true; two.change(us); precondition(two.sent.isEmpty); two.engine.paused = false
    two.engine.sessionAway = { true }; one.change(abc); pass(one, to: two); one.change(korean); pass(one, to: two)
    precondition(two.source == us && two.selected.count == 2 && two.sent.isEmpty, "The lock screen keeps its source")
    // Back from it, the newest switch it missed applies.
    two.engine.sessionAway = { false }; two.sync.update()
    precondition(two.source == korean && two.selected == [us.id, us.id, korean.id] && two.sent.isEmpty && two.sync.shared == korean.id)
    // A third machine connected to two alone hears two's switches, and none of one's through two.
    let three = Machine("three", at: "192.0.2.3", sources: [abc, korean], mode: .always)
    connect(three, to: two)
    precondition(three.source == abc && three.selected.isEmpty && three.sync.ledger.newest == nil, "Two is where one switched it to, which is one's to tell: three stays until a switch")
    one.change(abc); pass(one, to: two)
    precondition(two.source == us && two.sent.isEmpty, "Taken, and passed on to nobody")
    // Nor with what it says now and then: one hears its own newest switch, and three none, two's own being older.
    two.wall += 30_000; two.sync.update()
    precondition(two.sent.count == 2 && two.sent.first { $0.to == [three.address] }.map { $0.message.state == nil } == true
        && two.sent.first { $0.to == [one.address] }?.message.state?.origin == one.id)
    pass(two, to: three)
    precondition(three.source == abc && three.selected.isEmpty && three.sent.isEmpty)
    two.change(korean); precondition(two.sent.count == 2, "Its own switch goes to both")
    spread(two, to: [one, three]); two.change(us); spread(two, to: [one, three])
    precondition(three.source == abc && one.source == abc && three.selected == [korean.id, abc.id] && one.sent.isEmpty && three.sent.isEmpty)
    // Removed on two: its key is dropped there at once, and three is told to drop it too.
    let shared = two.peers[1].key, rest = SyncCipher.parting(shared)
    precondition(rest.count == 43 && rest != shared && SyncCipher(rest).open(SyncCipher(shared).seal(message)!) == nil, "What is left of a key reads nothing sealed with it")
    two.sync.remove(three.id)
    precondition(two.peers.map(\.id) == [one.id] && two.sync.devices.count == 1 && two.sync.store.left == [SyncLeft(id: three.id, hosts: ["192.0.2.3"], key: rest)]
        && two.sent.count == 1 && two.sent[0].to == [three.address] && two.sent[0].key == rest && two.sent[0].message.leave == true && two.sent[0].message.state == nil)
    // Told so with any other key, or by another machine, three keeps it.
    three.sync.take(.message(two.sent[0].message, key: SyncCipher.parting("another")), from: two.address)
    three.sync.take(.message(SyncMessage(device: one.id, name: "one", clock: 1, state: nil, fresh: false, session: false, leave: true), key: rest), from: one.address)
    precondition(three.peers.count == 1 && three.sent.isEmpty)
    // That was lost, as when three is off: what it sends on with the key is not read on two, and it is told again.
    two.sent = []
    three.change(korean); pass(three, to: two)
    precondition(two.source == us && two.sent.isEmpty && two.sync.devices.count == 1, "Not read, and it was told a moment ago")
    two.time += 2; three.change(abc); pass(three, to: two)
    precondition(two.source == us && two.sent.count == 1 && two.sent[0].to == [three.address] && two.sent[0].key == rest && two.sent[0].message.leave == true)
    pass(two, to: three)
    precondition(three.peers.isEmpty && three.sync.devices.isEmpty && three.sync.store.left.isEmpty
        && three.sent.count == 1 && three.sent[0].to == [two.address] && three.sent[0].key == rest && three.sent[0].message.leave == false, "Gone there too, and it says so")
    pass(three, to: two)
    precondition(two.sync.store.left.isEmpty && two.sent.isEmpty, "Heard, there is nothing left of the key")
    three.change(korean); precondition(three.sent.isEmpty, "Nobody to tell")
    two.time += 30; two.sync.update(); precondition(two.sent.isEmpty)
    two.change(korean); precondition(two.sent.count == 1 && two.sent[0].to == [one.address]); pass(two, to: one)
    // Either asks again, and a person at the other accepts.
    connect(three, to: two)
    precondition(three.peers.count == 1 && two.peers.count == 2 && two.peers[1].key != shared)
    // Removed while both are on, it is gone on both at once.
    two.sync.remove(three.id); pass(two, to: three); pass(three, to: two)
    precondition(three.peers.isEmpty && two.peers.count == 1 && two.sync.store.left.isEmpty && two.sent.isEmpty && three.sent.isEmpty)
    // Told a few times while it does not answer, then only when it is heard writing with the key.
    connect(two, to: three)
    precondition(three.peers.count == 1 && two.peers.count == 2 && three.peers[0].key == two.peers[1].key && two.peers[1].key != pair, "Asked from either one")
    three.sync.remove(two.id); three.sent = []
    three.time += 1; three.sync.update(); precondition(three.sent.isEmpty)
    three.time += 1; three.sync.update()
    precondition(three.sent.count == 1 && three.sent[0].message.leave == true && three.sent[0].to == [two.address])
    three.sent = []; three.time += Sync.eagerLife; three.sync.update(); three.time += 5; three.sync.update()
    precondition(three.sent.isEmpty && three.sync.store.left.count == 1)
    // Removed on the other in the meantime: each hears that the other knows.
    two.sync.remove(three.id); pass(two, to: three)
    precondition(three.sync.store.left.isEmpty && three.sent.count == 1 && three.sent[0].message.leave == false)
    pass(three, to: two); precondition(two.sync.store.left.isEmpty && two.sent.isEmpty && two.peers.count == 1 && three.peers.isEmpty)
    // Connected again, nothing is left of the key before.
    three.sync.remove(two.id); connect(three, to: two); two.sync.remove(three.id); two.sent = []
    precondition(two.sync.store.left.count == 1 && three.peers.count == 1)
    three.sync.remove(two.id); three.sent = []
    connect(two, to: three)
    precondition(two.sync.store.left.isEmpty && three.sync.store.left.isEmpty && two.peers.count == 2 && three.peers.count == 1)
    two.sync.remove(three.id); pass(two, to: three); pass(three, to: two)

    // During remote sessions only.
    let client = Machine("client", at: "192.0.2.1", sources: [korean, abc], mode: .remote), server = Machine("server", at: "192.0.2.2", sources: [korean, abc], mode: .remote)
    connect(server, to: client)
    client.change(abc); precondition(client.sent.isEmpty && !client.delegate.syncPublishes, "This Mac's own switches stay here")
    // The remote desktop app comes to the front: the other machine starts in this one's source.
    client.front = true; client.delegate.sync.controllingBegan()
    precondition(client.sent.count == 1 && client.sent[0].message.session && client.sent[0].message.state?.source == abc.id)
    pass(client, to: server)
    precondition(server.selected.isEmpty, "Not before it is typed on")
    server.delegate.remoteControlled = true; server.delegate.syncSessionBegan()
    precondition(server.selected == [abc.id])
    // The Korean/English key there goes on from the source both are in, though this Mac's own stayed.
    precondition(client.delegate.syncBase == abc && client.delegate.syncToggleTarget(from: abc) == korean)
    client.delegate.syncAnnounce(korean); pass(client, to: server)
    precondition(server.selected == [abc.id, korean.id] && client.delegate.syncBase == korean && client.delegate.syncToggleTarget(from: korean) == abc)
    client.change(abc); precondition(client.sent.isEmpty && client.delegate.syncBase == korean, "While its keys go elsewhere, this Mac's own source is not news")
    client.change(korean)
    // A source chosen on the machine being typed on comes back.
    server.change(abc); pass(server, to: client)
    precondition(client.selected == [abc.id] && client.delegate.syncBase == abc)
    // Where it is goes out again now and then, marked as typing there, as in the answer to a machine it accepts.
    client.sent = []; client.sync.pairing = true
    // A machine that is only its messages: it asks with its half, and has the key once it hears the other half.
    struct Asked { var packet: SyncPacket; var secret: Curve25519.KeyAgreement.PrivateKey; var token: String }
    func asks(_ device: String, at hosts: [String], of host: Machine, from address: Data, token: String? = nil) -> Asked {
        let token = token ?? offer(of: host, to: address).token, half = SyncCipher.half()
        let packet = SyncPacket.message(SyncMessage(device: device, name: device, clock: 1, state: nil, fresh: false, session: false, join: hosts, half: half.text), key: SyncCipher.invitation(token))
        host.sync.take(packet, from: address)
        return Asked(packet: packet, secret: half.secret, token: token)
    }
    func key(of asked: Asked, device: String, with host: Machine) -> String {
        guard let half = host.sent.last?.message.half, let pair = SyncCipher.pair(asked.secret, with: half, token: asked.token, asker: device, accepter: host.id) else { preconditionFailure("The other half") }
        return pair
    }
    func hears(_ device: String, key: String, on host: Machine, from address: Data) {
        host.sync.take(.message(SyncMessage(device: device, name: device, clock: 1, state: nil, fresh: false, session: false, greet: true), key: key), from: address)
    }
    let asked = asks("late", at: ["192.0.2.3"], of: client, from: addressC)
    precondition(client.sent.isEmpty && client.sync.asking["late"] != nil && client.peers.count == 1)
    precondition(client.sync.accept("late")); quiet(client)
    precondition(client.sent.count == 1 && client.sent[0].to == [addressC] && client.sent[0].key == SyncCipher.invitation(asked.token) && client.sent[0].message.state == nil
        && client.peers.count == 1)
    // Its answer lost, the machine asks again and hears the same again, with nobody asked a second time.
    let answered = client.sent[0].message.half
    client.sent = []; client.sync.take(asked.packet, from: addressC)
    precondition(client.sent.count == 1 && client.sent[0].message.half == answered && client.sync.asking.isEmpty && client.peers.count == 1 && client.sync.settling.count == 1)
    // Heard with the key, it is connected and greeted, marked as typing there. Where this machine is now is where the
    // server switched it to since, which is the server's to tell: nothing older is said in its place.
    let lateKey = key(of: asked, device: "late", with: client)
    client.sent = []; hears("late", key: lateKey, on: client, from: addressC)
    precondition(client.peers.count == 2 && client.peers[1].key == lateKey && client.sync.settling.isEmpty
        && client.sent.count == 1 && client.sent[0].to == [addressC] && client.sent[0].key == lateKey && client.sent[0].message.session && !client.sent[0].message.fresh
        && client.sent[0].message.state == nil)
    client.front = false
    precondition(client.delegate.syncBase == nil)
    let askedLater = asks("later", at: ["192.0.2.4:4000"], of: client, from: SyncLink.resolve("192.0.2.5:4000")[0])
    precondition(client.sync.accept("later")); quiet(client)
    let laterKey = key(of: askedLater, device: "later", with: client)
    client.sent = []; hears("later", key: laterKey, on: client, from: SyncLink.resolve("192.0.2.5:4000")[0])
    precondition(client.sent.count == 1 && !client.sent[0].message.session, "No longer typing there")
    precondition(client.delegate.sync.store.peers.last?.hosts == ["192.0.2.4:4000", "192.0.2.5:4000"], "Where it says it is, and where it was heard from")
    client.sync.pairing = false
    // A switch made on the machine typed on that was lost on its way: what that machine says now and then brings the
    // other up to date, as part of the session.
    client.front = true; client.sent = []; server.sent = []
    let before = server.source, there = before.id == korean.id ? abc : korean
    server.change(there); precondition(server.sent.count == 1 && server.sent[0].message.session); server.sent = []
    precondition(client.delegate.syncBase == before)
    server.wall += 30_000; server.sync.update()
    precondition(server.sent.contains { !$0.message.fresh && $0.message.session && $0.message.state?.source == there.id })
    pass(server, to: client); precondition(client.delegate.syncBase == there, "Heard late")
    client.front = false; client.sent = []
    server.delegate.remoteControlled = false; server.change(before)
    precondition(server.sent.isEmpty, "The session over")
    server.wall += 30_000; server.sync.update()
    precondition(!server.sent.contains { $0.message.session }, "Nor said as part of one")
    server.sent = []
    // A host on its lock screen when the machine typing on it comes in: unlocked from there, it starts in that
    // machine's source, as one that was not locked does.
    let visitor = Machine("visitor", at: "192.0.2.51", sources: [korean, abc], mode: .remote), kept = Machine("kept", at: "192.0.2.52", sources: [korean, abc], mode: .remote)
    connect(kept, to: visitor); visitor.sent = []; kept.sent = []
    kept.engine.sessionAway = { true }; kept.sync.update()
    visitor.source = abc; visitor.front = true; visitor.delegate.sync.controllingBegan(); pass(visitor, to: kept)
    kept.delegate.remoteControlled = true; kept.delegate.syncSessionBegan()
    precondition(kept.selected.isEmpty, "Not on the lock screen")
    kept.engine.sessionAway = { false }; kept.sync.update(); kept.time += 1; kept.sync.update()
    precondition(kept.selected == [abc.id] && kept.sync.shared == abc.id, "Back from it")
    // Unlocked with nothing seen of the typing yet, it waits for that.
    kept.delegate.remoteControlled = false; kept.engine.sessionAway = { true }; kept.sync.update()
    visitor.delegate.syncAnnounce(korean); pass(visitor, to: kept)
    kept.engine.sessionAway = { false }; kept.sync.update(); kept.time += 1; kept.sync.update()
    precondition(kept.selected == [abc.id])
    kept.delegate.remoteControlled = true; kept.delegate.syncSessionBegan()
    precondition(kept.selected == [abc.id, korean.id])
    visitor.front = false; kept.delegate.remoteControlled = false
    // A machine is asked only while this one's list is open, and let in only by a person.
    let door = Machine("door", at: "192.0.2.1", sources: [korean, abc], mode: .always), guest = Machine("guest", at: "192.0.2.2", sources: [korean, abc], mode: .always)
    door.sync.pairing = true
    let ticket = offer(of: door, to: guest.address)
    precondition(offer(of: door, to: addressC).token == ticket.token, "The same token while the list stays open")
    _ = asks("guest", at: ["192.0.2.2"], of: door, from: guest.address, token: ticket.token)
    precondition(door.sync.asking.count == 1 && door.peers.isEmpty)
    // One that stops asking is no longer listed.
    door.time += Sync.askLife + 1; door.sync.update()
    precondition(door.sync.asking.isEmpty && !door.sync.accept("guest") && door.peers.isEmpty)
    // The list closed, nobody is listed, and the token handed out ends with it.
    _ = asks("guest", at: ["192.0.2.2"], of: door, from: guest.address, token: ticket.token)
    door.sync.pairing = false
    precondition(door.sync.asking.isEmpty && !door.sync.accept("guest"))
    _ = asks("guest", at: ["192.0.2.2"], of: door, from: guest.address, token: ticket.token)
    door.sync.pairing = true
    _ = asks("guest", at: ["192.0.2.2"], of: door, from: guest.address, token: ticket.token)
    precondition(door.sync.asking.isEmpty && door.peers.isEmpty && offer(of: door, to: guest.address).token != ticket.token)
    door.sync.pairing = false; door.sent = []
    // One accepted that is never heard with the key is not connected. Should it have the key after all, it is told to
    // drop it the next time it writes.
    door.sync.pairing = true
    let silent = asks("silent", at: ["192.0.2.9"], of: door, from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.sync.accept("silent")); quiet(door)
    let unheard = key(of: silent, device: "silent", with: door)
    door.sync.pairing = false; door.sent = []
    door.time += Sync.joinLife; door.sync.update(); precondition(door.sync.settling.count == 1 && door.peers.isEmpty)
    door.time += 1; door.sync.update()
    precondition(door.sync.settling.isEmpty && door.peers.isEmpty && door.sync.takeUnanswered() == "silent" && door.sync.takeUnanswered() == nil
        && door.sync.store.left == [SyncLeft(id: "silent", hosts: ["192.0.2.9"], key: SyncCipher.parting(unheard))])
    door.sent = []; door.time += 3; hears("silent", key: unheard, on: door, from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.peers.isEmpty && door.sync.devices.isEmpty && door.sent.count == 1 && door.sent[0].message.leave == true && door.sent[0].key == SyncCipher.parting(unheard))
    door.sync.take(.message(SyncMessage(device: "silent", name: "silent", clock: 1, state: nil, fresh: false, session: false, leave: false), key: SyncCipher.parting(unheard)),
                   from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.sync.store.left.isEmpty)
    // Removed before it is heard with the key, the same.
    door.sync.pairing = true
    let dropped = asks("dropped", at: ["192.0.2.9"], of: door, from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.sync.accept("dropped")); quiet(door)
    let gone = key(of: dropped, device: "dropped", with: door)
    door.sync.pairing = false; door.sync.remove("dropped"); door.sent = []
    door.time += 3; hears("dropped", key: gone, on: door, from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.peers.isEmpty && door.sync.settling.isEmpty && door.sent.count == 1 && door.sent[0].message.leave == true)
    door.sync.take(.message(SyncMessage(device: "dropped", name: "dropped", clock: 1, state: nil, fresh: false, session: false, leave: true), key: SyncCipher.parting(gone)),
                   from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.sync.store.left.isEmpty); door.sent = []
    // Removed, a machine is not read any more.
    connect(guest, to: door)
    door.sync.remove(guest.id); door.sent = []
    guest.change(abc); pass(guest, to: door)
    precondition(door.source == korean && door.sent.isEmpty && door.sync.devices.isEmpty && door.peers.isEmpty, "Its key is gone here")
    // An answer that comes from a place the machine was not asked at is not believed.
    guest.sync.remove(door.id); guest.sent = []
    guest.sync.pairing = true; door.sync.pairing = true
    let lure = offer(of: door, to: guest.address)
    guest.sync.candidatesForTests([door.address]); guest.sync.take(.offer(lure.text), from: door.address)
    guest.sync.resolvedForTests("192.0.2.1", [door.address])
    precondition(guest.sync.connect(door.id))
    guest.sync.take(.message(SyncMessage(device: door.id, name: "door", clock: 1, state: nil, fresh: false, session: false, half: SyncCipher.half().text), key: SyncCipher.invitation(lure.token)),
                    from: addressC)
    precondition(guest.peers.isEmpty && guest.sync.joining.count == 1)
    guest.sync.remove(door.id); precondition(guest.sync.joining.isEmpty && guest.sync.store.left.count == 1)
    guest.sync.pairing = false; door.sync.pairing = false; guest.sent = []; door.sent = []
    // A machine that asks goes on asking with its list closed, then gives up and says so once.
    guest.sync.pairing = true; door.sync.pairing = true
    let again = offer(of: door, to: guest.address)
    guest.sync.candidatesForTests([door.address]); guest.sync.take(.offer(again.text), from: door.address)
    guest.sync.resolvedForTests("192.0.2.1", [door.address])
    precondition(guest.sync.connect(door.id))
    guest.sync.pairing = false; guest.sent = []
    guest.time += Sync.joinLife; guest.sync.update()
    precondition(guest.sent.count == 1 && guest.sent[0].key == SyncCipher.invitation(again.token) && guest.sync.joining.count == 1)
    guest.sent = []; guest.time += 1; guest.sync.update()
    precondition(guest.sent.isEmpty && guest.sync.joining.isEmpty && guest.sync.takeUnanswered() == door.sync.name && guest.sync.takeUnanswered() == nil)
    // Each asked the other: both people asked, so neither is left to accept. Each machine accepts at once, which makes
    // two keys, and both keep the same one whichever way the messages cross.
    func found(_ host: Machine, by seeker: Machine) {
        let handed = offer(of: host, to: seeker.address)
        seeker.sync.candidatesForTests([host.address]); seeker.sync.take(.offer(handed.text), from: host.address)
        for name in handed.hosts { seeker.sync.resolvedForTests(name, [host.address]) }
    }
    func settled(_ x: Machine, _ y: Machine) -> Bool {
        x.peers.count == 1 && y.peers.count == 1 && x.peers[0].key == y.peers[0].key && x.peers[0].id == y.id && y.peers[0].id == x.id
            && [x, y].allSatisfy { $0.sync.joining.isEmpty && $0.sync.asking.isEmpty && $0.sync.settling.isEmpty && $0.sync.store.left.isEmpty && $0.sync.takeUnanswered() == nil }
    }
    door.sync.pairing = false; door.sync.pairing = true; guest.sync.pairing = true; door.sent = []; guest.sent = []
    found(door, by: guest); found(guest, by: door)
    precondition(guest.sync.connect(door.id) && door.sync.connect(guest.id))
    quiet(guest); quiet(door); pass(guest, to: door)
    precondition(door.sync.asking.isEmpty && door.sync.settling.count == 1 && door.sync.joining.count == 1 && door.peers.isEmpty, "Accepted without a click, and still asking")
    precondition(door.delegate.syncSettings.deviceRows().map(\.stage) == [.settling], "One row for the machine")
    for _ in 0..<3 { quiet(door); pass(door, to: guest); quiet(guest); pass(guest, to: door) }
    precondition(settled(door, guest), "Both asks crossed")
    door.sync.pairing = false; guest.sync.pairing = false
    // One's answer comes before the other's ask: that ask is not listed for a click once they are connected.
    door.sync.remove(guest.id); pass(door, to: guest); pass(guest, to: door)
    precondition(door.peers.isEmpty && guest.peers.isEmpty && door.sync.store.left.isEmpty)
    door.sync.pairing = true; guest.sync.pairing = true; door.sent = []; guest.sent = []
    found(door, by: guest); found(guest, by: door)
    precondition(guest.sync.connect(door.id) && door.sync.connect(guest.id))
    quiet(guest); quiet(door)
    let crossing = door.sent; door.sent = []
    pass(guest, to: door); quiet(door); pass(door, to: guest)
    precondition(guest.peers.count == 1 && guest.sync.joining.isEmpty, "Its own ask was accepted there")
    for item in crossing { guest.sync.take(item.packet, from: door.address) }
    precondition(guest.sync.asking.isEmpty && guest.sync.settling.isEmpty, "What that machine asked before it was connected")
    for _ in 0..<3 { quiet(guest); pass(guest, to: door); quiet(door); pass(door, to: guest) }
    precondition(settled(door, guest))
    door.sync.pairing = false; guest.sync.pairing = false; door.sent = []; guest.sent = []
    // Whichever of the two has the greater ID, and whichever ask arrives first.
    for (index, order) in [(0, 1), (1, 0)].enumerated() {
        let pair = [Machine("low", at: "192.0.2.31", sources: [korean, abc], mode: .always, device: "AAAAAAAA-\(index)"),
                    Machine("high", at: "192.0.2.32", sources: [korean, abc], mode: .always, device: "BBBBBBBB-\(index)")]
        let early = pair[order.0], late = pair[order.1]
        early.sync.pairing = true; late.sync.pairing = true
        found(early, by: late); found(late, by: early)
        precondition(early.sync.connect(late.id) && late.sync.connect(early.id))
        quiet(early); quiet(late); pass(early, to: late)
        precondition(late.sync.settling.count == 1 && late.sync.joining.count == 1)
        for _ in 0..<3 { quiet(late); pass(late, to: early); quiet(early); pass(early, to: late) }
        precondition(settled(early, late), "Both asks crossed, the greater ID \(order.0 == 1 ? "first" : "second")")
    }
    // An ask naming a machine asked from here, from somewhere else: the token goes to any machine that looks, so one
    // of them could. It waits for a click like any other.
    door.sync.remove(guest.id); pass(door, to: guest); pass(guest, to: door)
    door.sync.pairing = true; guest.sync.pairing = true; door.sent = []; guest.sent = []
    found(door, by: guest); found(guest, by: door)
    precondition(door.sync.connect(guest.id))
    let feint = SyncMessage(device: guest.id, name: "guest", clock: 1, state: nil, fresh: false, session: false, join: ["192.0.2.66"], half: SyncCipher.half().text)
    door.sync.take(.message(feint, key: SyncCipher.invitation(guest.sync.found[door.id]!.offer.token)), from: SyncLink.resolve("192.0.2.66")[0])
    precondition(door.sync.settling.isEmpty && door.sync.asking[guest.id] != nil && door.sync.joining[guest.id] != nil && door.peers.isEmpty, "Not accepted by itself")
    door.time += Sync.askLife + 1; door.sync.update(); precondition(door.sync.asking.isEmpty)
    // The real one, shortly before this machine's own ask is over: that ask stays until the two have a key.
    door.time += 50; door.sync.update(); door.sent = []
    precondition(guest.sync.connect(door.id))
    quiet(guest); pass(guest, to: door)
    precondition(door.sync.settling.count == 1 && door.sync.joining.count == 1)
    door.time += 4; door.sync.update(); precondition(door.sync.joining.count == 1 && door.sync.takeUnanswered() == nil, "Past the time it was given")
    for _ in 0..<3 { quiet(door); pass(door, to: guest); quiet(guest); pass(guest, to: door) }
    precondition(settled(door, guest))
    door.sync.pairing = false; guest.sync.pairing = false; door.sent = []; guest.sent = []
    // A command for the source this Mac is in already, while it types on a machine that is elsewhere: that one is told,
    // as from the menu. With both there, there is nothing to tell.
    let hand = Machine("hand", at: "192.0.2.41", sources: [korean, abc], mode: .always), far = Machine("far", at: "192.0.2.42", sources: [korean, abc], mode: .always)
    if let present = hand.delegate.currentSource {
        let other = present.id == korean.id ? abc : korean
        hand.delegate.sourceCache = (list: [present, other], layouts: Set([present, other].filter { $0.language == "en" }.map(\.id)))
        connect(far, to: hand); hand.sent = []
        hand.front = true; hand.delegate.syncAnnounce(other); hand.sent = []
        precondition(hand.delegate.syncBase == other)
        let told = hand.delegate.runCommand(["source", present.id])
        precondition(told.exit == CLI.Exit.ok && told.json["switched"] as? Bool == false && hand.sent.last?.message.state?.source == present.id
            && hand.delegate.syncBase == present, "The machine typed on follows")
        hand.sent = []
        precondition(hand.delegate.runCommand(["source", present.id]).exit == CLI.Exit.ok && hand.sent.isEmpty)
        // A source's own key goes on from the source both are in as well: this Mac's own may have stayed in that source.
        hand.defaults.set(true, forKey: "addedSources"); hand.defaults.set(false, forKey: "preserveCapsLock")
        hand.delegate.syncAnnounce(other); hand.sent = []
        if let key = CGEvent(keyboardEventSource: nil, virtualKey: 80, keyDown: true), hand.delegate.currentSource?.id == present.id {
            precondition(hand.delegate.switchToKeySource(present.id, key: key) && hand.sent.last?.message.state?.source == present.id
                && hand.delegate.syncBase == present, "Told, though this Mac is there already")
            hand.sent = []
            precondition(hand.delegate.switchToKeySource(present.id, key: key) && hand.sent.isEmpty, "Both there")
        }
    }

    // With the device list open on both, a machine finds the other on the tailnet.
    let seeker = Machine("seeker", at: "100.64.0.1", sources: [korean, abc], mode: .always), shown = Machine("shown", at: "100.64.0.2", sources: [korean, abc], mode: .always)
    seeker.sync.candidatesForTests([shown.address]); seeker.sync.update()
    precondition(seeker.sent.isEmpty, "Nothing goes to a machine that is not connected while the list is closed")
    seeker.sync.pairing = true; seeker.sync.update()
    precondition(seeker.sent.count == 1 && seeker.sent[0].packet == .probe && seeker.sent[0].to == [shown.address])
    seeker.sync.update(); precondition(seeker.sent.count == 1, "Asked every few seconds")
    pass(seeker, to: shown); precondition(shown.sent.isEmpty, "Its list is closed")
    shown.sync.pairing = true
    shown.sync.take(.probe, from: addressC); precondition(shown.sent.isEmpty, "Asked from outside the tailnet")
    shown.sync.take(.probe, from: seeker.address); precondition(shown.sent.isEmpty, "Asked from an address of the tailnet's range that Tailscale does not list")
    shown.sync.candidatesForTests([seeker.address])
    seeker.time += 4; seeker.sync.update(); pass(seeker, to: shown)
    guard shown.sent.count == 1, case .offer(let offered) = shown.sent[0].packet, let handed = SyncOffer(text: offered) else { preconditionFailure("Answered with an offer") }
    precondition(shown.sent[0].to == [seeker.address] && handed.id == shown.id && handed.hosts == ["100.64.0.2"])
    seeker.sync.take(.offer(offered), from: addressC); precondition(seeker.sync.found.isEmpty, "An answer from a machine that was not asked")
    pass(shown, to: seeker)
    precondition(Array(seeker.sync.found.keys) == [shown.id] && seeker.sync.found[shown.id]?.address == shown.address)
    seeker.sync.resolvedForTests("100.64.0.2", [shown.address])
    precondition(!seeker.sync.connect("unknown") && seeker.sync.connect(shown.id)); quiet(seeker)
    pass(seeker, to: shown)
    precondition(shown.peers.isEmpty && Array(shown.sync.asking.keys) == [seeker.id] && seeker.peers.isEmpty)
    precondition(shown.sync.accept(seeker.id)); quiet(shown); pass(shown, to: seeker); quiet(seeker); pass(seeker, to: shown)
    quiet(shown); pass(shown, to: seeker); quiet(seeker); pass(seeker, to: shown)
    precondition(seeker.peers.map(\.id) == [shown.id] && shown.peers.map(\.id) == [seeker.id] && seeker.peers[0].key == shown.peers[0].key && seeker.sync.joining.isEmpty)
    // A machine found is listed while it keeps answering.
    seeker.time += Sync.foundLife + 1; seeker.sync.update(); precondition(seeker.sync.found.isEmpty)
    shown.sync.pairing = false; shown.sent = []
    shown.sync.take(.message(SyncMessage(device: "stranger", name: "stranger", clock: 1, state: nil, fresh: false, session: false, join: ["100.64.0.9"], half: SyncCipher.half().text),
                             key: SyncCipher.invitation(handed.token)), from: SyncLink.resolve("100.64.0.9")[0])
    precondition(shown.sent.isEmpty && shown.peers.count == 1 && shown.sync.asking.isEmpty)
    // Sync turned off and on again: the machine that heard this one all along answers at once, so each hears the other.
    seeker.sync.pairing = false; seeker.sent = []
    precondition(seeker.sync.devices[shown.id] != nil && shown.sync.devices[seeker.id] != nil)
    seeker.defaults.set(SyncMode.off.rawValue, forKey: "sync"); seeker.sync.update()
    precondition(seeker.sync.devices.isEmpty && seeker.sent.isEmpty)
    seeker.defaults.set(SyncMode.always.rawValue, forKey: "sync")
    seeker.sync.resolvedForTests("100.64.0.2", [shown.address]); seeker.sync.update()
    precondition(seeker.sent.count == 1 && seeker.sent[0].to == [shown.address] && seeker.sent[0].message.greet == true && !seeker.sent[0].message.fresh)
    // Lost on the way, the greeting is said again soon.
    seeker.sent = []; seeker.time += 1; seeker.wall += 1000; seeker.sync.update(); precondition(seeker.sent.isEmpty)
    seeker.time += 1.5; seeker.wall += 1500; seeker.sync.update()
    precondition(seeker.sent.count == 1 && seeker.sent[0].message.greet == true)
    pass(seeker, to: shown)
    precondition(shown.sent.count == 1 && shown.sent[0].to == [seeker.address] && shown.sent[0].message.greet == nil, "Answered, though this one was heard all along")
    pass(shown, to: seeker)
    precondition(seeker.sync.devices[shown.id] != nil && seeker.sent.count == 1 && seeker.sent[0].message.greet == nil)
    pass(seeker, to: shown); precondition(shown.sent.isEmpty, "And no more")
    seeker.time += 5; seeker.wall += 5000; seeker.sync.update(); precondition(seeker.sent.isEmpty, "Heard, it is written to now and then as before")
    // A machine that stays silent is not written to often for long.
    seeker.defaults.set(SyncMode.off.rawValue, forKey: "sync"); seeker.sync.update()
    seeker.defaults.set(SyncMode.always.rawValue, forKey: "sync")
    seeker.sync.resolvedForTests("100.64.0.2", [shown.address]); seeker.sync.update(); seeker.sent = []
    seeker.time += Sync.eagerLife + 1; seeker.wall += 11_000; seeker.sync.update(); precondition(seeker.sent.isEmpty)
    seeker.time += 10; seeker.wall += 10_000; seeker.sync.update()
    precondition(seeker.sent.count == 1 && seeker.sent[0].message.greet == true)
    pass(seeker, to: shown); pass(shown, to: seeker); seeker.sent = []
    // The source a machine is in when it starts, or when sync comes on, is not a switch: nobody is pulled to it.
    let calm = Machine("calm", at: "192.0.2.21", sources: [korean, abc], mode: .always), keen = Machine("keen", at: "192.0.2.22", sources: [korean, abc], mode: .always)
    calm.sync.observe(calm.source); precondition(calm.sync.ledger.newest == nil && calm.sent.isEmpty)
    connect(calm, to: keen)
    calm.defaults.set(SyncMode.off.rawValue, forKey: "sync"); calm.sync.update(); calm.source = abc
    precondition(calm.sync.shared == nil)
    calm.defaults.set(SyncMode.always.rawValue, forKey: "sync"); calm.sync.observe(abc)
    calm.sync.resolvedForTests("192.0.2.22", [keen.address]); calm.sync.update(); calm.wall += 30_000; calm.sync.update()
    precondition(calm.sync.ledger.newest == nil && !calm.sent.contains { $0.message.fresh || $0.message.state != nil }, "Where it is, said to nobody")
    pass(calm, to: keen); pass(keen, to: calm); calm.sent = []; keen.sent = []
    precondition(keen.source == korean && keen.selected.isEmpty)
    calm.change(korean); precondition(calm.sent.count == 1 && calm.sent[0].message.fresh && calm.sent[0].message.state?.source == korean.id, "The first switch after is news")
    pass(calm, to: keen); precondition(keen.sent.isEmpty && keen.selected.isEmpty, "Already there")
    // A second switch heard before the first landed: the source passed on the way is not news, or the machine that
    // switched twice would be sent back to it.
    keen.sync.select = { [unowned keen] target, _ in keen.selected.append(target.id); keen.source = target }
    calm.change(abc); pass(calm, to: keen); calm.change(korean); pass(calm, to: keen)
    precondition(keen.selected == [abc.id, korean.id] && keen.sync.shared == korean.id)
    keen.sync.observe(abc); precondition(keen.sent.isEmpty, "Passed on the way")
    keen.sync.observe(korean); precondition(keen.sent.isEmpty, "Where the group is")
    keen.sync.select = { [unowned keen] target, _ in keen.selected.append(target.id); keen.source = target; keen.sync.observe(target) }
    keen.change(abc); precondition(keen.sent.count == 1 && keen.sent[0].message.fresh, "Its own switch right after is news")
    pass(keen, to: calm); precondition(calm.source == abc && calm.sent.isEmpty); keen.sent = []
    // The lock screen selects a source of its own and gives the old one back: neither is a switch.
    keen.engine.sessionAway = { true }; keen.sync.update(); keen.change(korean); precondition(keen.sent.isEmpty)
    keen.engine.sessionAway = { false }; keen.change(abc); precondition(keen.sent.isEmpty, "Given back as the lock screen is left")
    keen.sync.update(); keen.time += 1; keen.sync.update()
    keen.change(korean); precondition(keen.sent.count == 1 && keen.sent[0].message.fresh, "Back, a switch is news again")
    pass(keen, to: calm); precondition(calm.source == korean); keen.sent = []; calm.sent = []
    // A switch missed on the lock screen applies once the machine is back, after the lock screen gave its source back.
    keen.engine.sessionAway = { true }; keen.sync.update(); calm.change(abc); pass(calm, to: keen)
    precondition(keen.source == korean && keen.sent.isEmpty)
    keen.engine.sessionAway = { false }; keen.sync.update(); precondition(keen.source == korean, "Not yet")
    keen.time += 1; keen.sync.update()
    precondition(keen.source == abc && keen.sync.shared == abc.id && keen.sent.isEmpty, "Caught up")
    // Not when a switch was made here since.
    keen.engine.paused = true; calm.change(korean); pass(calm, to: keen); keen.engine.paused = false
    keen.wall += 60_000; keen.change(korean); keen.change(abc); keen.sent = []; keen.sync.update()
    precondition(keen.source == abc && keen.sent.allSatisfy { !$0.message.fresh }, "The newer one is its own")
    pass(keen, to: calm); precondition(calm.source == abc, "Said with its next greeting"); calm.sent = []; keen.sent = []
    // The device list stays open while sync goes off and on, and looks again.
    keen.sync.pairing = true; keen.sync.candidatesForTests([calm.address]); keen.sync.update(); keen.sent = []
    keen.defaults.set(SyncMode.off.rawValue, forKey: "sync"); keen.sync.update()
    keen.defaults.set(SyncMode.always.rawValue, forKey: "sync"); keen.sync.update()
    precondition(keen.sync.pairing && keen.sent.contains { $0.packet == .probe }, "Still looking")
    keen.sync.pairing = false; keen.sent = []
    // A command looks for a while, which each further one starts again. The device list looks for as long as it is open.
    keen.sync.look(); precondition(keen.sync.pairing && keen.sync.searching)
    keen.time += 100; keen.sync.look(); keen.time += 100; keen.sync.update(); precondition(keen.sync.pairing && !keen.sync.searching, "Started again by the second")
    keen.time += 30; keen.sync.update(); precondition(!keen.sync.pairing)
    keen.sync.listOpen = true
    keen.time += 500; keen.sync.look(); keen.time += 500; keen.sync.update(); precondition(keen.sync.pairing, "The list is open")
    keen.sync.listOpen = false; precondition(!keen.sync.pairing, "Closed after the command's time was over")
    // Closed before it is over, the command's time goes on.
    keen.sync.look(); keen.sync.listOpen = true; keen.time += 60; keen.sync.listOpen = false; keen.sync.update()
    precondition(keen.sync.pairing)
    keen.time += 70; keen.sync.update(); precondition(!keen.sync.pairing)
    keen.sent = []
    // A machine found is asked where it answered from. Where its offer says it is could be anyone's address.
    let bait = Machine("bait", at: "192.0.2.23", sources: [korean, abc], mode: .always)
    bait.sync.pairing = true; calm.sync.pairing = true
    let said = offer(of: bait, to: calm.address)
    calm.sync.candidatesForTests([bait.address])
    calm.sync.take(.offer(SyncOffer(id: said.id, name: said.name, hosts: ["192.0.2.99"], token: said.token).text), from: bait.address)
    precondition(calm.sync.connect(bait.id) && calm.sync.joining[bait.id]?.hosts == ["192.0.2.23"])
    calm.sync.remove(bait.id); calm.sync.pairing = false; bait.sync.pairing = false; calm.sent = []
    // A clock at its end does not stop a machine.
    var worn = SyncLedger(device: "worn", nowMs: .max)
    precondition(worn.publish(source: abc.id, language: "en", nowMs: 1).clock == .max)
    // The Macs of the tailnet that are on, as Tailscale lists them.
    let status = Data(#"{"Self":{"OS":"macOS","Online":true,"TailscaleIPs":["100.64.0.1"]},"Peer":{"a":{"OS":"macOS","Online":true,"TailscaleIPs":["100.64.0.3","fd7a:115c:a1e0::3"]},"b":{"OS":"macOS","Online":false,"TailscaleIPs":["100.64.0.4"]},"c":{"OS":"linux","Online":true,"TailscaleIPs":["100.64.0.5"]},"d":{"OS":"macOS","Online":true,"TailscaleIPs":["100.64.0.2"]}}}"#.utf8)
    precondition(Tailnet.macs(in: status) == ["100.64.0.2", "100.64.0.3"] && Tailnet.macs(in: Data("{}".utf8)).isEmpty && Tailnet.macs(in: Data()).isEmpty)
    precondition(Tailnet.holds(SyncLink.resolve("100.64.0.1")[0]) && Tailnet.holds(SyncLink.resolve("100.127.255.254:4000")[0]) && Tailnet.holds(SyncLink.resolve("fd7a:115c:a1e0::3")[0])
        && !Tailnet.holds(SyncLink.resolve("100.128.0.1")[0]) && !Tailnet.holds(SyncLink.resolve("192.0.2.1")[0]) && !Tailnet.holds(SyncLink.resolve("2001:db8::7")[0]))
    // An offer as it goes over the port: whole, or not taken.
    let written = SyncOffer(id: "id", name: "noye의 Mac", hosts: ["mac.local", "192.0.2.7"], token: "abcde-fghjk")
    precondition(written.text.hasPrefix("gksdud-sync:") && !written.text.contains("=") && SyncOffer(text: "  " + written.text + "\n") == written)
    precondition(SyncOffer(text: "") == nil && SyncOffer(text: "abcde-fghjk") == nil && SyncOffer(text: String(written.text.dropLast(9))) == nil
        && SyncOffer(text: SyncOffer(id: "id", name: "Mac", hosts: [], token: "token").text) == nil && SyncOffer(text: SyncOffer(id: "id", name: "Mac", hosts: ["a"], token: "").text) == nil)
    print("PASS: sync messages sealed by key, newest switch wins in any order, ties, catching up, remote sessions only, held entry switch, address parsing, asking a machine found on the tailnet while both lists are open, a key made of two halves once a person accepts, connected when both have it, removal dropping the key on both, echo suppression, unmatched languages, lock and pause, a switch told by its machine alone, each asking the other, controlling base and toggle, heard again after off and on")
}
#endif
