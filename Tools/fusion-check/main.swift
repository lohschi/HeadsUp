// Self-check for CarPilot/Engine/Fusion.swift with made-up readings. Run from the repo root:
//   swiftc -o /tmp/fusion-check CarPilot/Engine/Fusion.swift CarPilot/Engine/EarRole.swift CarPilot/Engine/ChimeClassifier.swift \
//     CarPilot/Engine/SensorPodLevels.swift CarPilot/Model/SoundKind.swift CarPilot/Model/SoundEvent.swift \
//     Tools/fusion-check/main.swift && /tmp/fusion-check
import Foundation

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String) {
    print(ok ? "PASS" : "FAIL", name, "-", detail)
    if !ok { failures += 1 }
}

func reading(_ pos: EarPosition, aboveQuiet p: Double, hears: [SoundKind] = [.siren], time: Double = 10) -> DeviceReading {
    DeviceReading(deviceID: pos.rawValue, name: pos.title, position: pos.point, time: time,
                  detections: Dictionary(uniqueKeysWithValues: hears.map { ($0, 0.8) }), level: -40 + p, floor: -40)
}

func bearing(_ readings: [DeviceReading], fusion: Fusion = Fusion()) -> FusedSound? {
    fusion.fuse(readings, now: 10.1).first
}

func near(_ a: Double?, _ b: Double, _ tol: Double) -> Bool {
    guard let a else { return false }
    let d = abs(((a - b) + 540).truncatingRemainder(dividingBy: 360) - 180)
    return d <= tol
}

// Three ears around the car.
let ears: [EarPosition] = [.frontLeft, .frontRight, .rear]

if let f = bearing([reading(.frontLeft, aboveQuiet: 10), reading(.frontRight, aboveQuiet: 10), reading(.rear, aboveQuiet: 20)]) {
    check("rear 10 dB louder -> behind", near(f.bearing, 180, 5), "bearing \(f.bearing.map { String(format: "%.0f", $0) } ?? "nil"), strength \(String(format: "%.2f", f.strength)), solid \(f.isSolid)")
}
if let f = bearing([reading(.frontLeft, aboveQuiet: 20), reading(.frontRight, aboveQuiet: 10), reading(.rear, aboveQuiet: 10)]) {
    check("front left 10 dB louder -> ahead left", (f.bearing ?? 0) > 290 && (f.bearing ?? 0) < 345, "bearing \(f.bearing.map { String(format: "%.0f", $0) } ?? "nil")")
}
if let f = bearing([reading(.frontLeft, aboveQuiet: 20), reading(.frontRight, aboveQuiet: 8), reading(.rear, aboveQuiet: 18)]) {
    check("left side louder (front left + rear) -> left", (f.bearing ?? 0) > 235 && (f.bearing ?? 0) < 300, "bearing \(f.bearing.map { String(format: "%.0f", $0) } ?? "nil")")
}
if let f = bearing([reading(.frontLeft, aboveQuiet: 18), reading(.frontRight, aboveQuiet: 18), reading(.rear, aboveQuiet: 6)]) {
    check("both front louder -> ahead", near(f.bearing, 0, 5), "bearing \(f.bearing.map { String(format: "%.0f", $0) } ?? "nil")")
}
if let f = bearing([reading(.frontLeft, aboveQuiet: 12), reading(.frontRight, aboveQuiet: 12.5), reading(.rear, aboveQuiet: 12)]) {
    check("all about equal -> no direction", f.direction == nil, "strength \(String(format: "%.2f", f.strength))")
}
if let f = bearing([reading(.rear, aboveQuiet: 20)]) {
    check("only one phone -> no direction", f.direction == nil, "devices \(f.devices)")
}
if let f = bearing([reading(.frontLeft, aboveQuiet: 10, hears: []), reading(.frontRight, aboveQuiet: 10, hears: []), reading(.rear, aboveQuiet: 22)]) {
    check("only the rear phone recognises it -> still behind", near(f.bearing, 180, 5) && f.hearers == 1 && !f.isSolid, "bearing \(f.bearing.map { String(format: "%.0f", $0) } ?? "nil"), hearers \(f.hearers), solid \(f.isSolid)")
}
let stale = Fusion().fuse([reading(.rear, aboveQuiet: 20, time: 5), reading(.frontLeft, aboveQuiet: 5)], now: 10.1)
check("old readings are ignored", stale.first?.devices == 1, "devices \(stale.first?.devices ?? 0)")

// Calibration: the rear phone is 6 dB less sensitive. After calibration, equal sound gives no direction.
let offsets = Fusion.calibrationOffsets(averageProminence: ["frontLeft": 20, "frontRight": 20, "rear": 14])
var calibrated = Fusion()
calibrated.offsets = offsets ?? [:]
if let f = bearing([reading(.frontLeft, aboveQuiet: 20), reading(.frontRight, aboveQuiet: 20), reading(.rear, aboveQuiet: 14)], fusion: calibrated) {
    check("calibration removes a less sensitive phone's bias", f.direction == nil, "offsets \(offsets ?? [:]), strength \(String(format: "%.2f", f.strength))")
}
check("calibration refuses when too quiet", Fusion.calibrationOffsets(averageProminence: ["a": 1, "b": 2]) == nil, "")


// MARK: Sensor pod (left / right / behind, 25 cm from the middle)

/// Ten packets over the last second (the pod sends 10 a second), each with these dB above floor.
func pod(_ left: Double, _ right: Double, _ rear: Double, until end: Double = 10.05, packets: Int = 10) -> [DeviceReading] {
    // Spelled out step by step: as one flatMap expression, Xcode 26's compiler gives up type-checking it.
    var out: [DeviceReading] = []
    for i in 0..<packets {
        let packet = PodPacket(seq: UInt16(i), millis: UInt32(i * 100), prominence: [left, right, rear], floor: [11, 11, 11], flags: [])
        let time: Double = end - Double(packets - 1 - i) * 0.1
        out += packet.readings(time: time)
    }
    return out
}
func phone(_ p: Double, hears: [SoundKind] = [.siren], at pos: EarPosition = .center, id: String = "this-phone") -> DeviceReading {
    DeviceReading(deviceID: id, name: "This phone", position: pos.point, time: 10,
                  detections: Dictionary(uniqueKeysWithValues: hears.map { ($0, 0.8) }), level: -40 + p, floor: -40)
}
func deg(_ b: Double?) -> String { b.map { String(format: "%.0f", $0) } ?? "nil" }

// Levels as a real source would give them: the sensor facing it loudest, the opposite one quietest.
if let f = bearing(pod(20, 8, 14) + [phone(15)]) {
    check("pod: left loudest -> about 270", near(f.bearing, 270, 10) && f.origin == .pod, "bearing \(deg(f.bearing)), strength \(String(format: "%.2f", f.strength)), solid \(f.isSolid)")
}
if let f = bearing(pod(8, 20, 14) + [phone(15)]) {
    check("pod: right loudest -> about 90", near(f.bearing, 90, 10), "bearing \(deg(f.bearing))")
}
if let f = bearing(pod(10, 10, 20) + [phone(15)]) {
    check("pod: behind loudest -> about 180", near(f.bearing, 180, 10) && f.isSolid, "bearing \(deg(f.bearing)), solid \(f.isSolid)")
}
if let f = bearing(pod(16, 16, 6) + [phone(15)]) {
    check("pod: left = right, rear quietest -> ahead", near(f.bearing, 0, 10), "bearing \(deg(f.bearing))")
}
if let f = bearing(pod(12, 12.5, 12) + [phone(15)]) {
    check("pod: all about equal -> no direction", f.direction == nil && f.origin == .pod, "strength \(String(format: "%.2f", f.strength))")
}
if let f = bearing(pod(20, 8, 14) + [phone(30, at: .frontRight)]) {
    check("pod: this phone's reading is ignored for the direction", near(f.bearing, 270, 10), "phone 30 dB at front right, bearing \(deg(f.bearing))")
}
let podKinds = Fusion().fuse(pod(20, 8, 14) + [phone(9, hears: [.horn])], now: 10.1)
check("pod: kind, confidence and prominence come from the phone",
      podKinds.map(\.kind) == [.horn] && podKinds.first?.confidence == 0.8 && abs((podKinds.first?.prominence ?? 0) - 9) < 0.01,
      "kinds \(podKinds.map(\.kind.rawValue)), confidence \(podKinds.first?.confidence ?? 0), prominence \(podKinds.first?.prominence ?? 0)")
check("pod alone names nothing", Fusion().fuse(pod(20, 8, 14), now: 10.1).isEmpty, "")
if let f = bearing(pod(20, 8, 14) + [phone(15, hears: [])] + [reading(.frontLeft, aboveQuiet: 10, hears: [.siren])]) {
    check("pod: kinds from phone ears too, direction still from the pod", f.kind == .siren && near(f.bearing, 270, 10), "bearing \(deg(f.bearing))")
}

// Source setting
var phonesOnly = Fusion(); phonesOnly.source = .phones
let earsPlusPod = pod(10, 10, 20) + [reading(.frontLeft, aboveQuiet: 20), reading(.frontRight, aboveQuiet: 10), reading(.rear, aboveQuiet: 10)]
if let f = bearing(earsPlusPod, fusion: phonesOnly) {
    check("source phones: pod ignored, phone ears decide", f.origin == .phones && (f.bearing ?? 0) > 290 && (f.bearing ?? 0) < 345, "bearing \(deg(f.bearing))")
}
if let f = bearing(earsPlusPod) {
    check("source automatic: pod wins while connected", f.origin == .pod && near(f.bearing, 180, 10), "bearing \(deg(f.bearing))")
}
let stalePod = pod(10, 10, 20, until: 9.3) + [reading(.frontLeft, aboveQuiet: 20), reading(.frontRight, aboveQuiet: 10), reading(.rear, aboveQuiet: 10)]
if let f = bearing(stalePod) {
    check("source automatic: stale pod -> back to phone ears", f.origin == .phones, "origin \(f.origin), bearing \(deg(f.bearing))")
}
var podOnly = Fusion(); podOnly.source = .pod
if let f = bearing([reading(.frontLeft, aboveQuiet: 20), reading(.frontRight, aboveQuiet: 10), reading(.rear, aboveQuiet: 10)], fusion: podOnly) {
    check("source pod without a pod -> no direction", f.direction == nil && !f.isSolid, "origin \(f.origin)")
}

// Timing: the direction uses the pod's last second, not one 100 ms packet.
let spiky = pod(20, 8, 14, packets: 9) + PodPacket(seq: 9, millis: 900, prominence: [5, 5, 25], floor: [11, 11, 11], flags: []).readings(time: 10.06)
if let f = bearing(spiky + [phone(15)]) {
    check("pod: one loud packet from behind doesn't flip a second of left", near(f.bearing, 270, 30), "bearing \(deg(f.bearing))")
}
let weak = Fusion.podDirection([13.5, 10, 11.75], minimumStrength: Fusion().podMinimumStrength)
check("pod: 3.5 dB left/right difference is a direction but not solid", weak.direction != nil && weak.strength < Fusion.podSolidStrength,
      "strength \(String(format: "%.2f", weak.strength))")

// Packets
let example = Data([0x01, 0x2A, 0x00, 0x10, 0x27, 0x00, 0x00, 0x7B, 0x00, 0x1E, 0x00, 0x3C, 0x00, 0x6E, 0x00, 0x73, 0x00, 0x70, 0x00, 0x04])
let parsed = PodPacket(data: example)
check("packet: example from docs/sensor-pod-ble.md", parsed?.seq == 42 && parsed?.millis == 10000 && parsed?.prominence == [12.3, 3, 6]
      && parsed?.floor == [11, 11.5, 11.2] && parsed?.flags == .calibrated, "\(String(describing: parsed))")
check("packet: encode -> decode", parsed.map { PodPacket(data: $0.encoded()) == $0 } ?? false, "")
check("packet: wrong version or short packet rejected",
      PodPacket(data: Data([0x02] + example.dropFirst())) == nil && PodPacket(data: example.prefix(19)) == nil, "")
let r = parsed!.readings(time: 5)
check("packet: three readings, level - floor = prominence", r.map(\.deviceID) == ["pod-left", "pod-right", "pod-rear"]
      && zip(r, [12.3, 3, 6]).allSatisfy { abs($0.level - $0.floor - $1) < 1e-9 } && r.allSatisfy { $0.detections.isEmpty }, "")

print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
