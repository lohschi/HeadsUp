import SwiftUI

/// HeadsUp Sensor: the iPhone in the sensor box. It listens (Apple's on-device sound classifier), takes the direction
/// from the ESP32 sensor pod over Bluetooth, and sends both to the HeadsUp display. No map, no alerts.
/// See docs/demo-setup.md.
@main
struct HeadsUpSensorApp: App {
    @StateObject private var box = SensorBox()

    var body: some Scene {
        WindowGroup {
            SensorBoxView(box: box)
                .onAppear { box.start() }
        }
    }
}
