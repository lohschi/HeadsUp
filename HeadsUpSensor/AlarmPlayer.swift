import AVFoundation
import Foundation

/// Plays a building's fire alarm (`fire-alarm.mp3`, 5.5 s, looped) on the iPhone's current audio output, so a
/// Bluetooth speaker paired with the iPhone plays it. Used by the sensor's "Fake fire alarm" button for demos.
/// The microphone's session (`.playAndRecord` with `.allowBluetoothA2DP` and `.defaultToSpeaker`) already routes
/// playback to a Bluetooth speaker; without the microphone the session is set to `.playback`.
final class AlarmPlayer {
    private var player: AVAudioPlayer?

    /// Starts the alarm, looping until `stop()`. Returns an error text if it can't play.
    @discardableResult
    func play(microphoneRunning: Bool) -> String? {
        stop()
        guard let url = Bundle.main.url(forResource: "fire-alarm", withExtension: "mp3") else { return "fire-alarm.mp3 is missing" }
        do {
            if !microphoneRunning {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
            }
            let player = try AVAudioPlayer(contentsOf: url)
            player.numberOfLoops = -1
            player.volume = 1
            player.prepareToPlay()
            guard player.play() else { return "The alarm didn't start" }
            self.player = player
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func stop() {
        player?.stop()
        player = nil
    }

    /// The current output, e.g. "JBL Flip 5" or "Speaker".
    static var outputName: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "Speaker"
    }
}
