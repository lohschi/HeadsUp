// Gets a driving route from Apple Maps: start -> via -> end. Prints JSON with the polyline.
import Foundation
import MapKit
import CoreLocation

func geocode(_ q: String) async throws -> CLLocationCoordinate2D {
    let p = try await CLGeocoder().geocodeAddressString(q)
    guard let c = p.first?.location?.coordinate else { throw NSError(domain: "geocode", code: 1) }
    FileHandle.standardError.write("\(q) -> \(c.latitude), \(c.longitude)\n".data(using: .utf8)!)
    return c
}
func leg(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) async throws -> MKRoute {
    let r = MKDirections.Request()
    r.source = MKMapItem(placemark: MKPlacemark(coordinate: a)); r.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
    r.transportType = .automobile
    let res = try await MKDirections(request: r).calculate()
    return res.routes[0]
}
let args = Array(CommandLine.arguments.dropFirst())
Task {
    do {
        var pts: [CLLocationCoordinate2D] = []
        for q in args { pts.append(try await geocode(q)); try await Task.sleep(nanoseconds: 300_000_000) }
        var coords: [[Double]] = []; var dist = 0.0; var time = 0.0; var names: [String] = []
        for i in 0..<(pts.count - 1) {
            let r = try await leg(pts[i], pts[i + 1])
            dist += r.distance; time += r.expectedTravelTime
            names += r.steps.map(\.instructions).filter { !$0.isEmpty }
            var c = [CLLocationCoordinate2D](repeating: .init(), count: r.polyline.pointCount)
            r.polyline.getCoordinates(&c, range: NSRange(location: 0, length: r.polyline.pointCount))
            coords += c.map { [($0.latitude * 1e6).rounded() / 1e6, ($0.longitude * 1e6).rounded() / 1e6] }
        }
        let out: [String: Any] = ["distance_m": dist.rounded(), "expected_s": time.rounded(), "steps": names, "coords": coords]
        print(String(data: try JSONSerialization.data(withJSONObject: out), encoding: .utf8)!)
        exit(0)
    } catch { FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!); exit(1) }
}
RunLoop.main.run()
