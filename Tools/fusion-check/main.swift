// Self-check for CarPilot/Engine/Fusion.swift with made-up readings. Run from the repo root:
//   swiftc -o /tmp/fusion-check CarPilot/Engine/Fusion.swift CarPilot/Engine/EarRole.swift CarPilot/Engine/ChimeClassifier.swift \
//     CarPilot/Model/SoundKind.swift CarPilot/Model/SoundEvent.swift Tools/fusion-check/main.swift && /tmp/fusion-check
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

print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
