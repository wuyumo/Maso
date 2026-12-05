import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI

// On-device camera coaching for the set that is already in progress.
// Cues and framing live here so they can be tested without a camera.
// Video frames never leave the phone. Companion speech uses the mute toggle.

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
    /// Rest keeps the same stage. A finished session or an inline video does not.
    static func showsCameraStage(
        enabled: Bool,
        authorization: CameraCoachingAuthorization,
        exerciseInProgress: Bool,
        resting: Bool = false,
        sessionCompleted: Bool = false,
        inlineVideo: Bool = false
    ) -> Bool {
        enabled && authorization == .authorized && !sessionCompleted && !inlineVideo
            && (exerciseInProgress || resting)
    }

    /// Permission or hardware failure keeps the normal session and explains why.
    static func showsCameraFallback(enabled: Bool, authorization: CameraCoachingAuthorization, unavailable: Bool) -> Bool {
        enabled && (authorization == .denied || unavailable)
    }
}

/// Mid-session camera stage switch. It does not write Settings.
enum CameraStageSwitch {
    static let expandSymbol = "arrow.up.left.and.arrow.down.right"
    static let shrinkSymbol = "camcorder.fill"
    static let expandPlacement = "card.topTrailing"
    static let shrinkPlacement = "player.topTrailing"
    static let cardMorphID = "workout.stage.card"
    static let controlsMorphID = "workout.stage.controls"
    static let transportMorphID = "workout.stage.transport"

    static func sessionEnabled(settingsEnabled: Bool, override: Bool?) -> Bool {
        override ?? settingsEnabled
    }

    /// What the player should show after it is dismissed and opened again from the home bar.
    /// The minimized bar only returns when camera mode itself returns.
    static func restoredPresentation(settingsEnabled: Bool, override: Bool?, cardMinimized: Bool) -> (cameraEnabled: Bool, cardMinimized: Bool) {
        let cameraEnabled = sessionEnabled(settingsEnabled: settingsEnabled, override: override)
        return (cameraEnabled, cameraEnabled && cardMinimized)
    }

    /// The camera card no longer has an expand button. Drag the sheet handle up instead.
    static func showsExpandButton(cameraStageOn: Bool, cardMinimized: Bool) -> Bool {
        _ = (cameraStageOn, cardMinimized)
        return false
    }

    static func showsShrinkButton(cameraStageOn: Bool) -> Bool {
        _ = cameraStageOn
        return false
    }

    /// One spring for camera-off, the expanded card, and the minimized bar.
    static let transitionResponse: Double = 0.5
    static let transitionDamping: Double = 0.86
    /// The minimized bar shares the card's geometry id so the two morph.
    static let morphsMinimizedBar = true
    /// Camera-off player and camera card are one sheet identity, not two containers.
    static let usesSharedStageSheet = true
    /// Glass control on the camera-off heart-rate row. Hidden once the camera stage is on.
    static let enterCameraSymbol = "camera.fill"
    static let enterCameraChevron = "chevron.down"
    static func showsEnterCameraButton(cameraStageOn: Bool) -> Bool {
        _ = cameraStageOn
        return false
    }
    /// Camera-off sheet: heart rate at the top-right. Camera-on card: top-right of the bottom card.
    static func heartRatePlacement(cameraStageOn: Bool) -> String {
        cameraStageOn ? "card.topTrailing" : "sheet.topTrailing"
    }
    static func showsOpenCameraButton(cameraStageOn: Bool) -> Bool {
        showsEnterCameraButton(cameraStageOn: cameraStageOn) || showsShrinkButton(cameraStageOn: cameraStageOn)
    }
    /// Inline navigation Header that shows “Keep going”: `.font(.headline)`.
    static let cameraOnElapsedTextStyle = "headline"
    /// That Header title sets no foreground. In this app’s dark scheme the primary label
    /// is white, `MasoColor.text` (#FFFFFF), not `textDim` (#B3B3B3).
    static let cameraOnElapsedTextColorName = "MasoColor.text"
    /// Minimizing must not drop the camera stage. Dropping it flashes the camera-off player.
    static let keepsChromeWhileMinimizing = true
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
    /// Form copy stays on screen. It does not take the speaker, with or without headphones.
    /// Companion lines use `CoachingCoachSpeech.allowsSpeech(muted:)`.
    static func decision(hasExternalAudioRoute: Bool) -> CoachingSpeechDecision {
        _ = hasExternalAudioRoute
        return CoachingSpeechDecision(showText: true, speak: false)
    }
}

/// First time an exercise shows up in this workout. Later sets of the same exercise stay quiet.
struct CoachingExerciseGuidance: Equatable, Sendable {
    var text: String
    var showsText: Bool
    var speaks: Bool

    static func firstSet(exerciseID: String, cue: CoachingCue, alreadySpoken: Set<String>, muted: Bool) -> (tip: Self, spoken: Set<String>)? {
        guard !exerciseID.isEmpty, !alreadySpoken.contains(exerciseID) else { return nil }
        var spoken = alreadySpoken
        spoken.insert(exerciseID)
        return (Self(text: cue.title + ". " + cue.detail, showsText: true, speaks: !muted), spoken)
    }
}

/// Speaks only a rep the counter just accepted. Setup cues and set-start countdowns stay out.
enum CoachingRepAnnouncer {
    static func announcement(
        previousCount: Int,
        count: Int,
        cameraOn: Bool,
        repRecognized: Bool,
        hasExternalAudioRoute: Bool,
        languageCode: String
    ) -> String? {
        guard cameraOn, repRecognized, count > previousCount, count >= 1 else { return nil }
        _ = hasExternalAudioRoute
        return spokenCount(count, languageCode: languageCode)
    }

    static func spokenCount(_ count: Int, languageCode: String) -> String {
        if languageCode.hasPrefix("zh") { return chinese(count) }
        return english(count)
    }

    private static let englishOnes = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let englishTens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    private static let chineseDigits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]

    private static func english(_ count: Int) -> String {
        if (1..<20).contains(count) { return englishOnes[count] }
        if count < 100 {
            let tens = englishTens[count / 10]
            let ones = count % 10
            return ones == 0 ? tens : "\(tens) \(englishOnes[ones])"
        }
        return String(count)
    }

    private static func chinese(_ count: Int) -> String {
        if (1..<10).contains(count) { return chineseDigits[count] }
        if count == 10 { return "十" }
        if count < 20 { return "十" + chineseDigits[count - 10] }
        if count < 100 {
            let tens = chineseDigits[count / 10] + "十"
            let ones = count % 10
            return ones == 0 ? tens : tens + chineseDigits[ones]
        }
        return String(count)
    }
}

/// Mid-rep speech. Counts stay on `CoachingRepAnnouncer`. Setup voices stay out.
struct CoachingInstalledVoice: Equatable, Sendable {
    var identifier: String
    var name: String
    var language: String
    /// 0 default, 1 enhanced, 2 premium. Higher is preferred. System voices only.
    var quality: Int
}

enum CoachingCoachSpeech {
    /// Companion mode speaks on the speaker. Mute is the off switch, not headphones.
    static func allowsSpeech(muted: Bool) -> Bool { !muted }
    static let rateFactor: Float = 0.85

    static func defaultVoice(languageCode: String, installed: [CoachingInstalledVoice]) -> String? {
        let chinese = languageCode.lowercased().hasPrefix("zh")
        let prefix = chinese ? "zh" : "en"
        let preferred = chinese ? "zh-CN" : "en-US"
        let pool = installed.filter { $0.language.lowercased().hasPrefix(prefix) }
        return pool.sorted { lhs, rhs in
            let leftPreferred = lhs.language.caseInsensitiveCompare(preferred) == .orderedSame
            let rightPreferred = rhs.language.caseInsensitiveCompare(preferred) == .orderedSame
            if leftPreferred != rightPreferred { return leftPreferred }
            return lhs.quality > rhs.quality
        }.first?.identifier
    }

    static func resolved(stored: String?, languageCode: String, installed: [CoachingInstalledVoice]) -> String? {
        if let stored, installed.contains(where: { $0.identifier == stored }) { return stored }
        return defaultVoice(languageCode: languageCode, installed: installed)
    }

    /// Voices already on the device for the coach language. Chinese uses zh; every other app language uses en.
    static func installed(languageCode: String) -> [CoachingInstalledVoice] {
        let prefix = languageCode.lowercased().hasPrefix("zh") ? "zh" : "en"
        return AVSpeechSynthesisVoice.speechVoices().compactMap { voice in
            guard voice.language.lowercased().hasPrefix(prefix) else { return nil }
            let quality: Int
            switch voice.quality {
            case .premium: quality = 2
            case .enhanced: quality = 1
            default: quality = 0
            }
            return CoachingInstalledVoice(identifier: voice.identifier, name: voice.name, language: voice.language, quality: quality)
        }
    }
}

struct CoachingVoiceCoach: Equatable, Sendable {
    var phase: CoachingRepPhase = .lockout
    var lastEncouragementAt: Date?
    var lastCountAt: Date?
    var spokePhaseCue = false
    var hadPerson = false
    var announcedLost = false
    var lastSpoken: String?
    var lastSpokenAt: Date?
    var lastEncouragedCount: Int?
    /// A short praise line, not on the rep that was just counted.
    static let encouragementGap: TimeInterval = 12
    /// Long enough for the spoken number to finish before another line starts.
    static let countClearance: TimeInterval = 4

    mutating func utterance(
        previousCount: Int,
        count: Int,
        phase: CoachingRepPhase,
        movement: CoachingMovement,
        signal: CoachingRestSignal,
        cameraOn: Bool,
        repRecognized: Bool,
        hasExternalAudioRoute: Bool,
        resting: Bool,
        languageCode: String,
        now: Date
    ) -> String? {
        _ = hasExternalAudioRoute
        if !cameraOn || resting || signal == .seated { return nil }
        if signal == .lost || !repRecognized {
            guard hadPerson, !announcedLost else { return nil }
            announcedLost = true
            return emit(languageCode.lowercased().hasPrefix("zh") ? "回到画面里" : "back in frame", now: now)
        }
        announcedLost = false
        hadPerson = true
        defer { self.phase = phase }
        if let number = CoachingRepAnnouncer.announcement(
            previousCount: previousCount, count: count, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: true, languageCode: languageCode) {
            lastCountAt = now
            return emit(number, now: now)
        }
        if !spokePhaseCue, phase == .descending,
           let cue = Self.phaseCue(movement: movement, phase: phase, languageCode: languageCode) {
            spokePhaseCue = true
            return emit(cue, now: now)
        }
        guard signal == .lockout, phase == .lockout, count >= 1, count == previousCount else { return nil }
        if let lastCountAt, now.timeIntervalSince(lastCountAt) < Self.countClearance { return nil }
        let decade = count % 10 == 0 && lastEncouragedCount != count
        let gap = lastEncouragementAt == nil || now.timeIntervalSince(lastEncouragementAt!) >= Self.encouragementGap
        guard decade || gap else { return nil }
        guard let line = emit(Self.encouragement(count: count, languageCode: languageCode), now: now) else { return nil }
        lastEncouragementAt = now
        lastEncouragedCount = count
        return line
    }

    /// Same line is skipped only while it would land back to back. After the encouragement gap it can be said again.
    private mutating func emit(_ line: String, now: Date) -> String? {
        if line == lastSpoken, let lastSpokenAt, now.timeIntervalSince(lastSpokenAt) < Self.encouragementGap {
            return nil
        }
        lastSpoken = line
        lastSpokenAt = now
        return line
    }

    static func phaseCue(movement: CoachingMovement, phase: CoachingRepPhase, languageCode: String) -> String? {
        let zh = languageCode.lowercased().hasPrefix("zh")
        switch (movement, phase) {
        case (.press, .descending): return zh ? "缓慢下降" : "lower slowly"
        case (.press, .ascending): return zh ? "往上推" : "push up"
        case (.squat, .descending): return zh ? "缓慢下降" : "sit down slowly"
        case (.squat, .ascending): return zh ? "站起来" : "stand up"
        case (.lunge, .descending): return zh ? "缓慢下蹲" : "lower slowly"
        case (.lunge, .ascending): return zh ? "站起来" : "stand up"
        case (.curl, .descending): return zh ? "向上弯" : "curl up"
        case (.curl, .ascending): return zh ? "缓慢放下" : "lower slowly"
        case (.hinge, .descending): return zh ? "髋后坐" : "hips back"
        case (.hinge, .ascending): return zh ? "站直" : "stand tall"
        case (.row, .descending): return zh ? "向后拉" : "pull back"
        case (.row, .ascending): return zh ? "缓慢放开" : "release slowly"
        case (_, .lockout), (.other, _): return nil
        }
    }

    static func encouragement(count: Int, languageCode: String) -> String {
        let zh = languageCode.lowercased().hasPrefix("zh")
        if count % 2 == 1 { return zh ? "很好" : "nice" }
        return zh ? "继续" : "keep going"
    }
}

/// One upright step, then a scale into the fixed portrait canvas.
/// A portrait buffer that already has a transpose preferredTransform is left upright.
enum CoachingExportOrientation {
    static func isTranspose(_ transform: CGAffineTransform) -> Bool {
        abs(transform.a) < 0.05 && abs(transform.d) < 0.05
            && abs(abs(transform.b) - 1) < 0.05 && abs(abs(transform.c) - 1) < 0.05
    }

    /// The 90° write angle already stood the pixels up. Applying the transpose again flips them.
    static func pixelsAlreadyUpright(naturalSize: CGSize, preferredTransform: CGAffineTransform) -> Bool {
        naturalSize.height + 0.5 >= naturalSize.width && isTranspose(preferredTransform)
    }

    static func upright(naturalSize: CGSize, preferredTransform: CGAffineTransform) -> (display: CGSize, transform: CGAffineTransform) {
        if pixelsAlreadyUpright(naturalSize: naturalSize, preferredTransform: preferredTransform) {
            return (naturalSize, .identity)
        }
        let rect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let display = CGSize(width: abs(rect.width), height: abs(rect.height))
        let transform = preferredTransform.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        return (display, transform)
    }

    static func portraitMatrix(naturalSize: CGSize, preferredTransform: CGAffineTransform, render: CGSize, crop: CGRect) -> CGAffineTransform {
        let upright = upright(naturalSize: naturalSize, preferredTransform: preferredTransform)
        let display = upright.display
        guard display.width > 1, display.height > 1 else { return upright.transform }
        let cropX = crop.minX * display.width
        let cropY = crop.minY * display.height
        let cropSize = CGSize(width: max(1, crop.width * display.width), height: max(1, crop.height * display.height))
        let scale = max(render.width / cropSize.width, render.height / cropSize.height)
        let fitted = CGSize(width: cropSize.width * scale, height: cropSize.height * scale)
        var transform = upright.transform
        transform = transform.concatenating(CGAffineTransform(translationX: -cropX, y: -cropY))
        transform = transform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        transform = transform.concatenating(CGAffineTransform(
            translationX: (render.width - fitted.width) / 2, y: (render.height - fitted.height) / 2))
        return transform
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

    static func relativePath(forFile url: URL) -> String? {
        let relative = "\(directoryName)/\(url.lastPathComponent)"
        return fileURL(relativePath: relative) == nil ? nil : relative
    }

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

    static let minimumFreeBytes: Int64 = 400_000_000
    static let rawRetention: TimeInterval = 7 * 24 * 60 * 60

    static func prepareFile(relativePath: String, in base: URL = documentsDirectory) throws -> URL {
        guard let url = fileURL(relativePath: relativePath, in: base) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        excludeFromBackup(directory)
        return url
    }

    static func hasRoomToRecord(minimum: Int64 = minimumFreeBytes) -> Bool {
        let values = try? documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return (values?.volumeAvailableCapacityForImportantUsage ?? 0) >= minimum
    }

    static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    /// Raw camera files are not the exported video. Drop them after a week.
    static func deleteExpiredRawFiles(now: Date = Date(), retention: TimeInterval = rawRetention) {
        let directory = documentsDirectory.appendingPathComponent(directoryName)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where file.pathExtension.lowercased() == "mov" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) > retention {
                try? FileManager.default.removeItem(at: file)
            }
        }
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

enum CameraSessionLayout {
    /// Where the exercise demo sits. Camera-off keeps the normal player and uses none of this.
    enum DemoPlacement: Equatable {
        case squareAtBottom
        case none
    }

    /// Camera coaching replaces the playback footer with one square card.
    static func usesHalfScreenCard(cameraStageOn: Bool) -> Bool { cameraStageOn }
    static func hidesPlaybackFooter(cameraStageOn: Bool) -> Bool { cameraStageOn }
    /// Side of the expanded card: the container width minus the horizontal insets.
    static func cardSide(containerWidth: CGFloat) -> CGFloat {
        max(0, containerWidth - horizontalInset * 2)
    }
    static func cardHeight(containerWidth: CGFloat) -> CGFloat { cardSide(containerWidth: containerWidth) }
    /// iPhone 17 Pro display corner radius, in points. Measured from the device profile (continuous curve).
    /// iOS 18 has no concentric-corner shape API, so the card radius is this minus the horizontal inset.
    static let displayCornerRadius: CGFloat = 62
    /// Shares the display corner’s center along the 8pt side inset: 62 − 8 = 54.
    static let cornerRadius: CGFloat = displayCornerRadius - horizontalInset
    static let horizontalInset: CGFloat = 8
    /// Expanded card only. Matches the side inset so the gap under the card equals the side gaps.
    static let bottomInset: CGFloat = horizontalInset
    /// Extra space between the workout heart-rate control and the top-trailing corner.
    static let heartRateCornerInset: CGFloat = 20
    static let compactPrimarySide: CGFloat = 56
    static let compactSpacing: CGFloat = 6
    /// Same 44pt circle as `CoachingRecordButton`. Glass fills that circle and does not grow it.
    static let flipButtonSide: CGFloat = 44
    static let recordCircleSide: CGFloat = 44
    /// The camera card does not stretch the demo to the full screen width.
    static let cameraDemoFillsWidth = false
    /// In-workout media, including old GIFs, is center-cropped to the square. Detail and lists stay on their own mode.
    static let cameraDemoUsesFit = false
    /// Exercise name, then the parameter chip and heart rate on one row.
    static let demoChromeOrder = ["exerciseHeading", "parameters", "heartRate"]
    /// No blur or dark scrim on the camera demo.
    static let demoChromeUsesBottomGradient = false
    /// Camera-card chrome stays fully opaque. The demo is faded on its own.
    static let cameraCardOpacity: Double = 1
    /// The camera-on card uses system Liquid Glass on the card view, not a faded shape.
    static let cameraCardUsesSystemGlass = true
    /// iOS 26 camera card only. `.clear` is the transmissive system glass; other cards stay `.regular`.
    static let cameraCardGlassStyle = "clear"
    /// Pre-iOS 26 camera card only. No extra black scrim.
    static let cameraCardGlassFallback = "ultraThinMaterial"
    /// Camera-on top time and live reps, including colon, slash, and the second number.
    static let cameraOnTopReadoutColorName = "MasoColor.text"
    /// Camera-on exercise video and demo. The glass card is separate.
    static let cameraDemoOpacity: Double = 0.70
    static let cameraDemoPersonOpacity: Double = cameraDemoOpacity
    static let cameraDemoBackgroundOpacity: Double = cameraDemoOpacity
    /// Flat 70% on the whole camera-on demo. The gray key left these clips looking solid.
    static let cameraDemoUsesLumaKey = false
    /// Low-chroma backdrop. The colored person stays fully opaque.
    static let cameraDemoBackgroundAlpha: Double = 0.20
    static let cameraDemoKeyedPersonAlpha: Double = 1
    /// Chroma (max−min RGB) at the start and end of the soft edge.
    static let cameraDemoGrayChroma: Double = 0.04
    static let cameraDemoPersonChroma: Double = 0.18
    /// `chroma` is max(rgb)−min(rgb), 0...1. Gray stays at the backdrop alpha.
    static func cameraDemoAlpha(chroma: Double) -> Double {
        let c = min(1, max(0, chroma))
        let span = cameraDemoPersonChroma - cameraDemoGrayChroma
        let t = span > 0 ? min(1, max(0, (c - cameraDemoGrayChroma) / span)) : 1
        let smooth = t * t * (3 - 2 * t)
        return cameraDemoBackgroundAlpha + (cameraDemoKeyedPersonAlpha - cameraDemoBackgroundAlpha) * smooth
    }
    /// The camera-on demo must not paint a color fill behind the video.
    static let cameraDemoShowsColorBackdrop = false
    /// The demo no longer copies `cameraCardOpacity`.
    static let cameraDemoFollowsCardOpacity = false
    /// Extra space under the expanded card's controls. The card's screen inset stays `bottomInset`.
    static let cameraCardContentBottomInset: CGFloat = 16
    /// Camera-on parameter entry shows the full summary, including every part, with no truncation.
    static let cameraParameterEntryShowsFullText = true
    /// Camera-on rest uses the in-set parameter chip. Camera-off rest keeps its own panel.
    static let cameraRestUsesExerciseParameterChip = true
    /// The live preview is full screen. The card covers its middle, so the skeleton must paint above the card.
    static let poseDrawsAboveCameraCard = true
    /// The entry opens the existing exercise-parameter sheet (`EditCurrentStepSheet`).
    static let cameraParameterEntryPresentsExistingSheet = true
    /// YouTube and playlist stay on the camera-off player. The camera card does not keep an empty transport row.
    static func showsTransportRow(cameraStageOn: Bool) -> Bool { !cameraStageOn }
    /// Session elapsed time sits in the center of the camera top bar. Camera-off keeps it in the transport row.
    static func elapsedPlacement(cameraStageOn: Bool) -> String {
        cameraStageOn ? "topBar.center" : "transport.center"
    }
    /// Live reps share the camera-on top-bar cluster. Camera-off has no top-bar rep readout.
    static func liveRepPlacement(cameraStageOn: Bool) -> String {
        cameraStageOn ? "topBar.center" : "none"
    }
    /// Gap between the camera-on elapsed time and the live rep count.
    static let topBarReadoutSpacing: CGFloat = 16
    /// The camera card is only the in-set or rest surface. Playlist stays on the full player.
    static func playlistFillsCard(cameraStageOn: Bool, playlistExpanded: Bool) -> Bool {
        _ = (cameraStageOn, playlistExpanded)
        return false
    }
    /// Play YouTube stays on the full player. The camera card does not host that surface.
    static let cardHostsYouTube = false
    static func demoPlacement(cameraStageOn: Bool) -> DemoPlacement {
        cameraStageOn ? .squareAtBottom : .none
    }
    /// The exercise video is a complete square whose side is the card side.
    static func videoSide(cardSide: CGFloat) -> CGFloat { max(0, cardSide) }
    /// The demo is not a control. It must not sit in front of the transport buttons.
    static let cameraDemoAllowsHitTesting = false
    /// The live preview is behind the card. It must not take taps meant for the transport row.
    static let cameraPreviewAllowsHitTesting = false
    /// Pull-to-dismiss covers the media on the normal player. On the camera card it must stop above the card.
    static func dismissGestureCoversCard(cameraStageOn: Bool) -> Bool { !cameraStageOn }
    /// Camera-off sheet pull enters camera mode instead of minimizing. Camera-on down still minimizes the card.
    static func cameraOffPullEntersCamera(cameraStageOn: Bool, downwardTravel: CGFloat) -> Bool {
        !cameraStageOn && downwardTravel > 110
    }
    /// Rest uses the same square card. Countdown takes a slice so chrome, chip, and controls still fit.
    static func restCountdownAvailable(cardSide: CGFloat) -> CGSize {
        CGSize(width: max(0, cardSide), height: max(72, cardSide * 0.28))
    }
    /// Camera-off keeps the full parameter bar and the original footer.
    static func keepsCameraOffLayout(cameraStageOn: Bool) -> Bool { !cameraStageOn }
    static func showsRestCard(cameraStageOn: Bool, segmentIsRest: Bool) -> Bool {
        cameraStageOn && segmentIsRest
    }
    static func showsLiveRepBadge(isExercise: Bool, countsReps: Bool, countdown: Bool, timed: Bool) -> Bool {
        isExercise && countsReps && !countdown && !timed
    }
    /// Expanded camera playlist can be closed from the preview, and the toggle stays.
    static func playlistCanDismiss(cameraStageOn: Bool, playlistExpanded: Bool) -> Bool {
        !cameraStageOn || playlistExpanded
    }
    /// Same height the home `TrainingMiniBar` uses. Width stays separate.
    static var minimizedBarHeight: CGFloat { TrainingMiniBar.barHeight }
    static let collapsedBarUsesTrainingMiniBar = true
    /// Home bar's trailing inset. Wider than the expanded card so the capsule stays inside the display corners.
    static let minimizedBarHorizontalInset: CGFloat = 32
    /// Extra clearance under the collapsed camera bar. The expanded card keeps `bottomInset`.
    static let minimizedBarBottomInset: CGFloat = MasoMetrics.pagePaddingHorizontal
    /// Expanded-card controls sit on the bottom of the card instead of leaving a gap there.
    static let expandedCardContentAlignsToBottom = true
    static func minimizedBarMaxWidth(containerWidth: CGFloat) -> CGFloat {
        max(0, containerWidth - minimizedBarHorizontalInset * 2)
    }
    static func showsMinimizedBar(cameraStageOn: Bool, minimized: Bool) -> Bool {
        cameraStageOn && minimized
    }
    static func showsExpandedCard(cameraStageOn: Bool, minimized: Bool) -> Bool {
        cameraStageOn && !minimized
    }
    /// A one-frame capture blip must not swap in the camera-off player.
    static func showsCameraChrome(policyAllowsStage: Bool, sessionRunning: Bool, unavailable: Bool, alreadyShowing: Bool) -> Bool {
        policyAllowsStage && !unavailable && (sessionRunning || alreadyShowing)
    }
    /// Downward travel, in points, that collapses the expanded camera card.
    static let collapseSwipeDistance: CGFloat = 48
    /// Upward travel, in points, that leaves camera mode. Shorter than the minimize swipe.
    static let exitCameraSwipeDistance: CGFloat = 32
    /// The expanded card body takes the same up/down drag as the handle. The playlist keeps its own scroll.
    static func cardBodyAcceptsDrag(playlistExpanded: Bool) -> Bool { !playlistExpanded }
    static let cardDragIsHandleOnly = false
    /// Standard sheet grabber on the camera card.
    static let sheetHandleWidth: CGFloat = 36
    static let sheetHandleHeight: CGFloat = 5

    enum HandleDrag: Equatable {
        case collapse
        case cameraOff
        case springBack
        /// Playlist or YouTube was open. Leave that surface and show the training card.
        case trainingCard
    }

    /// Where a downward pull of the workout sheet lands.
    enum PullDown: Equatable {
        case trainingCard
        case dismissPlayer
        case unchanged
    }

    /// Playlist and YouTube are dismissed before the training card. The plain camera-on sheet still closes the player.
    static func pullDownResult(
        cameraStageOn: Bool,
        playlistExpanded: Bool,
        youTubeActive: Bool,
        downwardTravel: CGFloat
    ) -> PullDown {
        guard downwardTravel > 110 else { return .unchanged }
        if playlistExpanded || youTubeActive || !cameraStageOn { return .trainingCard }
        return .dismissPlayer
    }

    /// Down past the minimize threshold collapses the card. Up past the shorter exit distance leaves camera mode.
    /// A short release springs back. Playlist scrolling does not count as a card drag.
    /// A downward swipe while the playlist or YouTube is open leaves that surface for the training card.
    static func handleDragResult(
        downwardTravel: CGFloat,
        horizontalTravel: CGFloat,
        playlistExpanded: Bool,
        youTubeActive: Bool = false
    ) -> HandleDrag {
        if (playlistExpanded || youTubeActive)
            && downwardTravel >= collapseSwipeDistance
            && downwardTravel > abs(horizontalTravel) {
            return .trainingCard
        }
        if swipeCollapsesExpandedCard(
            cameraStageOn: true, minimized: false, playlistExpanded: playlistExpanded || youTubeActive,
            downwardTravel: downwardTravel, horizontalTravel: horizontalTravel) {
            return .collapse
        }
        if !playlistExpanded && !youTubeActive && downwardTravel <= -exitCameraSwipeDistance && abs(downwardTravel) > abs(horizontalTravel) {
            return .cameraOff
        }
        return .springBack
    }
    /// Playlist scrolling keeps the drag. The swipe is only for the expanded card.
    static func swipeCollapsesExpandedCard(
        cameraStageOn: Bool,
        minimized: Bool,
        playlistExpanded: Bool,
        downwardTravel: CGFloat,
        horizontalTravel: CGFloat = 0
    ) -> Bool {
        cameraStageOn && !minimized && !playlistExpanded
            && downwardTravel >= collapseSwipeDistance
            && downwardTravel > abs(horizontalTravel)
    }
}

/// Pinch zoom is applied on the capture device, so the preview and the movie share one crop.
enum CoachingCameraZoom {
    static let minimum: CGFloat = 1
    static let preferredMaximum: CGFloat = 5
    static let recordingUsesDeviceZoom = true

    static func clamped(_ factor: CGFloat, deviceMinimum: CGFloat = 1, deviceMaximum: CGFloat) -> CGFloat {
        let lower = max(minimum, deviceMinimum.isFinite ? deviceMinimum : minimum)
        let hardwareMax = deviceMaximum.isFinite ? deviceMaximum : lower
        let upper = max(lower, min(preferredMaximum, hardwareMax))
        guard factor.isFinite else { return lower }
        return min(upper, max(lower, factor))
    }
}

/// Display crop for the in-workout square. Fill covers both axes; fit leaves empty bands on non-square media.
enum WorkoutMediaCrop {
    static func coversSquare(media: CGSize, side: CGFloat, fill: Bool) -> Bool {
        guard media.width > 0, media.height > 0, side > 0 else { return false }
        let scale = fill ? max(side / media.width, side / media.height) : min(side / media.width, side / media.height)
        return media.width * scale + 0.01 >= side && media.height * scale + 0.01 >= side
    }
}

enum CameraSessionParameterSummary {
    /// Camera-on entry. Total sets only. Duration fills the reps slot when reps are absent.
    static func text(setNumber: Int, totalSets: Int, reps: Int?, weight: String?, duration: String?, languageCode: String = LanguageManager.currentLanguageCode) -> String {
        _ = setNumber
        let work: String?
        if let reps {
            work = PrescribedParameters.repsPhrase(String(reps), languageCode: languageCode)
        } else if let duration, !duration.isEmpty {
            work = duration.allSatisfy(\.isNumber) ? PrescribedParameters.durationLabel(Int(duration) ?? 0) : duration
        } else {
            work = nil
        }
        let shownWeight = (weight?.isEmpty == false) ? weight : nil
        return PrescribedParameters.text(weight: shownWeight, work: work, sets: max(totalSets, 1), languageCode: languageCode)
    }
}

enum CameraTopClockParts {
    static func components(_ formatted: String) -> [String] {
        formatted.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    }
}

enum CoachingRestSignal: Equatable, Sendable {
    /// Still moving through a rep, so this is not a rest yet.
    case working
    /// Standing or locked out, with no descent in progress.
    case lockout
    /// The person left the frame or the joints needed to count are gone.
    case lost
    /// Hips and knees are bent as if the lifter sat down.
    case seated
}

enum CoachingRepPhase: Equatable, Sendable {
    case lockout, descending, ascending
}

struct CoachingRepObservation: Equatable, Sendable {
    var count: Int
    var signal: CoachingRestSignal
    var phase: CoachingRepPhase = .lockout
}

/// Big number above the camera card. Speech follows mute; the number does not.
struct CoachingRepFeedback: Equatable, Sendable {
    var count: Int
    var showsVisual: Bool
    var speaks: Bool

    static func make(previous: Int, count: Int, muted: Bool) -> CoachingRepFeedback? {
        guard count > previous, count >= 1 else { return nil }
        return CoachingRepFeedback(count: count, showsVisual: true, speaks: !muted)
    }
}

struct CoachingAutoCompleteDecision: Equatable, Sendable {
    var shouldComplete: Bool
    /// The counted reps to store. This is not clamped to the planned target.
    var reps: Int
}

extension CoachingMovement {
    /// Row and unrecognized movements are not auto-counted in v1.
    var countsCameraReps: Bool {
        switch self {
        case .squat, .lunge, .press, .curl, .hinge, .row: return true
        case .other: return false
        }
    }

    var repJoints: [CoachingJoint] {
        switch self {
        case .press, .curl, .row:
            return [.leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist]
        case .squat, .lunge, .hinge:
            return [.leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        case .other:
            return []
        }
    }
}

enum CoachingPoseCertainty: Equatable, Sendable {
    case none, uncertain, recognized
}

enum CoachingPoseFraming {
    /// Drawable dots. Below this the overlay draws nothing.
    static let drawConfidence = 0.35
    /// Torso lock. Lower than the old 0.65 counting floor so a close selfie still counts.
    static let personConfidence = 0.4
    static let torso: [CoachingJoint] = [.leftShoulder, .rightShoulder, .leftHip, .rightHip]

    static func certainty(joints: [CoachingJoint: CoachingJointPoint]) -> CoachingPoseCertainty {
        let drawable = joints.values.contains { $0.confidence >= drawConfidence }
        guard drawable else { return .none }
        return hasReadablePerson(joints) ? .recognized : .uncertain
    }

    /// A close or one-sided figure is still a person. A lone wrist is not.
    static func hasReadablePerson(_ joints: [CoachingJoint: CoachingJointPoint]) -> Bool {
        func ok(_ joint: CoachingJoint) -> Bool {
            (joints[joint]?.confidence ?? 0) >= personConfidence
        }
        if torso.filter(ok).count >= 2 { return true }
        if (ok(.leftHip) && ok(.leftKnee)) || (ok(.rightHip) && ok(.rightKnee)) { return true }
        if (ok(.leftShoulder) && ok(.leftElbow)) || (ok(.rightShoulder) && ok(.rightElbow)) { return true }
        return false
    }

    /// Green when the torso is locked. White when a pose is only a guess. Nothing when there is no pose.
    static func overlayColorName(_ certainty: CoachingPoseCertainty) -> String {
        switch certainty {
        case .recognized: return "green"
        case .uncertain: return "white"
        case .none: return "none"
        }
    }

    /// Ankles are optional for lower-body counts. A close front camera often cuts them off.
    static func countingJoints(for movement: CoachingMovement) -> [CoachingJoint] {
        switch movement {
        case .squat, .lunge, .hinge:
            return [.leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee]
        default:
            return movement.repJoints
        }
    }

    /// Prefer the body with the stronger, larger, more central torso. Nil when nothing is drawable.
    static func primaryJoints(_ bodies: [[CoachingJoint: CoachingJointPoint]]) -> [CoachingJoint: CoachingJointPoint]? {
        let ranked = bodies.compactMap { joints -> (joints: [CoachingJoint: CoachingJointPoint], score: Double)? in
            let score = torsoScore(joints)
            guard score > 0 else { return nil }
            return (joints, score)
        }
        return ranked.max { $0.score < $1.score }?.joints
    }

    /// A chosen primary body is one person, even if Vision also returned a weaker second pose.
    static func lockedPersonCount(keptPrimary: Bool) -> Int { keptPrimary ? 1 : 0 }

    private static func torsoScore(_ joints: [CoachingJoint: CoachingJointPoint]) -> Double {
        let core = torso.compactMap { joints[$0] }.filter { $0.confidence >= personConfidence }
        if core.isEmpty {
            return joints.values.contains { $0.confidence >= drawConfidence } ? 0.01 : 0
        }
        let confidence = core.reduce(0) { $0 + $1.confidence }
        let midX = core.map(\.x).reduce(0, +) / Double(core.count)
        let midY = core.map(\.y).reduce(0, +) / Double(core.count)
        let center = 1 - min(1, hypot(midX - 0.5, midY - 0.5))
        let span = (core.map(\.x).max()! - core.map(\.x).min()!) + (core.map(\.y).max()! - core.map(\.y).min()!)
        return confidence + center + span
    }

    static func isUsable(_ frame: CoachingPoseFrame, required: [CoachingJoint], minimumConfidence: Double = 0.4, edgeMargin: Double = 0.04) -> Bool {
        _ = edgeMargin
        guard frame.personCount == 1 else { return false }
        for joint in required {
            guard let point = frame.joints[joint], point.confidence >= minimumConfidence else { return false }
            if point.x < -0.05 || point.x > 1.05 || point.y < -0.05 || point.y > 1.05 { return false }
        }
        return true
    }

    /// One readable side is enough. A cropped wrist or ankle does not make the person unreadable.
    static func canCount(_ movement: CoachingMovement, _ frame: CoachingPoseFrame, minimumConfidence: Double) -> Bool {
        guard frame.personCount == 1 else { return false }
        func ready(_ joints: [CoachingJoint]) -> Bool {
            joints.allSatisfy { joint in
                guard let point = frame.joints[joint] else { return false }
                return point.confidence >= minimumConfidence
                    && point.x >= -0.05 && point.x <= 1.05 && point.y >= -0.05 && point.y <= 1.05
            }
        }
        switch movement {
        case .squat, .lunge, .hinge:
            return ready([.leftHip, .leftKnee]) || ready([.rightHip, .rightKnee])
        case .press, .curl, .row:
            return ready([.leftShoulder, .leftElbow, .leftWrist]) || ready([.rightShoulder, .rightElbow, .rightWrist])
        case .other:
            return false
        }
    }
}

struct CoachingLockedPose: Equatable, Sendable {
    var joints: [CoachingJoint: CoachingJointPoint]
    var personCount: Int
}

/// Keeps the last confident person through a flicker. A shape that was never green is not locked.
struct CoachingPersonLock: Equatable, Sendable {
    /// Long enough that one missed frame is not an exit. A real step out of frame lasts longer.
    static let releaseAfter: TimeInterval = 0.6
    private var heldJoints: [CoachingJoint: CoachingJointPoint] = [:]
    private var locked = false
    private var absentSince: Date?

    mutating func update(bodies: [[CoachingJoint: CoachingJointPoint]], now: Date) -> CoachingLockedPose {
        let primary = CoachingPoseFraming.primaryJoints(bodies)
        let current = primary ?? (locked ? Self.weakMatch(bodies, previous: heldJoints) : nil)
        if let current {
            if CoachingPoseFraming.certainty(joints: current) == .recognized {
                heldJoints = current
                locked = true
                absentSince = nil
                return CoachingLockedPose(joints: current, personCount: 1)
            }
            if !locked {
                return CoachingLockedPose(joints: current, personCount: 1)
            }
            // A dip still belongs to this person. Count and draw this frame, not the last standing pose.
            if primary == nil || Self.samePerson(previous: heldJoints, current: current) {
                absentSince = nil
                return CoachingLockedPose(joints: current, personCount: 1)
            }
        }
        guard locked else {
            return CoachingLockedPose(joints: [:], personCount: 0)
        }
        if absentSince == nil { absentSince = now }
        if let absentSince, now.timeIntervalSince(absentSince) >= Self.releaseAfter {
            locked = false
            heldJoints = [:]
            self.absentSince = nil
            return CoachingLockedPose(joints: [:], personCount: 0)
        }
        return CoachingLockedPose(joints: heldJoints, personCount: 1)
    }

    private static func samePerson(previous: [CoachingJoint: CoachingJointPoint], current: [CoachingJoint: CoachingJointPoint]) -> Bool {
        let core = CoachingPoseFraming.torso.compactMap { previous[$0] }
        guard !core.isEmpty else { return false }
        let px = core.map(\.x).reduce(0, +) / Double(core.count)
        let py = core.map(\.y).reduce(0, +) / Double(core.count)
        let live = current.values.filter { $0.confidence > 0 }
        return live.contains { hypot($0.x - px, $0.y - py) < 0.45 }
    }

    /// Joints Vision still returned, below the drawable score, but near the locked person.
    private static func weakMatch(
        _ bodies: [[CoachingJoint: CoachingJointPoint]],
        previous: [CoachingJoint: CoachingJointPoint]
    ) -> [CoachingJoint: CoachingJointPoint]? {
        bodies.first { samePerson(previous: previous, current: $0) }
    }
}

/// Counts one completed descent-and-return. A twitch faster than `minimumCycle` is ignored.
struct CoachingRepCounter: Sendable {
    private(set) var count = 0
    /// Drawable joints can still form an angle. Green stays at the higher person threshold.
    var minimumConfidence = CoachingPoseFraming.drawConfidence
    var edgeMargin = 0.04
    var minimumCycle: TimeInterval = 0.4
    private var phase = CoachingRepPhase.lockout
    private var cycleStartedAt: Date?
    private var sawDepth = false
    /// Where the visible parts were when the rep started.
    private var home: [CoachingJoint: CoachingJointPoint] = [:]
    private var leftHome = false
    /// Clear travel in normalized frame space. Smaller than this is a flicker.
    private let departDistance = 0.05
    private let returnDistance = 0.02

    mutating func reset() {
        count = 0
        phase = .lockout
        cycleStartedAt = nil
        sawDepth = false
        home = [:]
        leftHome = false
    }

    mutating func observe(movement: CoachingMovement, frame: CoachingPoseFrame, now: Date, resting: Bool = false) -> CoachingRepObservation {
        if resting {
            return CoachingRepObservation(count: count, signal: .seated, phase: .lockout)
        }
        guard movement.countsCameraReps, frame.personCount == 1 else {
            return CoachingRepObservation(count: count, signal: .lost, phase: phase)
        }
        updateVisibleCycle(movement: movement, frame: frame, now: now)
        let seated = isSeated(frame)
        // A squat or hinge held at the bottom also bends the hips and knees.
        // Only call that seated rest after the lifter has stood back up.
        if seated, phase == .lockout { return CoachingRepObservation(count: count, signal: .seated, phase: phase) }
        return CoachingRepObservation(count: count, signal: phase == .lockout ? .lockout : .working, phase: phase)
    }

    /// Joints that describe this movement. Missing ones are skipped; the rest can finish a rep.
    private static func relevantJoints(_ movement: CoachingMovement) -> [CoachingJoint] {
        switch movement {
        case .squat, .lunge, .hinge:
            return [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        case .press, .curl, .row:
            return [.leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist]
        case .other:
            return []
        }
    }

    private mutating func updateVisibleCycle(movement: CoachingMovement, frame: CoachingPoseFrame, now: Date) {
        let visible = Self.relevantJoints(movement).filter { joint in
            guard let point = frame.joints[joint], point.confidence >= minimumConfidence else { return false }
            return point.x >= -0.25 && point.x <= 1.25 && point.y >= -0.25 && point.y <= 1.25
        }
        guard !visible.isEmpty else { return }
        if home.isEmpty {
            for joint in visible { home[joint] = frame.joints[joint] }
            return
        }
        guard let travel = travel(of: visible, in: frame) else { return }
        if !leftHome {
            guard travel >= departDistance else { return }
            leftHome = true
            phase = .descending
            cycleStartedAt = now
            sawDepth = true
            return
        }
        phase = .descending
        guard travel <= returnDistance else { return }
        if let start = cycleStartedAt, now.timeIntervalSince(start) >= minimumCycle {
            count += 1
        }
        leftHome = false
        sawDepth = false
        phase = .lockout
        cycleStartedAt = nil
        home = [:]
        for joint in visible { home[joint] = frame.joints[joint] }
    }

    private func travel(of joints: [CoachingJoint], in frame: CoachingPoseFrame) -> Double? {
        var total = 0.0
        var samples = 0
        for joint in joints {
            guard let origin = home[joint], let point = frame.joints[joint] else { continue }
            let dx = point.x - origin.x
            let dy = point.y - origin.y
            total += (dx * dx + dy * dy).squareRoot()
            samples += 1
        }
        guard samples > 0 else { return nil }
        return total / Double(samples)
    }

    private mutating func updateSquat(_ frame: CoachingPoseFrame, now: Date) {
        guard let angle = bilateralKnee(frame) else { return }
        cycle(isLockout: angle >= 145, isDescending: angle < 145, isDepth: angle < 140, now: now)
    }

    private mutating func updateLunge(_ frame: CoachingPoseFrame, now: Date) {
        guard let left = kneeAngle(frame, side: .left), let right = kneeAngle(frame, side: .right) else { return }
        // Both knees bending together is a squat, not two walking-lunge steps.
        guard abs(left - right) > 8 else { return }
        let front = min(left, right)
        cycle(isLockout: front >= 145, isDescending: front < 145, isDepth: front < 140, now: now)
    }

    private mutating func updatePress(_ frame: CoachingPoseFrame, now: Date) {
        guard let angle = bilateralElbow(frame) else { return }
        cycle(isLockout: angle >= 150, isDescending: angle < 145, isDepth: angle < 140, now: now)
    }

    private mutating func updateCurl(_ frame: CoachingPoseFrame, now: Date) {
        guard let angle = bilateralElbow(frame) else { return }
        cycle(isLockout: angle >= 145, isDescending: angle < 130, isDepth: angle < 130, now: now)
    }

    /// A row is an elbow bend with the same depth gate as a curl. Shoulders stay readable.
    private mutating func updateRow(_ frame: CoachingPoseFrame, now: Date) {
        guard let angle = bilateralElbow(frame) else { return }
        cycle(isLockout: angle >= 145, isDescending: angle < 130, isDepth: angle < 130, now: now)
    }

    private mutating func updateHinge(_ frame: CoachingPoseFrame, now: Date) {
        guard let knee = bilateralKnee(frame), let hip = bilateralHip(frame) else { return }
        // Knees have to stay relatively straight or this is a squat, not a hinge.
        guard knee > 140 else { return }
        cycle(isLockout: hip >= 145, isDescending: hip < 145, isDepth: hip < 140, now: now)
    }

    private mutating func cycle(isLockout: Bool, isDescending: Bool, isDepth: Bool, now: Date) {
        switch phase {
        case .lockout:
            if isDescending {
                phase = .descending
                cycleStartedAt = now
                sawDepth = isDepth
            }
        case .descending:
            if isDepth { sawDepth = true }
            if isLockout {
                finish(now: now)
            } else if sawDepth && !isDepth {
                phase = .ascending
            }
        case .ascending:
            if isDepth {
                sawDepth = true
                phase = .descending
            } else if isLockout {
                finish(now: now)
            }
        }
    }

    private mutating func finish(now: Date) {
        if sawDepth, let start = cycleStartedAt, now.timeIntervalSince(start) >= minimumCycle {
            count += 1
        }
        phase = .lockout
        sawDepth = false
        cycleStartedAt = nil
    }

    private func isSeated(_ frame: CoachingPoseFrame) -> Bool {
        let lower: [CoachingJoint] = [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle, .leftShoulder, .rightShoulder]
        guard CoachingPoseFraming.isUsable(frame, required: lower, minimumConfidence: minimumConfidence, edgeMargin: edgeMargin),
              let leftKnee = kneeAngle(frame, side: .left), let rightKnee = kneeAngle(frame, side: .right),
              let leftHip = hipAngle(frame, side: .left), let rightHip = hipAngle(frame, side: .right) else { return false }
        return leftKnee < 125 && rightKnee < 125 && leftHip < 135 && rightHip < 135
    }

    private func bilateralKnee(_ frame: CoachingPoseFrame) -> Double? {
        let left = kneeAngle(frame, side: .left)
        let right = kneeAngle(frame, side: .right)
        switch (left, right) {
        case let (left?, right?): return min(left, right)
        case let (left?, nil): return left
        case let (nil, right?): return right
        default: return nil
        }
    }

    private func bilateralElbow(_ frame: CoachingPoseFrame) -> Double? {
        let left = elbowAngle(frame, side: .left)
        let right = elbowAngle(frame, side: .right)
        switch (left, right) {
        case let (left?, right?): return min(left, right)
        case let (left?, nil): return left
        case let (nil, right?): return right
        default: return nil
        }
    }

    private func bilateralHip(_ frame: CoachingPoseFrame) -> Double? {
        let left = hipAngle(frame, side: .left)
        let right = hipAngle(frame, side: .right)
        switch (left, right) {
        case let (left?, right?): return min(left, right)
        case let (left?, nil): return left
        case let (nil, right?): return right
        default: return nil
        }
    }

    private func kneeAngle(_ frame: CoachingPoseFrame, side: BodySide) -> Double? {
        guard let hip = frame.joints[side.hip], hip.confidence >= minimumConfidence,
              let knee = frame.joints[side.knee], knee.confidence >= minimumConfidence else { return nil }
        if let ankle = frame.joints[side.ankle], readable(ankle) {
            return coachingJointAngle(at: knee, a: hip, b: ankle)
        }
        // No readable ankle. Treat the thigh against vertical: straight up is a lockout.
        let dx = hip.x - knee.x
        let dy = hip.y - knee.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 0.0001 else { return nil }
        let fromVertical = acos(min(1, max(-1, dy / length))) * 180 / .pi
        return 180 - fromVertical
    }

    private func elbowAngle(_ frame: CoachingPoseFrame, side: BodySide) -> Double? {
        guard let shoulder = frame.joints[side.shoulder], readable(shoulder),
              let elbow = frame.joints[side.elbow], readable(elbow),
              let wrist = frame.joints[side.wrist], readable(wrist) else { return nil }
        return coachingJointAngle(at: elbow, a: shoulder, b: wrist)
    }

    private func hipAngle(_ frame: CoachingPoseFrame, side: BodySide) -> Double? {
        guard let shoulder = frame.joints[side.shoulder], readable(shoulder),
              let hip = frame.joints[side.hip], readable(hip),
              let knee = frame.joints[side.knee], readable(knee) else { return nil }
        return coachingJointAngle(at: hip, a: shoulder, b: knee)
    }

    private func readable(_ point: CoachingJointPoint) -> Bool {
        point.confidence >= minimumConfidence
            && point.x >= -0.05 && point.x <= 1.05 && point.y >= -0.05 && point.y <= 1.05
    }

    private enum BodySide {
        case left, right
        var hip: CoachingJoint { self == .left ? .leftHip : .rightHip }
        var knee: CoachingJoint { self == .left ? .leftKnee : .rightKnee }
        var ankle: CoachingJoint { self == .left ? .leftAnkle : .rightAnkle }
        var shoulder: CoachingJoint { self == .left ? .leftShoulder : .rightShoulder }
        var elbow: CoachingJoint { self == .left ? .leftElbow : .rightElbow }
        var wrist: CoachingJoint { self == .left ? .leftWrist : .rightWrist }
    }
}

/// Completes a set only after the lifter has actually stopped. Hitting the target is not itself a rest.
struct CoachingAutoCompletePolicy: Sendable {
    var lockoutIdle: TimeInterval = 6
    var lostDuration: TimeInterval = 2
    var seatedDuration: TimeInterval = 2
    private var open: (signal: CoachingRestSignal, at: Date)?

    mutating func reset() { open = nil }

    mutating func evaluate(count: Int, signal: CoachingRestSignal, now: Date, enabled: Bool) -> CoachingAutoCompleteDecision {
        guard enabled, count >= 1 else {
            open = nil
            return CoachingAutoCompleteDecision(shouldComplete: false, reps: count)
        }
        let required: TimeInterval
        switch signal {
        case .working:
            open = nil
            return CoachingAutoCompleteDecision(shouldComplete: false, reps: count)
        case .lockout: required = lockoutIdle
        case .lost: required = lostDuration
        case .seated: required = seatedDuration
        }
        if open?.signal != signal { open = (signal, now) }
        let elapsed = now.timeIntervalSince(open?.at ?? now)
        return CoachingAutoCompleteDecision(shouldComplete: elapsed >= required, reps: count)
    }
}

func coachingJointAngle(at joint: CoachingJointPoint, a: CoachingJointPoint, b: CoachingJointPoint) -> Double {
    let v1x = a.x - joint.x, v1y = a.y - joint.y
    let v2x = b.x - joint.x, v2y = b.y - joint.y
    let dot = v1x * v2x + v1y * v2y
    let m1 = (v1x * v1x + v1y * v1y).squareRoot()
    let m2 = (v2x * v2x + v2y * v2y).squareRoot()
    guard m1 > 0.0001, m2 > 0.0001 else { return 180 }
    let cosine = min(1, max(-1, dot / (m1 * m2)))
    return acos(cosine) * 180 / .pi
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

/// Share-card logo and name burned onto a delivered coaching clip. Not the live preview.
enum CoachingRecordingWatermark {
    enum Corner: String, Equatable, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    struct Quartile: Equatable {
        var start: Double
        var end: Double
        var corner: Corner
    }

    static let markPointSize: CGFloat = 32
    static let markColorName = "MasoColor.accent"
    static let name = "MASSO"
    static let namePointSize: CGFloat = 13
    static let nameWeight = "heavy"
    static let nameTracking: CGFloat = 2
    static let nameColorName = "MasoColor.text"
    static let spacing: CGFloat = 10
    static let includesSlogan = false
    static let markFractionOfShorterSide: CGFloat = 0.08
    static let marginFractionOfShorterSide: CGFloat = 0.04
    /// Physical corners across the four quarters of the delivered duration.
    static let cornerOrder: [Corner] = [.topLeft, .bottomRight, .bottomLeft, .topRight]
    static let appliesAfterTimelapseExport = true
    static let appliesToOriginalSpeed = true
    static let appliesDuringLivePreview = false

    static func quartiles(duration: Double) -> [Quartile] {
        let slice = duration / 4
        return cornerOrder.enumerated().map { index, corner in
            Quartile(start: slice * Double(index), end: slice * Double(index + 1), corner: corner)
        }
    }

    static func shorterSide(_ size: CGSize) -> CGFloat { min(size.width, size.height) }
    static func markSide(videoSize: CGSize) -> CGFloat { shorterSide(videoSize) * markFractionOfShorterSide }
    static func uniformScale(videoSize: CGSize) -> CGFloat { markSide(videoSize: videoSize) / markPointSize }
    static func margin(videoSize: CGSize) -> CGFloat { shorterSide(videoSize) * marginFractionOfShorterSide }

    /// Top-left origin, y downward, in the upright video. `designSize` is the unscaled lockup.
    static func lockupFrame(videoSize: CGSize, designSize: CGSize, corner: Corner) -> CGRect {
        let scale = uniformScale(videoSize: videoSize)
        let size = CGSize(width: designSize.width * scale, height: designSize.height * scale)
        let inset = margin(videoSize: videoSize)
        let x: CGFloat
        let y: CGFloat
        switch corner {
        case .topLeft:
            x = inset
            y = inset
        case .topRight:
            x = videoSize.width - inset - size.width
            y = inset
        case .bottomLeft:
            x = inset
            y = videoSize.height - inset - size.height
        case .bottomRight:
            x = videoSize.width - inset - size.width
            y = videoSize.height - inset - size.height
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// Moves the preferred-transform box onto the origin so overlay corners match upright playback.
    static func uprightVideo(naturalSize: CGSize, preferredTransform: CGAffineTransform) -> (renderSize: CGSize, transform: CGAffineTransform) {
        let rect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let renderSize = CGSize(width: abs(rect.width), height: abs(rect.height))
        let transform = preferredTransform.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        return (renderSize, transform)
    }

    private static let gate = NSLock()
    private static var started: Set<URL> = []

    /// Burns the lockup into the file that will be kept. A second call for the same URL does nothing
    /// unless `afterExport` replaces a watermark that ran on the pre-compression file.
    static func burnIn(url: URL, afterExport: Bool = false) async {
        gate.lock()
        if afterExport { started.remove(url) }
        if started.contains(url) {
            gate.unlock()
            return
        }
        started.insert(url)
        gate.unlock()
        let rendered = await MainActor.run { renderLockup() }
        guard let rendered else { return }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("maso-watermark-\(UUID().uuidString).mov")
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            guard CMTimeGetSeconds(duration) > 0,
                  let source = try await asset.loadTracks(withMediaType: .video).first else { return }
            let natural = try await source.load(.naturalSize)
            let preferred = try await source.load(.preferredTransform)
            let upright = uprightVideo(naturalSize: natural, preferredTransform: preferred)
            let composition = AVMutableComposition()
            guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
            let range = CMTimeRange(start: .zero, duration: duration)
            try track.insertTimeRange(range, of: source, at: .zero)
            if let audio = try await asset.loadTracks(withMediaType: .audio).first,
               let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try? audioTrack.insertTimeRange(range, of: audio, at: .zero)
            }
            let videoComposition = AVMutableVideoComposition()
            videoComposition.renderSize = upright.renderSize
            videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = range
            let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
            layerInstruction.setTransform(upright.transform, at: .zero)
            instruction.layerInstructions = [layerInstruction]
            videoComposition.instructions = [instruction]
            videoComposition.animationTool = animationTool(
                renderSize: upright.renderSize,
                duration: CMTimeGetSeconds(duration),
                image: rendered.image,
                designSize: rendered.designSize)
            guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else { return }
            session.videoComposition = videoComposition
            try await session.export(to: temp, as: .mov)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
        }
    }

    private static func animationTool(renderSize: CGSize, duration: Double, image: CGImage, designSize: CGSize) -> AVVideoCompositionCoreAnimationTool {
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: renderSize)
        parent.isGeometryFlipped = true
        let video = CALayer()
        video.frame = parent.frame
        parent.addSublayer(video)
        for quartile in quartiles(duration: duration) {
            let layer = CALayer()
            layer.contents = image
            layer.frame = lockupFrame(videoSize: renderSize, designSize: designSize, corner: quartile.corner)
            layer.opacity = 0
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 1
            show.toValue = 1
            show.beginTime = AVCoreAnimationBeginTimeAtZero + quartile.start
            show.duration = max(0, quartile.end - quartile.start)
            show.fillMode = .removed
            show.isRemovedOnCompletion = true
            layer.add(show, forKey: "quartile")
            parent.addSublayer(layer)
        }
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)
    }

    @MainActor
    private static func renderLockup() -> (image: CGImage, designSize: CGSize)? {
        let renderer = ImageRenderer(content: CoachingWatermarkLockup().environment(\.layoutDirection, .leftToRight))
        renderer.scale = 2
        renderer.isOpaque = false
        guard let image = renderer.uiImage, let cg = image.cgImage else { return nil }
        return (cg, image.size)
    }
}

struct CoachingCaptureSample: Equatable, Sendable {
    var time: Double
    var personCount: Int
    var signal: CoachingRestSignal
    var repCount: Int
    var motion: Double
    var movement: CoachingMovement
    /// One person, normalized, origin at the bottom-left. Nil when the body was not readable.
    var personBox: CGRect? = nil
}

/// One stable crop for an exported clip. Full frame when the person is already large enough.
enum CoachingExportFraming {
    /// Below this fraction of the frame height, the person is small enough to zoom.
    static let smallHeight: CGFloat = 0.45
    /// Extra frame fraction kept around the movement path on every side.
    static let padding: CGFloat = 0.12
    /// Do not crop tighter than this. 2.5× is the strongest scale-up.
    static let maxZoom: CGFloat = 2.5

    static func personBox(joints: [CoachingJoint: CoachingJointPoint], personCount: Int) -> CGRect? {
        guard personCount == 1 else { return nil }
        let points = joints.values.filter { $0.confidence >= 0.35 }
        guard points.count >= 4 else { return nil }
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
        let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard box.width > 0.02, box.height > 0.02 else { return nil }
        return box
    }

    /// `boxes` are normalized upright-frame rects, origin bottom-left. The result stays inside the frame.
    static func crop(boxes: [CGRect]) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let valid = boxes.filter { $0.width > 0.02 && $0.height > 0.02 }
        guard var union = valid.first else { return full }
        for box in valid.dropFirst() { union = union.union(box) }
        guard union.height < smallHeight else { return full }
        var padded = union.insetBy(dx: -padding, dy: -padding)
        let side = min(1, max(padded.width, padded.height, 1 / maxZoom))
        if side >= 0.92 { return full }
        var crop = CGRect(x: padded.midX - side / 2, y: padded.midY - side / 2, width: side, height: side)
        if crop.minX < 0 { crop.origin.x = 0 }
        if crop.minY < 0 { crop.origin.y = 0 }
        if crop.maxX > 1 { crop.origin.x = 1 - crop.width }
        if crop.maxY > 1 { crop.origin.y = 1 - crop.height }
        return crop.intersection(full)
    }
}

struct CoachingTimelineMark: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case exercise, rest, pause, setCompleted, undo, gap
    }
    var time: Double
    var kind: Kind
    var title: String
    var setNumber: Int?
}

enum CoachingCutKind: String, Equatable, Hashable, Codable, Sendable {
    case exercise, uncertain, idle
}

struct CoachingCutTimelineMark: Equatable, Sendable, Identifiable {
    var id: String { "\(start)-\(end)-\(training)" }
    var start: Double
    var end: Double
    var training: Bool
}

enum CoachingCutTimeline {
    /// One row per saved span. Training stays in; idle stays out of the default splice.
    static func marks(_ clips: [CoachingCutClip]) -> [CoachingCutTimelineMark] {
        clips.compactMap { clip in
            guard clip.end - clip.start > 0.05 else { return nil }
            return CoachingCutTimelineMark(
                start: clip.start, end: clip.end, training: clip.included && clip.kind != .idle)
        }.sorted { $0.start < $1.start }
    }

    static func splice(_ clips: [CoachingCutClip]) -> [CoachingCutClip] {
        clips.filter { $0.included && $0.kind != .idle && $0.end - $0.start > 0.05 }
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct CoachingCutClip: Identifiable, Equatable, Hashable, Codable, Sendable {
    var id: String { "\(start)-\(end)" }
    var start: Double
    var end: Double
    var title: String
    var setNumber: Int?
    var kind: CoachingCutKind
    var included: Bool
    /// Union of the person during this clip, so history can crop without the live samples.
    var personBox: CGRect? = nil
}

enum CoachingSessionCut {
    static func clips(samples: [CoachingCaptureSample], timeline: [CoachingTimelineMark], duration: Double) -> [CoachingCutClip] {
        let plan = CoachingCutPlanner().plan(samples: samples, timeline: timeline, duration: duration)
        var clips = plan.exportClips(recordingDuration: duration)
        for index in clips.indices {
            let start = clips[index].start
            let end = clips[index].end
            let boxes = samples.compactMap { sample -> CGRect? in
                guard let box = sample.personBox, sample.time >= start - 0.05, sample.time <= end + 0.05 else { return nil }
                return box
            }
            guard var union = boxes.first else { continue }
            for box in boxes.dropFirst() { union = union.union(box) }
            clips[index].personBox = union
        }
        return clips
    }
}

/// History opens the existing export sheet only when a saved recording file is still there.
enum WorkoutHistoryVideo: Equatable, Sendable {
    case exportSheet

    static func entry(paths: [String?], sessionPaths: [[String]] = [], fileExists: (String) -> Bool) -> WorkoutHistoryVideo? {
        clipURLs(paths: paths, sessionPaths: sessionPaths, fileExists: fileExists).isEmpty ? nil : .exportSheet
    }

    /// The history report shows the button. The finish report does not.
    static func showsOnHistoryReport(isHistory: Bool, paths: [String?], sessionPaths: [[String]] = [], fileExists: (String) -> Bool) -> Bool {
        isHistory && entry(paths: paths, sessionPaths: sessionPaths, fileExists: fileExists) != nil
    }

    static func orderedPaths(setPaths: [String?], sessionPaths: [[String]]) -> [String] {
        var ordered: [String] = []
        if let list = sessionPaths.first(where: { !$0.isEmpty }) {
            for path in list where !ordered.contains(path) { ordered.append(path) }
        }
        for path in setPaths.compactMap({ $0 }) where !ordered.contains(path) { ordered.append(path) }
        return ordered
    }

    static func clipURLs(paths: [String?], sessionPaths: [[String]] = [], fileExists: (String) -> Bool) -> [URL] {
        orderedPaths(setPaths: paths, sessionPaths: sessionPaths).compactMap { path in
            guard let url = CoachingRecordingStore.fileURL(relativePath: path), fileExists(path) else { return nil }
            return url
        }
    }
}

enum CoachingSessionVideoAttachment {
    static func applying(paths: [String], sessionID: String, cut: [CoachingCutClip] = [], to records: [SetRecord]) -> [SetRecord] {
        guard !paths.isEmpty || !cut.isEmpty else { return records }
        return records.map { record in
            guard record.workoutSessionID == sessionID else { return record }
            var copy = record
            if !paths.isEmpty { copy.coachingSessionVideoPaths = paths }
            if !cut.isEmpty { copy.coachingSessionCut = cut }
            return copy
        }
    }
}

/// Completion-page entry. A recorded session leads with the video; otherwise the report stays primary.
enum WorkoutCompletionAction: Equatable, Sendable {
    case video
    case summary

    static func primary(didRecord: Bool) -> WorkoutCompletionAction {
        didRecord ? .video : .summary
    }

    static func showsVideo(didRecord: Bool) -> Bool { didRecord }
}

struct CoachingCutPlan: Equatable, Sendable {
    var clips: [CoachingCutClip]
    var keptSeconds: Double
    var offerFullRecording: Bool

    /// Training clips stay included. Idle marks stay out. A recording with no training span stays one full clip.
    func exportClips(recordingDuration: Double) -> [CoachingCutClip] {
        let training = clips.filter { $0.kind != .idle && $0.end - $0.start > 0.05 }
        if offerFullRecording || training.isEmpty {
            return [CoachingCutClip(
                start: 0, end: max(recordingDuration, 0.1), title: "Full recording",
                setNumber: nil, kind: .exercise, included: true)]
        }
        return clips.map { clip in
            var copy = clip
            if copy.kind != .idle { copy.included = true }
            return copy
        }
    }
}

/// Recording-first edit. Motion and the set/rest timeline decide the spans.
/// The live rep signal is only a hint.
struct CoachingCutPlanner: Sendable {
    var padding: Double = 0.75
    var mergeGap: Double = 2
    var minimumKept: Double = 3
    var stillMotion: Double = 0.012
    var lockoutWaste: TimeInterval = 6
    var lostWaste: TimeInterval = 2
    var seatedWaste: TimeInterval = 2

    func plan(samples: [CoachingCaptureSample], timeline: [CoachingTimelineMark], duration: Double) -> CoachingCutPlan {
        guard duration > 0.05 else {
            return CoachingCutPlan(clips: [], keptSeconds: 0, offerFullRecording: true)
        }
        var points = samples.sorted { $0.time < $1.time }
        if let first = points.first, first.time > 0 {
            var lead = first
            lead.time = 0
            points.insert(lead, at: 0)
        }
        var runs: [(tag: Tag, start: Double, end: Double)] = []
        var previousRep = 0
        for index in points.indices {
            let sample = points[index]
            let end = index + 1 < points.count ? points[index + 1].time : duration
            let tag = tag(sample, previousRep: previousRep, timeline: timeline)
            previousRep = max(previousRep, sample.repCount)
            guard end > sample.time else { continue }
            if var last = runs.last, last.tag == tag {
                last.end = end
                runs[runs.count - 1] = last
            } else {
                runs.append((tag, sample.time, end))
            }
        }
        var kept: [(start: Double, end: Double, uncertain: Bool)] = []
        for run in runs where !shouldDrop(run.tag, length: run.end - run.start) {
            kept.append((run.start, run.end, run.tag == .uncertain))
        }
        var padded = kept.map { item in
            (start: max(0, item.start - padding), end: min(duration, item.end + padding), uncertain: item.uncertain)
        }.sorted { $0.start < $1.start }
        var merged: [(start: Double, end: Double, uncertain: Bool)] = []
        for item in padded {
            if var last = merged.last, item.start - last.end < mergeGap {
                last.end = max(last.end, item.end)
                last.uncertain = last.uncertain && item.uncertain
                merged[merged.count - 1] = last
            } else {
                merged.append(item)
            }
        }
        let included = merged.map { item -> CoachingCutClip in
            let label = label(at: (item.start + item.end) / 2, timeline: timeline)
            return CoachingCutClip(
                start: item.start, end: item.end, title: label.title, setNumber: label.setNumber,
                kind: item.uncertain ? .uncertain : .exercise, included: true)
        }
        let idle = Self.idleMarks(covering: included, runs: runs, drop: { tag, length in
            self.shouldDrop(tag, length: length)
        })
        let clips = (included + idle).sorted { $0.start < $1.start }
        let keptSeconds = included.reduce(0) { $0 + max(0, $1.end - $1.start) }
        return CoachingCutPlan(clips: clips, keptSeconds: keptSeconds, offerFullRecording: included.isEmpty)
    }

    /// Time the planner dropped, saved as a non-training mark instead of being left off the cut.
    private static func idleMarks(
        covering included: [CoachingCutClip],
        runs: [(tag: Tag, start: Double, end: Double)],
        drop: (Tag, Double) -> Bool
    ) -> [CoachingCutClip] {
        var marks: [CoachingCutClip] = []
        for run in runs where drop(run.tag, run.end - run.start) {
            var cursor = run.start
            let covers = included.filter { $0.end > run.start && $0.start < run.end }.sorted { $0.start < $1.start }
            for cover in covers {
                if cover.start > cursor + 0.05 {
                    marks.append(CoachingCutClip(
                        start: cursor, end: min(cover.start, run.end), title: "", setNumber: nil,
                        kind: .idle, included: false))
                }
                cursor = max(cursor, cover.end)
            }
            if run.end > cursor + 0.05 {
                marks.append(CoachingCutClip(
                    start: cursor, end: run.end, title: "", setNumber: nil,
                    kind: .idle, included: false))
            }
        }
        return marks
    }

    private enum Tag { case keep, lockout, seated, lost, still, uncertain }

    private enum Window { case open, exercise, rest }

    /// Rest and a completed set are not training. An exercise mark opens a set.
    private func window(at time: Double, timeline: [CoachingTimelineMark]) -> Window {
        guard !timeline.isEmpty else { return .open }
        var window = Window.open
        for mark in timeline.sorted(by: { $0.time < $1.time }) where mark.time <= time + 0.001 {
            switch mark.kind {
            case .exercise, .undo: window = .exercise
            case .rest, .pause, .setCompleted: window = .rest
            case .gap: break
            }
        }
        return window
    }

    private func tag(_ sample: CoachingCaptureSample, previousRep: Int, timeline: [CoachingTimelineMark]) -> Tag {
        switch window(at: sample.time, timeline: timeline) {
        case .rest:
            return .seated
        case .exercise, .open:
            if sample.personCount > 1 { return .uncertain }
            if sample.motion > stillMotion { return .keep }
            if sample.repCount > previousRep || sample.signal == .working { return .keep }
            return poseTag(sample)
        }
    }

    private func poseTag(_ sample: CoachingCaptureSample) -> Tag {
        if sample.personCount > 1 { return .uncertain }
        if sample.personCount <= 0 || sample.signal == .lost { return .lost }
        if sample.signal == .seated { return .seated }
        if sample.signal == .lockout { return .lockout }
        return .still
    }

    private func shouldDrop(_ tag: Tag, length: Double) -> Bool {
        switch tag {
        case .keep, .uncertain: return false
        case .lockout, .still: return length >= lockoutWaste
        case .seated: return length >= seatedWaste
        case .lost: return length >= lostWaste
        }
    }

    /// Timeline labels the clip. It does not put a resting span back in, or keep a still tail.
    private func label(at time: Double, timeline: [CoachingTimelineMark]) -> (title: String, setNumber: Int?) {
        var title = "Exercise"
        var setNumber: Int?
        for mark in timeline.sorted(by: { $0.time < $1.time }) where mark.time <= time + 0.001 {
            switch mark.kind {
            case .exercise, .rest:
                if !mark.title.isEmpty { title = mark.title }
                if let number = mark.setNumber { setNumber = number }
            case .setCompleted, .undo:
                if let number = mark.setNumber { setNumber = number }
            case .pause, .gap:
                break
            }
        }
        return (title, setNumber)
    }
}

private struct CoachingWatermarkLockup: View {
    var body: some View {
        HStack(spacing: CoachingRecordingWatermark.spacing) {
            MasoMarkIcon(color: MasoColor.accent)
                .frame(width: CoachingRecordingWatermark.markPointSize, height: CoachingRecordingWatermark.markPointSize)
            Text(verbatim: CoachingRecordingWatermark.name)
                .font(.system(size: CoachingRecordingWatermark.namePointSize, weight: .heavy))
                .tracking(CoachingRecordingWatermark.nameTracking)
                .foregroundStyle(MasoColor.text)
        }
        .fixedSize()
    }
}
