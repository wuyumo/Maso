import AVFoundation
import CoreGraphics
import Foundation

// On-device camera coaching for the set that is already in progress.
// Cues, framing, and the headphone gate live here so they can be tested
// without a camera. Video frames never leave the phone.

enum CoachingMovement: String, Equatable, Sendable {
    case squat, lunge, press, curl, hinge, row, other
}

enum CoachingCameraFacing: String, Equatable, Sendable {
    case front, rear
}

enum CameraCoachingAuthorization: Equatable, Sendable {
    case unknown, authorized, denied
}

enum CameraCoachingPolicy {
    /// The camera stage stays off until the user opts in and the camera is allowed.
    static func showsCameraStage(enabled: Bool, authorization: CameraCoachingAuthorization, exerciseInProgress: Bool) -> Bool {
        enabled && authorization == .authorized && exerciseInProgress
    }

    /// Permission or hardware failure keeps the normal session and explains why.
    static func showsCameraFallback(enabled: Bool, authorization: CameraCoachingAuthorization, unavailable: Bool) -> Bool {
        enabled && (authorization == .denied || unavailable)
    }
}

struct CoachingCue: Equatable, Sendable {
    var movement: CoachingMovement
    var title: String
    var detail: String
    var isFallback: Bool
}

enum CoachingCueCatalog {
    /// Id, English name, then movement pattern. Name keywords beat a coarse pattern
    /// so "leg press" is not treated as an overhead press.
    static func movement(exerciseId: String, name: String, pattern: MovementPattern? = nil) -> CoachingMovement {
        let normalized = normalize(exerciseId) + " " + normalize(name)
        let tokens = Set(normalized.split(separator: " ").map(String.init))
        if tokens.contains("lunge") || normalized.contains("split squat") { return .lunge }
        if tokens.contains("deadlift") || tokens.contains("romanian") || tokens.contains("rdl")
            || normalized.contains("good morning") || normalized.contains("hip hinge") {
            return .hinge
        }
        if normalized.contains("leg press") || tokens.contains("squat") { return .squat }
        if tokens.contains("curl") { return .curl }
        if tokens.contains("row") { return .row }
        if tokens.contains("press") || tokens.contains("pushup") || normalized.contains("push up") { return .press }
        switch pattern {
        case .lunge: return .lunge
        case .hinge: return .hinge
        case .squat: return .squat
        case .pullHorizontal: return .row
        case .pushHorizontal, .pushVertical: return .press
        default: return .other
        }
    }

    static func startCue(exerciseId: String, name: String, pattern: MovementPattern? = nil, languageCode: String) -> CoachingCue {
        let movement = movement(exerciseId: exerciseId, name: name, pattern: pattern)
        let zh = languageCode.lowercased().hasPrefix("zh")
        let copy = startCopy(movement, zh: zh)
        return CoachingCue(movement: movement, title: copy.title, detail: copy.detail, isFallback: movement == .other)
    }

    private static func normalize(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
    }

    private static func startCopy(_ movement: CoachingMovement, zh: Bool) -> (title: String, detail: String) {
        switch movement {
        case .squat:
            return zh
                ? ("准备姿势", "双脚约与肩同宽，膝盖对准脚尖，不要内扣。")
                : ("Setup", "Feet about shoulder-width. Knees track over your toes.")
        case .lunge:
            return zh
                ? ("准备姿势", "躯干立住，前侧膝盖对准脚尖再下蹲。")
                : ("Setup", "Tall torso. Front knee tracks over the toes.")
        case .press:
            return zh
                ? ("准备姿势", "肩胛下沉，双手一起推，手肘略向前而不是外翻。")
                : ("Setup", "Shoulders down. Press both hands together, elbows slightly forward.")
        case .curl:
            return zh
                ? ("准备姿势", "手肘贴在身侧，弯举时肩膀不要跟着晃。")
                : ("Setup", "Elbows stay near your sides. Don't swing the shoulders.")
        case .hinge:
            return zh
                ? ("准备姿势", "髋部后坐，背部保持长，重量贴近身体。正面镜头不判断这个动作，可以从后置摄像头侧面拍。")
                : ("Setup", "Hinge at the hips, keep a long spine, and keep the weight close. The front camera does not judge this lift — flip to the rear camera for a side view.")
        case .row:
            return zh
                ? ("准备姿势", "躯干先稳住，手肘向后拉，不要耸肩。正面镜头不判断这个动作，可以从后置摄像头侧面拍。")
                : ("Setup", "Brace your torso and pull the elbows back without shrugging. The front camera does not judge this lift — flip to the rear camera for a side view.")
        case .other:
            return zh
                ? ("准备姿势", "先站稳，再在你能控制的幅度里完成动作。")
                : ("Setup", "Set a stable stance and move through a range you can control.")
        }
    }
}

struct CoachingSpeechDecision: Equatable, Sendable {
    var showText: Bool
    var speak: Bool
}

enum CoachingSpeechPolicy {
    /// The card is always available. Speech stays off unless audio is already
    /// routed to headphones or another external output, so a gym speaker stays quiet.
    static func decision(hasExternalAudioRoute: Bool) -> CoachingSpeechDecision {
        CoachingSpeechDecision(showText: true, speak: hasExternalAudioRoute)
    }
}

enum CoachingAudioRoute {
    static func isExternal(_ port: AVAudioSession.Port) -> Bool {
        switch port {
        case .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE,
             .airPlay, .carAudio, .usbAudio, .lineOut, .HDMI:
            return true
        default:
            return false
        }
    }

    static func hasExternalOutput(ports: [AVAudioSession.Port]) -> Bool {
        ports.contains(where: isExternal)
    }

    static var currentHasExternalOutput: Bool {
        hasExternalOutput(ports: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType))
    }
}

enum CoachingJoint: String, CaseIterable, Hashable, Sendable {
    case nose
    case leftShoulder, rightShoulder
    case leftElbow, rightElbow
    case leftWrist, rightWrist
    case leftHip, rightHip
    case leftKnee, rightKnee
    case leftAnkle, rightAnkle
}

struct CoachingJointPoint: Equatable, Sendable {
    var x: Double
    var y: Double
    var confidence: Double
}

struct CoachingPoseFrame: Equatable, Sendable {
    var personCount: Int
    var joints: [CoachingJoint: CoachingJointPoint]
}

struct FormCue: Equatable, Sendable {
    var id: String
    var title: String
    var detail: String
}

struct FormCueEngine: Sendable {
    var minimumConfidence: Double = 0.65
    var edgeMargin: Double = 0.04
    var throttle: TimeInterval = 8
    private var lastFiredAt: [String: Date] = [:]

    mutating func evaluate(movement: CoachingMovement, facing: CoachingCameraFacing, frame: CoachingPoseFrame, now: Date, languageCode: String) -> FormCue? {
        guard let cue = detect(movement: movement, facing: facing, frame: frame, languageCode: languageCode) else { return nil }
        if let previous = lastFiredAt[cue.id], now.timeIntervalSince(previous) < throttle { return nil }
        lastFiredAt[cue.id] = now
        return cue
    }

    private func detect(movement: CoachingMovement, facing _: CoachingCameraFacing, frame: CoachingPoseFrame, languageCode: String) -> FormCue? {
        // Hinge and row share too many names (seated, upright, Romanian) for a safe
        // front-camera rule. Rear is offered so the lifter can film the side; live
        // correction stays off for both facings until a side view is unambiguous.
        switch movement {
        case .hinge, .row, .other:
            return nil
        case .squat:
            return squatCue(frame, languageCode: languageCode)
        case .lunge:
            return lungeCue(frame, languageCode: languageCode)
        case .press:
            return pressCue(frame, languageCode: languageCode)
        case .curl:
            return curlCue(frame, languageCode: languageCode)
        }
    }

    private func squatCue(_ frame: CoachingPoseFrame, languageCode: String) -> FormCue? {
        let needed: [CoachingJoint] = [.leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        guard framed(frame, required: needed),
              let leftHip = frame.joints[.leftHip], let rightHip = frame.joints[.rightHip] else { return nil }
        let mid = (leftHip.x + rightHip.x) / 2
        for side in [Side.left, .right] {
            guard let hip = frame.joints[side.hip], let knee = frame.joints[side.knee], let ankle = frame.joints[side.ankle] else { return nil }
            if angle(at: knee, a: hip, b: ankle) < 165, medialCollapse(knee: knee, ankle: ankle, midlineX: mid) > 0.06 {
                return formCue("knee-track", languageCode: languageCode)
            }
        }
        return nil
    }

    private func lungeCue(_ frame: CoachingPoseFrame, languageCode: String) -> FormCue? {
        let needed: [CoachingJoint] = [.leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        guard framed(frame, required: needed),
              let leftHip = frame.joints[.leftHip], let rightHip = frame.joints[.rightHip],
              let leftKnee = frame.joints[.leftKnee], let rightKnee = frame.joints[.rightKnee],
              let leftAnkle = frame.joints[.leftAnkle], let rightAnkle = frame.joints[.rightAnkle] else { return nil }
        let leftBend = angle(at: leftKnee, a: leftHip, b: leftAnkle)
        let rightBend = angle(at: rightKnee, a: rightHip, b: rightAnkle)
        let frontIsLeft = leftBend < rightBend
        let frontBend = frontIsLeft ? leftBend : rightBend
        let backBend = frontIsLeft ? rightBend : leftBend
        // A squat misread as a lunge has two similarly bent knees. Don't guess.
        guard frontBend < 150, backBend - frontBend > 12 else { return nil }
        let knee = frontIsLeft ? leftKnee : rightKnee
        let ankle = frontIsLeft ? leftAnkle : rightAnkle
        let mid = (leftHip.x + rightHip.x) / 2
        guard medialCollapse(knee: knee, ankle: ankle, midlineX: mid) > 0.07 else { return nil }
        return formCue("front-knee-track", languageCode: languageCode)
    }

    private func pressCue(_ frame: CoachingPoseFrame, languageCode: String) -> FormCue? {
        let needed: [CoachingJoint] = [.leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist]
        guard framed(frame, required: needed),
              let leftShoulder = frame.joints[.leftShoulder], let rightShoulder = frame.joints[.rightShoulder],
              let leftElbow = frame.joints[.leftElbow], let rightElbow = frame.joints[.rightElbow],
              let leftWrist = frame.joints[.leftWrist], let rightWrist = frame.joints[.rightWrist] else { return nil }
        if leftWrist.y > leftShoulder.y + 0.04, rightWrist.y > rightShoulder.y + 0.04,
           abs(leftWrist.y - rightWrist.y) > 0.10 {
            return formCue("press-level", languageCode: languageCode)
        }
        let mid = (leftShoulder.x + rightShoulder.x) / 2
        for arm in [(leftShoulder, leftElbow, leftWrist), (rightShoulder, rightElbow, rightWrist)] {
            let bend = angle(at: arm.1, a: arm.0, b: arm.2)
            let flared = abs(arm.1.x - mid) - abs(arm.2.x - mid)
            if (45...155).contains(bend), arm.2.y > arm.1.y, arm.2.y > arm.0.y, flared > 0.08 {
                return formCue("elbows-in", languageCode: languageCode)
            }
        }
        return nil
    }

    private func curlCue(_ frame: CoachingPoseFrame, languageCode: String) -> FormCue? {
        let needed: [CoachingJoint] = [.leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist]
        guard framed(frame, required: needed),
              let leftShoulder = frame.joints[.leftShoulder], let rightShoulder = frame.joints[.rightShoulder] else { return nil }
        let mid = (leftShoulder.x + rightShoulder.x) / 2
        for side in [Side.left, .right] {
            guard let shoulder = frame.joints[side.shoulder], let elbow = frame.joints[side.elbow], let wrist = frame.joints[side.wrist] else { return nil }
            let bend = angle(at: elbow, a: shoulder, b: wrist)
            let drifted = abs(elbow.x - mid) - abs(shoulder.x - mid)
            if (35...150).contains(bend), drifted > 0.08 {
                return formCue("curl-elbows", languageCode: languageCode)
            }
        }
        return nil
    }

    private func framed(_ frame: CoachingPoseFrame, required: [CoachingJoint]) -> Bool {
        guard frame.personCount == 1 else { return false }
        for joint in required {
            guard let point = frame.joints[joint], point.confidence >= minimumConfidence else { return false }
            if point.x < edgeMargin || point.x > 1 - edgeMargin || point.y < edgeMargin || point.y > 1 - edgeMargin {
                return false
            }
        }
        return true
    }

    private func medialCollapse(knee: CoachingJointPoint, ankle: CoachingJointPoint, midlineX: Double) -> Double {
        abs(ankle.x - midlineX) - abs(knee.x - midlineX)
    }

    private func angle(at joint: CoachingJointPoint, a: CoachingJointPoint, b: CoachingJointPoint) -> Double {
        let v1x = a.x - joint.x, v1y = a.y - joint.y
        let v2x = b.x - joint.x, v2y = b.y - joint.y
        let dot = v1x * v2x + v1y * v2y
        let m1 = (v1x * v1x + v1y * v1y).squareRoot()
        let m2 = (v2x * v2x + v2y * v2y).squareRoot()
        guard m1 > 0.0001, m2 > 0.0001 else { return 180 }
        let cosine = min(1, max(-1, dot / (m1 * m2)))
        return acos(cosine) * 180 / .pi
    }

    private func formCue(_ id: String, languageCode: String) -> FormCue {
        let zh = languageCode.lowercased().hasPrefix("zh")
        switch id {
        case "knee-track":
            return FormCue(id: id, title: zh ? "膝盖方向" : "Knees", detail: zh ? "对准脚尖，不要内扣。" : "Track over your toes. Don't let them cave in.")
        case "front-knee-track":
            return FormCue(id: id, title: zh ? "前侧膝盖" : "Front knee", detail: zh ? "对准脚尖，不要内扣。" : "Keep it over the toes, not caving in.")
        case "press-level":
            return FormCue(id: id, title: zh ? "双手齐平" : "Even hands", detail: zh ? "两侧推到同一高度。" : "Press both sides to the same height.")
        case "elbows-in":
            return FormCue(id: id, title: zh ? "手肘" : "Elbows", detail: zh ? "略向内收，不要向外翻开。" : "Bring them slightly in, not flared wide.")
        case "curl-elbows":
            return FormCue(id: id, title: zh ? "手肘" : "Elbows", detail: zh ? "保持在身侧，不要外展。" : "Keep them near your sides.")
        default:
            return FormCue(id: id, title: zh ? "准备姿势" : "Setup", detail: zh ? "先站稳再继续。" : "Set up, then continue.")
        }
    }

    private enum Side {
        case left, right
        var hip: CoachingJoint { self == .left ? .leftHip : .rightHip }
        var knee: CoachingJoint { self == .left ? .leftKnee : .rightKnee }
        var ankle: CoachingJoint { self == .left ? .leftAnkle : .rightAnkle }
        var shoulder: CoachingJoint { self == .left ? .leftShoulder : .rightShoulder }
        var elbow: CoachingJoint { self == .left ? .leftElbow : .rightElbow }
        var wrist: CoachingJoint { self == .left ? .leftWrist : .rightWrist }
    }
}

enum CoachingPoseProjector {
    /// Vision's origin is the bottom-left. Aspect-fill matches AVCaptureVideoPreviewLayer.
    static func viewPoint(normalizedX: CGFloat, normalizedY: CGFloat, buffer: CGSize, view: CGSize, mirrored: Bool) -> CGPoint {
        let xNorm = mirrored ? 1 - normalizedX : normalizedX
        let yNorm = 1 - normalizedY
        guard buffer.width > 1, buffer.height > 1, view.width > 1, view.height > 1 else {
            return CGPoint(x: xNorm * view.width, y: yNorm * view.height)
        }
        let scale = max(view.width / buffer.width, view.height / buffer.height)
        let displayed = CGSize(width: buffer.width * scale, height: buffer.height * scale)
        let origin = CGPoint(x: (view.width - displayed.width) / 2, y: (view.height - displayed.height) / 2)
        return CGPoint(x: origin.x + xNorm * displayed.width, y: origin.y + yNorm * displayed.height)
    }
}

enum CoachingRecordingStore {
    static let directoryName = "CameraCoaching"

    static func relativePath(setKey: String) -> String {
        let safeScalars = setKey.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                return Character(scalar)
            }
            return "-"
        }
        let safe = String(safeScalars)
        return "\(directoryName)/\(safe.isEmpty ? "set" : safe).mov"
    }

    static func fileURL(relativePath: String, in base: URL = documentsDirectory) -> URL? {
        guard relativePath.hasPrefix(directoryName + "/"),
              !relativePath.contains(".."),
              !relativePath.hasPrefix("/"),
              relativePath.split(separator: "/").count == 2 else { return nil }
        let url = base.appendingPathComponent(relativePath)
        let basePath = base.standardizedFileURL.path
        let full = url.standardizedFileURL.path
        guard full.hasPrefix(basePath.hasSuffix("/") ? basePath : basePath + "/") else { return nil }
        return url
    }

    static func prepareFile(relativePath: String, in base: URL = documentsDirectory) throws -> URL {
        guard let url = fileURL(relativePath: relativePath, in: base) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    static func delete(relativePath: String, in base: URL = documentsDirectory) {
        guard let url = fileURL(relativePath: relativePath, in: base) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
}

struct CoachingClipLedger: Equatable, Sendable {
    private(set) var relativePath: String?
    private(set) var stepID: String?
    private(set) var setNumber: Int?

    mutating func arm(stepID: String, setNumber: Int, relativePath: String) {
        self.stepID = stepID
        self.setNumber = setNumber
        self.relativePath = relativePath
    }

    mutating func consume(stepID: String?, setNumber: Int?) -> String? {
        guard let relativePath, self.stepID == stepID, self.setNumber == setNumber else { return nil }
        clear()
        return relativePath
    }

    mutating func takeUnconsumed() -> String? {
        let path = relativePath
        clear()
        return path
    }

    mutating func clear() {
        relativePath = nil
        stepID = nil
        setNumber = nil
    }
}

struct PendingCoachingClip: Equatable, Sendable {
    var stepID: String
    var setNumber: Int
    var path: String
}

struct CoachingClipLink: Identifiable, Equatable, Sendable {
    let url: URL
    var id: String { url.path }
}

enum CoachingTimelapseExporter {
    /// Playback length after speeding the clip up. 8 seconds at 2× is 4 seconds; at 8× is 1 second.
    static func scaledSeconds(_ seconds: Double, speed: Double) -> Double {
        guard speed > 0, seconds.isFinite else { return seconds }
        return seconds / speed
    }

    /// Rewrites the movie so it plays `speed` times faster. A failed export leaves the original file in place.
    static func exportInPlace(url: URL, speed: Double) async -> Bool {
        guard speed > 0 else { return false }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("maso-timelapse-\(UUID().uuidString).mov")
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            guard CMTimeGetSeconds(duration) > 0,
                  let source = try await asset.loadTracks(withMediaType: .video).first else { return false }
            let transform = try await source.load(.preferredTransform)
            let composition = AVMutableComposition()
            guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
            let range = CMTimeRange(start: .zero, duration: duration)
            try track.insertTimeRange(range, of: source, at: .zero)
            track.preferredTransform = transform
            let shortened = CMTime(seconds: scaledSeconds(CMTimeGetSeconds(duration), speed: speed), preferredTimescale: 600)
            composition.scaleTimeRange(range, toDuration: shortened)
            guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else { return false }
            try await session.export(to: temp, as: .mov)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            return true
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
    }
}
