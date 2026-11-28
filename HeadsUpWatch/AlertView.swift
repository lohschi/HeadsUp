import SwiftUI

enum WatchColors {
    static let critical = Color(red: 1.0, green: 0.27, blue: 0.23)
    static let warning = Color(red: 1.0, green: 0.72, blue: 0.0)
    static let ok = Color(red: 0.2, green: 0.84, blue: 0.4)

    static func color(_ urgency: WatchAlert.Urgency) -> Color { urgency == .critical ? critical : warning }
}

/// The watch screen: one calm, full-screen alert, or "All clear". No blinking: colour, icon and text only.
struct AlertView: View {
    @ObservedObject var receiver: AlertReceiver

    var body: some View {
        if let alert = receiver.alert {
            AlertCard(alert: alert, acknowledged: receiver.acknowledged.contains(alert.id), onAcknowledge: receiver.acknowledge)
        } else {
            AllClearView(receiver: receiver)
        }
    }
}

struct AlertCard: View {
    let alert: WatchAlert
    var acknowledged = false
    var onAcknowledge: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color { WatchColors.color(alert.urgency) }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                Image(systemName: alert.symbol)
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 72, height: 72)
                    .background(tint, in: Circle())
                    .accessibilityHidden(true)

                Text(alert.title)
                    .font(.system(size: 22, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(tint)

                DirectionRow(alert: alert)

                Text(alert.hint)
                    .font(.system(size: 15, weight: .medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)

                if alert.isCritical, let onAcknowledge {
                    Button(action: onAcknowledge) {
                        Label(acknowledged ? "Vibration off" : "OK, stop vibrating", systemImage: acknowledged ? "checkmark" : "hand.raised.fill")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .tint(tint)
                    .disabled(acknowledged)
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .background(tint.opacity(0.16).ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: alert.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(alert.isCritical ? "Critical" : "Warning"). \(alert.title). \(alert.directionText). \(alert.hint)")
    }
}

/// Arrow pointing to the sound as seen from the driver's seat (up is ahead), or "In the car" / "Around you".
struct DirectionRow: View {
    let alert: WatchAlert

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if alert.inCabin {
                    Image(systemName: "car.fill")
                } else if let b = alert.bearing {
                    Image(systemName: "arrow.up").rotationEffect(.degrees(b))
                } else {
                    Image(systemName: "dot.radiowaves.left.and.right")
                }
            }
            .font(.system(size: 22, weight: .bold))
            .frame(width: 28, height: 28)
            Text(alert.directionText)
                .font(.system(size: 18, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }
}

struct AllClearView: View {
    @ObservedObject var receiver: AlertReceiver
    @State private var showTests = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(WatchColors.ok)
                    .frame(width: 64, height: 64)
                    .background(WatchColors.ok.opacity(0.18), in: Circle())
                Text("All clear")
                    .font(.system(size: 22, weight: .bold))
                Label(receiver.phoneReachable ? "Listening via iPhone" : "iPhone not connected",
                      systemImage: receiver.phoneReachable ? "iphone.radiowaves.left.and.right" : "iphone.slash")
                    .font(.system(size: 14))
                    .foregroundStyle(receiver.phoneReachable ? Color.secondary : WatchColors.warning)
                if let ends = receiver.driveSessionEnds {
                    Text("Wrist alerts on until \(ends, style: .time)")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else if let problem = receiver.driveSessionProblem {
                    Text(problem)
                        .font(.system(size: 13))
                        .foregroundStyle(WatchColors.warning)
                        .multilineTextAlignment(.center)
                }
                Button("Feel the patterns") { showTests = true }
                    .font(.system(size: 14))
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showTests) { PatternTestList(haptics: receiver.haptics) }
    }
}

/// Lets the driver learn the vibration patterns while parked.
struct PatternTestList: View {
    let haptics: HapticPlayer

    private let kinds: [(String, String, String)] = [
        ("siren", "Siren", "light.beacon.max.fill"),
        ("train", "Train horn", "train.side.front.car"),
        ("screech", "Screeching tyres", "car.rear.and.tire.marks"),
        ("horn", "Car horn", "horn.blast.fill"),
        ("reversing", "Reversing vehicle", "truck.box.fill"),
        ("bike", "Bicycle bell", "bicycle"),
        ("shout", "Shout", "megaphone.fill"),
        ("people", "People", "person.2.fill"),
        ("turnSignal", "Turn signal on", "arrowshape.left.arrowshape.right.fill"),
        ("chime", "Warning chime", "bell.and.waves.left.and.right.fill"),
        ("engineKnock", "Engine knocking", "engine.combustion.fill"),
    ]

    var body: some View {
        List(kinds, id: \.0) { kind in
            Button { haptics.preview(kind: kind.0) } label: { Label(kind.1, systemImage: kind.2) }
        }
        .navigationTitle("Patterns")
    }
}
