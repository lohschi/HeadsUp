// Puts the two takes of Tools/demo/record-drive.sh into one demo video: the iPhone on the left in a phone frame, the
// CarPlay screen on the right in a car-display frame, a label under each, on a dark 1920 × 1080 background.
// The sound is the phone take's (both takes have the same). Both takes start at the same point of the drive.
//
//   swift Tools/demo/compose.swift <phone.mp4> <carplay.mp4> <out.mp4> [<phone lead> <carplay lead> [<cut at>]]
//
// Lining up: the leads are how many seconds after the drive started each recording began (record-drive.sh measures
// them, to within a few tenths). With `cut at` (seconds after the drive starts that its first cut comes), the moment
// the map jumps is looked for in both videos around where the leads put it, and the takes are lined up on that frame.
import AVFoundation
import AppKit
import QuartzCore

let args = CommandLine.arguments
guard [4, 6, 7].contains(args.count) else {
    print("usage: compose.swift <phone.mp4> <carplay.mp4> <out.mp4> [<phone lead> <carplay lead> [<cut at>]]")
    exit(2)
}
let phone = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let carplay = AVURLAsset(url: URL(fileURLWithPath: args[2]))
let out = URL(fileURLWithPath: args[3])

let canvas = CGSize(width: 1920, height: 1080)
let background = CGColor(red: 0x0B / 255, green: 0x0E / 255, blue: 0x11 / 255, alpha: 1)

let phoneVideo = try await phone.loadTracks(withMediaType: .video).first!
let carVideo = try await carplay.loadTracks(withMediaType: .video).first!
let phoneSize = try await phoneVideo.load(.naturalSize)
let carSize = try await carVideo.load(.naturalSize)
/// The moment the picture jumps within `around` ± 0.8 s (the map moving to the cut's next place), to about 1/60 s.
func findJump(in asset: AVAsset, around: Double) async throws -> Double? {
    let g = AVAssetImageGenerator(asset: asset)
    g.maximumSize = CGSize(width: 96, height: 96)
    let tol = CMTime(value: 1, timescale: 120)
    g.requestedTimeToleranceBefore = tol
    g.requestedTimeToleranceAfter = tol
    let end = try await asset.load(.duration).seconds - 0.2
    func pixels(at t: Double) async throws -> [UInt8] {
        let (img, _) = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600))
        var px = [UInt8](repeating: 0, count: 48 * 48)
        let ctx = CGContext(data: &px, width: 48, height: 48, bitsPerComponent: 8, bytesPerRow: 48,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: 48, height: 48))
        return px
    }
    func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        zip(a, b).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
    }
    func scan(_ times: [Double]) async throws -> [(Double, Double)] {
        var out: [(Double, Double)] = [], last: [UInt8]?
        for t in times {
            let p = try await pixels(at: t)
            if let last { out.append((t, diff(last, p))) }
            last = p
        }
        return out
    }
    let window = try await scan(Array(stride(from: max(0, around - 0.8), to: min(end, around + 0.8), by: 1.0 / 60)))
    // The first clear change, not the biggest: right after the jump the new place's map loads in, which can change
    // the picture even more.
    guard let biggest = window.map(\.1).max(), biggest > 2,
          let jump = window.first(where: { $0.1 > max(2, biggest * 0.4) }) else { return nil }
    return jump.0
}

let leads = args.count >= 6 ? (Double(args[4]) ?? 0, Double(args[5]) ?? 0) : (0, 0)
let cutAt = args.count == 7 ? Double(args[6]) : nil
var phoneShift = 0.0, carShift = 0.0, how = "no line-up"
if let cutAt, let pj = try await findJump(in: phone, around: cutAt - leads.0),
   let cj = try await findJump(in: carplay, around: cutAt - leads.1) {
    // Trim the video that reached the cut later by the difference.
    if pj > cj { phoneShift = pj - cj } else { carShift = cj - pj }
    how = String(format: "lined up on the cut at %.2f s / %.2f s", pj, cj)
} else if leads != (0, 0) {
    let latest = max(leads.0, leads.1)
    phoneShift = latest - leads.0
    carShift = latest - leads.1
    how = "lined up by start times"
}
let phoneTrim = CMTime(seconds: phoneShift, preferredTimescale: 600)
let carTrim = CMTime(seconds: carShift, preferredTimescale: 600)
let duration = min(try await phone.load(.duration) - phoneTrim, try await carplay.load(.duration) - carTrim)
let range = CMTimeRange(start: .zero, duration: duration)

let composition = AVMutableComposition()
let p = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
try p.insertTimeRange(CMTimeRange(start: phoneTrim, duration: duration), of: phoneVideo, at: .zero)
let c = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
try c.insertTimeRange(CMTimeRange(start: carTrim, duration: duration), of: carVideo, at: .zero)
if let sound = try await phone.loadTracks(withMediaType: .audio).first {
    let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
    try a.insertTimeRange(CMTimeRange(start: phoneTrim, duration: duration), of: sound, at: .zero)
}

// Layout: phone 900 px high on the left, CarPlay 1200 px wide on the right, both centred vertically.
let phoneScale = 900 / phoneSize.height
let phoneRect = CGRect(x: 150, y: (canvas.height - 900) / 2, width: phoneSize.width * phoneScale, height: 900)
let carScale = 1200 / carSize.width
let carRect = CGRect(x: 640, y: (canvas.height - carSize.height * carScale) / 2, width: 1200, height: carSize.height * carScale)

func place(_ track: AVCompositionTrack, scale: CGFloat, in rect: CGRect) -> AVMutableVideoCompositionLayerInstruction {
    let i = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
    i.setTransform(CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)), at: .zero)
    return i
}
let instruction = AVMutableVideoCompositionInstruction()
instruction.timeRange = range
instruction.backgroundColor = background
instruction.layerInstructions = [place(p, scale: phoneScale, in: phoneRect), place(c, scale: carScale, in: carRect)]

// Frames and labels drawn over the video (stroke only, so the screens stay visible).
let parent = CALayer()
parent.frame = CGRect(origin: .zero, size: canvas)
parent.isGeometryFlipped = true
let videoLayer = CALayer()
videoLayer.frame = parent.frame
parent.addSublayer(videoLayer)

func frame(around rect: CGRect, radius: CGFloat, body: CGFloat) {
    let bodyLayer = CAShapeLayer()
    let r = rect.insetBy(dx: -body / 2, dy: -body / 2)
    bodyLayer.path = CGPath(roundedRect: r, cornerWidth: radius + body / 2, cornerHeight: radius + body / 2, transform: nil)
    bodyLayer.fillColor = nil
    bodyLayer.strokeColor = CGColor(red: 0.07, green: 0.08, blue: 0.09, alpha: 1)
    bodyLayer.lineWidth = body
    parent.addSublayer(bodyLayer)
    let edge = CAShapeLayer()
    let e = rect.insetBy(dx: -body, dy: -body)
    edge.path = CGPath(roundedRect: e, cornerWidth: radius + body, cornerHeight: radius + body, transform: nil)
    edge.fillColor = nil
    edge.strokeColor = CGColor(red: 0.26, green: 0.29, blue: 0.32, alpha: 1)
    edge.lineWidth = 2.5
    parent.addSublayer(edge)
}
frame(around: phoneRect, radius: 58, body: 16)   // the phone's screen corners, scaled
frame(around: carRect, radius: 22, body: 18)

func label(_ text: String, under rect: CGRect) {
    // Drawn into an image: text layers aren't rendered when a video is exported.
    let size = CGSize(width: 400, height: 44), scale: CGFloat = 2
    let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 30, weight: .semibold),
        .foregroundColor: NSColor(red: 0.62, green: 0.67, blue: 0.71, alpha: 1),
        .paragraphStyle: style,
    ]
    NSAttributedString(string: text, attributes: attributes).draw(in: CGRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    let layer = CALayer()
    layer.contents = ctx.makeImage()
    layer.frame = CGRect(x: rect.midX - size.width / 2, y: rect.maxY + 30, width: size.width, height: size.height)
    parent.addSublayer(layer)
}
label("iPhone", under: phoneRect)
label("CarPlay", under: carRect)

let video = AVMutableVideoComposition()
video.renderSize = canvas
video.frameDuration = CMTime(value: 1, timescale: 30)
video.instructions = [instruction]
video.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)

try? FileManager.default.removeItem(at: out)
guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
    print("can't export"); exit(1)
}
export.videoComposition = video
try await export.export(to: out, as: .mp4)
print("\(out.lastPathComponent): \(String(format: "%.1f", duration.seconds)) s, iPhone + CarPlay side by side"
      + String(format: " (%@: phone trimmed %.2f s, CarPlay %.2f s)", how, phoneShift, carShift))
