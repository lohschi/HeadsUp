import Foundation

/// Simulated city drive, ported from the browser prototype. Used in Demo mode and for the "trigger a sound" buttons,
/// so the app can be shown without real sirens and tested in the CarPlay simulator.
///
/// The car drives forward at about 13 m/s. Cross streets come every 110 m and a railway runs 50 m to the right.
/// Cabin sounds (turn signal, chime, engine knocking) have no position: they stay with the car until they end.
struct DemoSimulator {
    static let block = 110.0
    static let railX = 50.0

    private let baseSpeed = 13.0
    private let ambientBase = 62.0
    private let threshold = 6.0
    /// Random sounds per minute on a calm city drive.
    private let rates: [(SoundKind, Double)] = [
        (.horn, 1.5), (.bike, 1), (.shout, 0.5), (.people, 0.8), (.siren, 0.5), (.screech, 0.2), (.train, 0.3), (.reversing, 0.3),
        (.turnSignal, 0.1), (.chime, 0.1), (.engineKnock, 0.08),
    ]

    private(set) var t = 0.0
    private(set) var carY = 0.0
    private(set) var ambient = 62.0
    private var sirenIn = 0.0
    private var turnSignalIn = 0.0
    private var nextScene = 50.0

    var speed: Double { baseSpeed * (1 + 0.06 * sin(t * 0.13)) }

    private func rand(_ a: Double, _ b: Double) -> Double { Double.random(in: a..<b) }
    private func side() -> Double { Bool.random() ? -1 : 1 }

    /// Distance to the next cross street at least `minAhead` metres in front of the car.
    private func nextCross(_ minAhead: Double) -> Double {
        let k = ((carY + minAhead) / Self.block).rounded(.up)
        return k * Self.block - carY
    }

    func make(_ kind: SoundKind, id: Int) -> SoundEvent {
        if kind.isInCabin { return makeCabin(kind, id: id) }
        var pos = SIMD2<Double>(0, 0), vel = SIMD2<Double>(0, 0), ground = false, life = 3.0
        switch kind {
        case .siren:
            let r = Double.random(in: 0..<1)
            if r < 0.6 { pos = [side() * rand(1, 4), -rand(70, 100)]; vel = [0, rand(7, 13)]; life = 40 }
            else if r < 0.85 { pos = [-3.5, rand(80, 105)]; vel = [0, -(speed + rand(10, 14))]; life = 40 }
            else { let s = side(); pos = [s * 95, nextCross(30)]; vel = [-s * rand(10, 14), 0]; ground = true; life = 30 }
        case .train:
            pos = [Self.railX, rand(60, 100)]; vel = [0, -rand(2, 5)]; life = 12
        case .screech:
            pos = [rand(-40, 40), nextCross(20)]; ground = true; life = 2.4
        case .horn:
            pos = [Bool.random() ? -3.5 : 0, side() * rand(8, 28)]; life = rand(1.6, 2.8)
        case .reversing:
            pos = [side() * rand(5, 9), rand(-6, 20)]; ground = true; life = 5
        case .bike:
            pos = [2.6, rand(6, 18)]; vel = [0, -max(0, speed - 5)]; life = 6
        case .shout:
            pos = [side() * rand(6, 10), rand(4, 22)]; ground = true; life = 2
        case .people:
            pos = [side() * rand(6, 9), rand(8, 30)]; ground = true; life = 3.5
        case .help:
            pos = [side() * rand(4, 8), rand(-6, 14)]; ground = true; life = 3
        case .turnSignal, .chime, .engineKnock:
            break  // handled by makeCabin
        }
        let d = (pos.x * pos.x + pos.y * pos.y).squareRoot()
        return SoundEvent(id: id, kind: kind, isLive: false, position: pos, velocity: vel, fixedToGround: ground,
                          life: life, distance: d, previousDistance: d, seed: Double.random(in: 0..<100))
    }

    /// A sound inside the car. The demo shows it as if it had already passed `CabinSoundGate` (for example the
    /// turn signal has been ticking for 20 s), so it appears right away.
    private func makeCabin(_ kind: SoundKind, id: Int) -> SoundEvent {
        let life: Double
        switch kind {
        case .turnSignal: life = 10
        case .chime: life = 7
        default: life = 6
        }
        return SoundEvent(id: id, kind: kind, isLive: false, position: nil, life: life, distance: nil,
                          seed: Double.random(in: 0..<100))
    }

    /// Moves the car and every demo sound. Spawns random sounds and replays the scene only when `spawning` is on.
    mutating func update(dt: Double, events: inout [SoundEvent], spawning: Bool, nextID: () -> Int) {
        t += dt
        let sp = speed
        carY += sp * dt
        ambient = ambientBase + 1.5 * sin(t * 0.7) + 0.8 * sin(t * 2.3)

        for i in events.indices where !events[i].isLive {
            var ev = events[i]
            guard var p = ev.position else {
                // Cabin sound: no distance, just how loud it is in the car.
                ev.age += dt
                let db = ev.kind.demoDB + 1.0 * sin(ev.age * 2 + ev.seed)
                ev.prominence = ev.age < 0 ? -1 : db - (ambient + threshold)
                events[i] = ev
                continue
            }
            p.x += ev.velocity.x * dt
            p.y += (ev.velocity.y - (ev.fixedToGround ? sp : 0)) * dt
            ev.position = p
            ev.age += dt
            let d = (p.x * p.x + p.y * p.y).squareRoot()
            ev.distance = d
            if dt > 0 { ev.trendValue += ((d - ev.previousDistance) / dt - ev.trendValue) * 0.15 }
            ev.previousDistance = d
            let db = ev.kind.demoDB - 20 * log10(max(d, 1) / 5) + 1.5 * sin(ev.age * 3 + ev.seed)
            ev.prominence = ev.age < 0 ? -1 : db - (ambient + threshold)
            if ev.age >= ev.life || d >= 125 { ev.age = ev.life }  // mark expired
            events[i] = ev
        }

        guard spawning else { return }

        nextScene -= dt
        if nextScene <= 0 { playScene(events: &events, nextID: nextID) }
        if sirenIn > 0 {
            sirenIn -= dt
            if sirenIn <= 0 {
                var s = make(.siren, id: nextID())
                s.position = [-2.2, -55]; s.velocity = [0, 8]; s.fixedToGround = false; s.life = 40
                events.append(s)
            }
        }
        if turnSignalIn > 0 {
            turnSignalIn -= dt
            if turnSignalIn <= 0 { events.append(make(.turnSignal, id: nextID())) }
        }

        // Never more than two sounds on screen at once.
        let busy = events.filter { !$0.isLive && $0.isVisible && $0.age < $0.life }.count >= 2
        guard !busy else { return }
        for (kind, perMinute) in rates where Double.random(in: 0..<1) < perMinute / 60 * dt {
            if kind.urgency == .critical && (kind == .siren || kind == .train)
                && events.contains(where: { $0.kind.urgency == .critical && $0.age < $0.life }) { continue }
            if kind.isInCabin && events.contains(where: { $0.kind.isInCabin && $0.age < $0.life }) { continue }
            events.append(make(kind, id: nextID()))
        }
    }

    /// The scripted scene: a train on the right, people on the left, then an ambulance from behind.
    /// After the driver pulls over for the ambulance, the turn signal is left on.
    mutating func playScene(events: inout [SoundEvent], nextID: () -> Int) {
        events.removeAll { !$0.isLive }
        var train = make(.train, id: nextID())
        train.position = [Self.railX, 70]; train.velocity = [0, -3]; train.life = 12; train.age = 0.5
        var people = make(.people, id: nextID())
        people.position = [-7, 14]; people.fixedToGround = true; people.life = 3.5; people.age = -2.5  // appears a moment later
        events.append(train)
        events.append(people)
        sirenIn = 13
        turnSignalIn = 37
        nextScene = 50
    }
}
