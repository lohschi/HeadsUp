// Snaps the recorded drive's route to roads, so the replay car doesn't cut across buildings.
//
// The GPS log has points about 40 m apart, but some gaps are up to 2 km, which the replay drew as one straight line.
// For every gap longer than 120 m this asks Apple Maps for driving directions between its two ends and puts the
// road's points in between (only when the road is less than 1.8 times the straight line, so a detour isn't taken).
// Needs internet (Apple Maps). Run once; it rewrites `route` in the replay file and keeps everything else.
//
//   swift Tools/drive-analysis/snap_route.swift CarPilot/Replay/drive-replay.json
import CoreLocation
import Foundation
import MapKit

let path = CommandLine.arguments.dropFirst().first ?? "CarPilot/Replay/drive-replay.json"
let url = URL(fileURLWithPath: path)
var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
let route = (json["route"] as! [[Double]]).map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) }

func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
}

func road(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) async -> [CLLocationCoordinate2D]? {
    let request = MKDirections.Request()
    request.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
    request.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
    request.transportType = .automobile
    for attempt in 0..<3 {
        do {
            let response = try await MKDirections(request: request).calculate()
            guard let poly = response.routes.first?.polyline else { return nil }
            var points = [CLLocationCoordinate2D](repeating: .init(), count: poly.pointCount)
            poly.getCoordinates(&points, range: NSRange(location: 0, length: poly.pointCount))
            return points
        } catch {
            // Apple Maps throttles bursts of requests; wait and try again.
            try? await Task.sleep(nanoseconds: UInt64(2 + attempt * 3) * 1_000_000_000)
        }
    }
    return nil
}

var out: [CLLocationCoordinate2D] = [route[0]]
var snapped = 0, kept = 0
for i in 1..<route.count {
    let a = route[i - 1], b = route[i]
    let straight = metres(a, b)
    if straight > 120, let points = await road(from: a, to: b), points.count > 2 {
        let length = zip(points, points.dropFirst()).map { metres($0, $1) }.reduce(0, +)
        if length < straight * 1.8 {
            out.append(contentsOf: points.dropFirst().dropLast())
            snapped += 1
        } else {
            kept += 1
            print("gap \(i): road \(Int(length)) m vs straight \(Int(straight)) m, kept straight")
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
    }
    out.append(b)
}

json["route"] = out.map { [($0.latitude * 1e6).rounded() / 1e6, ($0.longitude * 1e6).rounded() / 1e6] }
json["note"] = (json["note"] as? String ?? "") + " Gaps in the GPS log are filled with the road between them (Apple Maps)."
let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
try data.write(to: url)
let total = zip(out, out.dropFirst()).map { metres($0, $1) }.reduce(0, +)
print("route: \(route.count) → \(out.count) points, \(snapped) gaps snapped, \(kept) kept straight, \(String(format: "%.1f", total / 1000)) km")
