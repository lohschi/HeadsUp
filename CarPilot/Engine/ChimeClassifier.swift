import CoreML
import SoundAnalysis

/// Our own Create ML sound classifier for one specific chime (for example the seatbelt warning of the demo car).
///
/// Apple's built-in classifier knows "beep" and "chime" in general, but car chimes are short, quiet and differ by
/// brand. A small model trained on recordings of the actual car is much more reliable for that one sound.
/// Train it with `Tools/ChimeModel/train.swift` (see README-watch.md). The model has two labels:
/// `seatbelt_chime` and `background`. `SoundKind.chime` maps `seatbelt_chime` to the "Warning chime" alert.
///
/// When the model is not in the app bundle, `makeRequest()` returns nil and only Apple's classifier is used.
enum ChimeClassifier {
    /// Label of the chime class in the trained model.
    static let chimeLabel = "seatbelt_chime"
    /// File name of the model in `CarPilot/Engine/` (Xcode compiles `SeatbeltChime.mlmodel` to `.mlmodelc`).
    static let modelName = "SeatbeltChime"

    static var isAvailable: Bool { modelURL != nil }

    private static var modelURL: URL? { Bundle.main.url(forResource: modelName, withExtension: "mlmodelc") }

    /// A classify request for the chime model, or nil when the model is not bundled or cannot be loaded.
    static func makeRequest() -> SNClassifySoundRequest? {
        guard let url = modelURL else { return nil }
        do {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            let model = try MLModel(contentsOf: url, configuration: config)
            let request = try SNClassifySoundRequest(mlModel: model)
            request.overlapFactor = 0.5
            return request
        } catch {
            return nil
        }
    }
}
