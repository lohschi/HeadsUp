import CoreBluetooth
import Foundation

/// Connects to the HeadsUp sensor pod (ESP32 + three sound sensors) over Bluetooth LE and delivers its packets.
/// Scans for the pod's service, connects, subscribes to the levels, and reconnects on its own after a drop.
/// Protocol: docs/sensor-pod-ble.md. Callbacks arrive on the main queue.
///
/// CoreBluetooth doesn't work in the iOS simulator. There, `useFake` (launch argument `-fakeSensorPod`, or the
/// toggle in the Ears setup) produces synthetic packets instead, so the whole chain can be tried without hardware.
final class SensorPodLink: NSObject {
    enum State: Equatable {
        case off
        case unsupported
        case unauthorized
        case poweredOff
        case scanning
        case connecting(String)
        case connected(String)
        case fake

        var title: String {
            switch self {
            case .off: return "Off"
            case .unsupported: return "Bluetooth isn't available here (the simulator can use the fake pod)"
            case .unauthorized: return "Bluetooth not allowed: turn it on in Settings › HeadsUp"
            case .poweredOff: return "Bluetooth is off"
            case .scanning: return "Looking for the pod…"
            case .connecting(let name): return "Connecting to \(name)…"
            case .connected(let name): return "Connected to \(name)"
            case .fake: return "Fake pod (simulated levels)"
            }
        }

        var isConnected: Bool {
            switch self {
            case .connected, .fake: return true
            default: return false
            }
        }
    }

    static let serviceUUID = CBUUID(string: "58FFC4DA-215D-4B18-8375-7776C37C2B84")
    static let levelsUUID = CBUUID(string: "8DDCAF8C-B090-45E0-B673-CDC9926692EF")
    static let commandUUID = CBUUID(string: "EB8BEF33-CD67-4807-BD17-3A10137AFB3E")

    var onPacket: ((PodPacket) -> Void)?
    var onStateChange: ((State) -> Void)?

    private(set) var state: State = .off {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    /// Packets lost on the way (gaps in the sequence number) since connecting.
    private(set) var lostPackets = 0

    /// Synthetic levels instead of Bluetooth.
    var useFake = false {
        didSet {
            guard useFake != oldValue, wanted else { return }
            stopLink()
            startLink()
        }
    }
    /// What the fake pod hears.
    var fakeSound: FakeSensorPod.Sound {
        get { fake.sound }
        set { fake.sound = newValue }
    }

    private var wanted = false
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var command: CBCharacteristic?
    private var lastSeq: UInt16?
    private var lastPacket: TimeInterval = 0
    private var watchdog: Timer?
    private var fake = FakeSensorPod()
    private var fakeTimer: Timer?

    // MARK: Start / stop

    func start() {
        guard !wanted else { return }
        wanted = true
        startLink()
    }

    func stop() {
        guard wanted else { return }
        wanted = false
        stopLink()
    }

    /// Sends a command to the pod. Returns false when no pod is connected.
    @discardableResult
    func send(_ cmd: PodCommand) -> Bool {
        if useFake {
            fake.handle(cmd, now: PeerLink.now)
            return true
        }
        guard let peripheral, let command, peripheral.state == .connected else { return false }
        let type: CBCharacteristicWriteType = command.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(Data([cmd.rawValue]), for: command, type: type)
        return true
    }

    private func startLink() {
        let watchdog = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.checkAlive() }
        RunLoop.main.add(watchdog, forMode: .common)
        self.watchdog = watchdog

        if useFake {
            state = .fake
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.deliver(self.fake.next(now: PeerLink.now))
            }
            RunLoop.main.add(timer, forMode: .common)
            fakeTimer = timer
            return
        }
        if let central {
            centralManagerDidUpdateState(central)
        } else {
            // Creating the manager asks for Bluetooth permission the first time.
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    private func stopLink() {
        watchdog?.invalidate()
        watchdog = nil
        fakeTimer?.invalidate()
        fakeTimer = nil
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        command = nil
        lastSeq = nil
        state = .off
    }

    // MARK: Connection

    private func scan() {
        guard wanted, !useFake, let central, central.state == .poweredOn else { return }
        // A pod that is already connected to iOS (for example by another app) doesn't advertise.
        if let known = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID]).first {
            connect(known)
            return
        }
        state = .scanning
        central.scanForPeripherals(withServices: [Self.serviceUUID], options: nil)
    }

    private func connect(_ p: CBPeripheral) {
        guard let central else { return }
        central.stopScan()
        peripheral = p
        p.delegate = self
        state = .connecting(p.name ?? "HeadsUp-Pod")
        // No timeout: iOS keeps trying until the pod is in range again.
        central.connect(p, options: nil)
    }

    /// Connected but silent for 3 s (pod rebooted without dropping the link, or the subscription got lost): start over.
    private func checkAlive() {
        guard wanted, !useFake, case .connected = state, PeerLink.now - lastPacket > 3 else { return }
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
    }

    private func deliver(_ packet: PodPacket) {
        if let last = lastSeq {
            let gap = Int(packet.seq &- last) - 1
            if gap > 0 && gap < 1000 { lostPackets += gap }
        }
        lastSeq = packet.seq
        lastPacket = PeerLink.now
        onPacket?(packet)
    }
}

extension SensorPodLink: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard wanted, !useFake else { return }
        switch central.state {
        case .poweredOn: scan()
        case .unauthorized: state = .unauthorized
        case .unsupported: state = .unsupported
        case .poweredOff: state = .poweredOff
        default: state = .off
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard wanted, self.peripheral == nil else { return }
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else { return }
        lastSeq = nil
        lostPackets = 0
        lastPacket = PeerLink.now
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        self.peripheral = nil
        scan()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral, wanted else { return }
        command = nil
        // Reconnect to the same pod as soon as it is back; scanning would also find it, but this is faster.
        connect(peripheral)
    }
}

extension SensorPodLink: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.levelsUUID, Self.commandUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            if c.uuid == Self.levelsUUID { peripheral.setNotifyValue(true, for: c) }
            if c.uuid == Self.commandUUID { command = c }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.levelsUUID else { return }
        if characteristic.isNotifying {
            state = .connected(peripheral.name ?? "HeadsUp-Pod")
        } else {
            central?.cancelPeripheralConnection(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.levelsUUID, let data = characteristic.value, let packet = PodPacket(data: data) else { return }
        deliver(packet)
    }
}

/// Synthetic pod packets for the simulator: a sound slowly circling the car, or one from a fixed side.
struct FakeSensorPod {
    enum Sound: String, CaseIterable, Identifiable {
        case circling, left, right, behind, ahead, silent
        var id: String { rawValue }
        var title: String {
            switch self {
            case .circling: return "Circling"
            case .left: return "From the left"
            case .right: return "From the right"
            case .behind: return "From behind"
            case .ahead: return "From ahead"
            case .silent: return "Silent"
            }
        }
        var bearing: Double? {
            switch self {
            case .left: return 270
            case .right: return 90
            case .behind: return 180
            case .ahead: return 0
            case .circling, .silent: return nil
            }
        }
    }

    var sound: Sound = .circling
    private var seq: UInt16 = 0
    private var start: TimeInterval?
    private var calibratingUntil: TimeInterval?
    private var calibrated = false

    /// One sweep around the car takes this long.
    static let circleSeconds = 20.0

    mutating func handle(_ cmd: PodCommand, now: TimeInterval) {
        switch cmd {
        case .calibrate: calibratingUntil = now + 5
        case .resetCalibration: calibrated = false; calibratingUntil = nil
        }
    }

    mutating func next(now: TimeInterval) -> PodPacket {
        if start == nil { start = now }
        let t = now - (start ?? now)
        var flags: PodPacket.Flags = []
        if let until = calibratingUntil {
            if now < until { flags.insert(.calibrating) } else { calibratingUntil = nil; calibrated = true }
        }
        if calibrated { flags.insert(.calibrated) }

        let bearing: Double? = sound == .silent ? nil : (sound.bearing ?? (t / Self.circleSeconds * 360).truncatingRemainder(dividingBy: 360))
        // Like the real pod at close range: about 9 dB above the noise, ±5 dB depending on the side.
        let prominence = PodSensor.allCases.map { s -> Double in
            let noise = Double.random(in: -0.8...0.8)
            guard let b = bearing else { return max(0, 0.8 + noise) }
            let phi = atan2(s.offset.x, s.offset.y)
            return max(0, 9 + 5 * cos(b * .pi / 180 - phi) + noise)
        }
        defer { seq &+= 1 }
        return PodPacket(seq: seq, millis: UInt32(truncatingIfNeeded: Int(t * 1000)), prominence: prominence,
                         floor: [11, 10.5, 11.5], flags: flags)
    }
}
