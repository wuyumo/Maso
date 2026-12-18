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

enum CoachingRecordingState: Equatable {
    case idle, starting, recording, finishing

    mutating func requestStart() -> Bool {
        guard self == .idle else { return false }
        self = .starting
        return true
    }

    mutating func confirmStart() -> Bool {
        guard self == .starting else { return false }
        self = .recording
        return true
    }

    mutating func beginFinishing() -> Bool {
        guard self == .starting || self == .recording else { return false }
        self = .finishing
        return true
    }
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
        // Older installations may have opted in globally. Consent is now per workout.
        override == true
    }

    /// What the player should show after it is dismissed and opened again from the home bar.
    /// The minimized bar only returns when camera mode itself returns.
    static func restoredPresentation(settingsEnabled: Bool, override: Bool?, cardMinimized: Bool) -> (cameraEnabled: Bool, cardMinimized: Bool) {
        let cameraEnabled = sessionEnabled(settingsEnabled: settingsEnabled, override: override)
        return (cameraEnabled, cameraEnabled && cardMinimized)
    }

    /// The camera card no longer has an expand button. Use the top-bar close button to leave AI Assist.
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
    /// The assistant entry is available only while the camera stage is off.
    static let enterCameraSymbol = "person.fill.viewfinder"
    static let enterCameraChevron = "chevron.down"
    static func showsEnterCameraButton(cameraStageOn: Bool) -> Bool {
        !cameraStageOn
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

/// Controls the transient intro label expansion of the camera-off top-leading AI Training Assist button.
/// Users who have used AI Training Assist in fewer than 3 workouts briefly see the labeled capsule for
/// 3.5 seconds at the start of a workout before it collapses to a 48×48 circular Liquid Glass icon button.
struct CameraAssistEntryLabelPolicy: Equatable, Sendable {
    static let usedSessionsDefaultsKey = "maso.cameraAssistUsedSessions"
    static let introSessionLimit = 3
    static let introDisplayDuration: TimeInterval = 3.5

    enum Presentation: Equatable, Sendable {
        case expandedLabel
        case iconOnly
    }

    enum DebugOverride: Equatable, Sendable {
        case none
        case forceExpanded
        case forceCollapsed
        case customDuration(TimeInterval)
    }

    private(set) var usedSessionsCount: Int
    private(set) var activeSessionID: String?
    private(set) var introCompletedForSession = false
    private(set) var recordedUsageForSession = false
    private(set) var presentation: Presentation = .iconOnly
    var debugOverride: DebugOverride

    init(usedSessionsCount: Int = 0, debugOverride: DebugOverride = .none) {
        self.usedSessionsCount = max(0, usedSessionsCount)
        self.debugOverride = debugOverride
    }

    var isExpanded: Bool {
        presentation == .expandedLabel
    }

    /// Reads the persisted count of workouts in which the user successfully entered AI Training Assist.
    static func loadUsedSessionsCount(
        from defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Int {
        #if DEBUG
        if let raw = environment["MASO_ASSIST_ENTRY_USED_SESSIONS"],
           let parsed = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return max(0, parsed)
        }
        #endif
        return max(0, defaults.integer(forKey: usedSessionsDefaultsKey))
    }

    /// Resolves DEBUG-only UI test overrides; always returns `.none` in Release builds.
    static func currentDebugOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DebugOverride {
        #if DEBUG
        if let mode = environment["MASO_ASSIST_ENTRY_LABEL_MODE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() {
            switch mode {
            case "expanded":
                return .forceExpanded
            case "collapsed":
                return .forceCollapsed
            default:
                break
            }
        }
        if let rawDuration = environment["MASO_ASSIST_ENTRY_LABEL_DURATION"],
           let seconds = Double(rawDuration.trimmingCharacters(in: .whitespacesAndNewlines)),
           seconds >= 0 {
            return .customDuration(seconds)
        }
        #endif
        return .none
    }

    /// Effective auto-collapse delay for the current expanded intro, or `nil` if no timer should run.
    var autoCollapseDelay: TimeInterval? {
        guard presentation == .expandedLabel else { return nil }
        switch debugOverride {
        case .forceExpanded:
            return nil
        case .forceCollapsed:
            return 0
        case .customDuration(let seconds):
            return max(0, seconds)
        case .none:
            return Self.introDisplayDuration
        }
    }

    /// Synchronizes policy when a workout session starts, changes, or clears.
    /// Re-syncing the same `sessionID` never re-expands the label mid-workout.
    @discardableResult
    mutating func syncSession(id sessionID: String?, cameraStageOn: Bool) -> Presentation {
        guard let sessionID, !sessionID.isEmpty else {
            activeSessionID = nil
            introCompletedForSession = false
            recordedUsageForSession = false
            presentation = .iconOnly
            return presentation
        }
        if activeSessionID == sessionID {
            if cameraStageOn {
                collapseForUserAction()
            }
            return presentation
        }
        activeSessionID = sessionID
        recordedUsageForSession = false
        switch debugOverride {
        case .forceExpanded:
            introCompletedForSession = cameraStageOn
            presentation = cameraStageOn ? .iconOnly : .expandedLabel
        case .forceCollapsed:
            introCompletedForSession = true
            presentation = .iconOnly
        case .none, .customDuration:
            if !cameraStageOn && usedSessionsCount < Self.introSessionLimit {
                introCompletedForSession = false
                presentation = .expandedLabel
            } else {
                introCompletedForSession = true
                presentation = .iconOnly
            }
        }
        return presentation
    }

    /// Invoked when the 3.5s intro timer completes naturally.
    mutating func handleAutoCollapseTimerFired() {
        guard debugOverride != .forceExpanded else { return }
        introCompletedForSession = true
        presentation = .iconOnly
    }

    /// Invoked when the user taps the entry button or interacts with workout controls (exercise switch, set completion, playlist).
    mutating func collapseForUserAction() {
        introCompletedForSession = true
        presentation = .iconOnly
    }

    /// Invoked when exiting camera assist back to the camera-off player in the same workout.
    mutating func handleCameraExited() {
        introCompletedForSession = true
        presentation = .iconOnly
    }

    /// Records the first successful entry into AI Training Assist for the current workout session.
    /// Repeated camera enter/exit cycles within the same workout only increment once.
    @discardableResult
    mutating func recordCameraAssistEntered(defaults: UserDefaults? = nil) -> Bool {
        collapseForUserAction()
        guard activeSessionID != nil, !recordedUsageForSession else { return false }
        recordedUsageForSession = true
        usedSessionsCount += 1
        defaults?.set(usedSessionsCount, forKey: Self.usedSessionsDefaultsKey)
        return true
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
    /// Form copy stays on screen. It does not take the speaker, with or without headphones.
    /// Companion lines use `CoachingCoachSpeech.allowsSpeech(muted:)`.
    static func decision(hasExternalAudioRoute: Bool) -> CoachingSpeechDecision {
        _ = hasExternalAudioRoute
        return CoachingSpeechDecision(showText: true, speak: false)
    }
}

/// Shows setup text once per exercise in this workout.
enum CoachingExerciseGuidance {
    static func firstSet(exerciseID: String, cue: CoachingCue, alreadyShown: Set<String>) -> String? {
        guard !exerciseID.isEmpty, !alreadyShown.contains(exerciseID) else { return nil }
        return cue.title + ". " + cue.detail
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

    func canSpeakCorrection(at now: Date) -> Bool {
        guard let lastSpokenAt else { return true }
        return now.timeIntervalSince(lastSpokenAt) >= 1.2
    }

    /// Preserves cooldown and already-encouraged count across tracking flickers, pauses,
    /// or camera switches so an unchanged odd count cannot immediately re-trigger "nice".
    mutating func cancelPendingRepPreservingCount(currentCount: Int) {
        phase = .lockout
        hadPerson = false
        announcedLost = false
        if currentCount >= 1 {
            lastEncouragedCount = max(lastEncouragedCount ?? 0, currentCount)
        }
    }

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
        if !cameraOn || resting || (signal == .seated && count <= previousCount) { return nil }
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
        if !spokePhaseCue, phase == .descending || (movement == .press && phase == .ascending),
           let cue = Self.phaseCue(movement: movement, phase: phase, languageCode: languageCode) {
            spokePhaseCue = true
            return emit(cue, now: now)
        }
        guard signal == .lockout, phase == .lockout, count >= 1, count == previousCount else { return nil }
        guard lastEncouragedCount != count else { return nil }
        if let lastCountAt, now.timeIntervalSince(lastCountAt) < Self.countClearance { return nil }
        let decade = count % 10 == 0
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

struct CoachingImageSize: Equatable, Sendable {
    var width: Double
    var height: Double
}

struct CoachingPoseFrame: Equatable, Sendable {
    var personCount: Int
    var joints: [CoachingJoint: CoachingJointPoint]
    /// Upright, uncropped image size in pixels. V2 pull-up geometry uses it to undo aspect-ratio distortion.
    var imageSize: CoachingImageSize? = nil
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
    private var pending: (id: String, facing: CoachingCameraFacing, start: Date, last: Date, frames: Int)?

    mutating func clearPending() { pending = nil }

    mutating func evaluateLive(movement: CoachingMovement, facing: CoachingCameraFacing,
                               frame: CoachingPoseFrame, signal: CoachingRestSignal,
                               now: Date, languageCode: String) -> FormCue? {
        guard signal == .working, frame.personCount == 1,
              let cue = detect(movement: movement, facing: facing, frame: frame, languageCode: languageCode) else {
            pending = nil
            return nil
        }
        guard let prior = pending, prior.id == cue.id, prior.facing == facing,
              now > prior.last, now.timeIntervalSince(prior.last) <= 0.45 else {
            pending = (cue.id, facing, now, now, 1)
            return nil
        }
        pending = (cue.id, facing, prior.start, now, prior.frames + 1)
        guard prior.frames >= 2, now.timeIntervalSince(prior.start) >= 0.22 else { return nil }
        return fire(cue, now: now)
    }

    mutating func evaluate(movement: CoachingMovement, facing: CoachingCameraFacing, frame: CoachingPoseFrame, now: Date, languageCode: String) -> FormCue? {
        guard let cue = detect(movement: movement, facing: facing, frame: frame, languageCode: languageCode) else { return nil }
        return fire(cue, now: now)
    }

    private mutating func fire(_ cue: FormCue, now: Date) -> FormCue? {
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

    /// Camera coaching replaces the playback footer with one square clear-glass card.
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
    /// Corner inset shared by camera-off top controls (`AI Training Assist` & heart rate) and camera card corner buttons.
    static let heartRateCornerInset: CGFloat = 20
    /// Diameter/height of the camera-off AI Training Assist Liquid Glass control, matching the 48pt heart rate capsule.
    static let assistEntryButtonSide: CGFloat = 48
    static let compactPrimarySide: CGFloat = 56
    static let compactSpacing: CGFloat = 6
    /// Top bar action button side (≥44pt hit target).
    static let flipButtonSide: CGFloat = 44
    static let recordCircleSide: CGFloat = 44
    /// Explicit minimum horizontal gap between the camera top-bar HUD capsule and adjacent controls (Close / Record).
    static let topBarMinimumGap: CGFloat = 10

    struct TopBarHUDPlacement: Equatable {
        let minX: CGFloat
        let width: CGFloat
        var maxX: CGFloat { minX + width }
        var midX: CGFloat { minX + width / 2 }
    }

    /// Computes the horizontal frame of the camera top-bar HUD capsule inside `containerWidth`.
    /// - Idle: prefers the geometric center of `containerWidth`, clamped strictly inside the safe corridor.
    /// - Recording: shifts smoothly left to the center of the open corridor between Close and the expanded
    ///   `[Record | Flip]` cluster while preserving at least `minGap` on both sides.
    static func topBarHUDPlacement(
        containerWidth: CGFloat,
        leadingWidth: CGFloat,
        hudIdealWidth: CGFloat,
        trailingWidth: CGFloat,
        isRecording: Bool,
        minGap: CGFloat = topBarMinimumGap
    ) -> TopBarHUDPlacement {
        let safeMinX = leadingWidth + minGap
        let trailingMinX = containerWidth - trailingWidth
        let safeMaxX = trailingMinX - minGap
        let corridorWidth = max(0, safeMaxX - safeMinX)
        let width = min(max(0, hudIdealWidth), corridorWidth)
        let corridorCenteredMinX = safeMinX + (corridorWidth - width) / 2
        guard !isRecording else {
            return TopBarHUDPlacement(minX: corridorCenteredMinX, width: width)
        }
        let centeredMinX = (containerWidth - width) / 2
        let clampedMinX = min(max(centeredMinX, safeMinX), max(safeMinX, safeMaxX - width))
        return TopBarHUDPlacement(minX: clampedMinX, width: width)
    }
    /// Bottom card restores the exercise demo video and sheet grabber on a pure transparent glass surface.
    static let cameraCardShowsDemoImage = true
    static let cameraCardShowsSheetHandle = true
    /// Top bar uses the 3-segment Liquid Glass layout with no legacy black assistant box.
    static let topBarHasLegacyAssistantBox = false
    static let topBarLeadingRole = "close"
    static let topBarTrailingRoles = ["record", "flip"]
    /// Camera-on playlist opens in a native `.sheet` instead of replacing the bottom card.
    static let cameraPlaylistUsesNativeSheet = true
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
    /// iOS 26 camera card only. `.clear` is the pure transmissive system glass; other cards stay `.regular`.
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
    /// Camera-on playlist now opens in a native `.sheet`, never replacing the bottom card body.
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
    /// Swiping up on the camera bottom sheet is disabled so users cannot accidentally exit AI Assist or stop recording.
    static let cameraCardAllowsSwipeUp = false
    /// Clamps vertical drag translation on the camera bottom sheet: upward drags produce zero movement.
    static func cardDragOffset(for verticalTranslation: CGFloat) -> CGFloat {
        max(0, verticalTranslation)
    }
    /// The expanded card body takes downward drag like the handle; upward drag is ignored. The playlist keeps its own scroll.
    static func cardBodyAcceptsDrag(playlistExpanded: Bool) -> Bool { !playlistExpanded }
    static let cardDragIsHandleOnly = false
    /// Standard sheet grabber on the camera card (drag down to minimize).
    static let sheetHandleWidth: CGFloat = 36
    static let sheetHandleHeight: CGFloat = 5

    enum HandleDrag: Equatable {
        case collapse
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
        if playlistExpanded || youTubeActive { return .trainingCard }
        return .dismissPlayer
    }

    /// Down past the minimize threshold collapses the card. Upward drags are completely ignored so swiping up
    /// never closes AI Assist or stops recording. Playlist scrolling does not count as a card drag.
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
    /// Rep-based sets can all count; timed and countdown sets stay excluded by the player.
    var countsCameraReps: Bool { true }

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
        // A seated close-up often has no hips. Require corroborating upper-body landmarks.
        if ok(.nose) && (ok(.leftShoulder) || ok(.rightShoulder)) { return true }
        if [CoachingJoint.leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .nose]
            .filter({ (joints[$0]?.confidence ?? 0) >= drawConfidence }).count >= 3,
           torso.prefix(2).contains(where: { (joints[$0]?.confidence ?? 0) >= drawConfidence }) { return true }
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
            return ready([.leftShoulder, .leftWrist]) || ready([.rightShoulder, .rightWrist])
        }
    }
}

struct CoachingLockedPose: Equatable, Sendable {
    var joints: [CoachingJoint: CoachingJointPoint]
    var personCount: Int
    var held = false
}

/// Frame-local geometry only. A held outline is never a new measurement.
struct CoachingPersonLock: Equatable, Sendable {
    static let releaseAfter: TimeInterval = 0.6
    private var heldJoints: [CoachingJoint: CoachingJointPoint] = [:]
    private var absentSince: Date?

    mutating func update(bodies: [[CoachingJoint: CoachingJointPoint]], now: Date) -> CoachingLockedPose {
        if heldJoints.isEmpty {
            let readable = bodies.filter { CoachingPoseFraming.hasReadablePerson($0) }
            guard let primary = CoachingPoseFraming.primaryJoints(readable) else {
                return .init(joints: CoachingPoseFraming.primaryJoints(bodies) ?? [:], personCount: 0)
            }
            heldJoints = primary
            return .init(joints: primary, personCount: 1)
        }

        // Compare corresponding anchors before considering size or confidence. Never
        // hand the lock to a distant bystander just because their pose scores higher.
        let matches = bodies.compactMap { body -> (Double, [CoachingJoint: CoachingJointPoint])? in
            let distances = CoachingPoseFraming.torso.compactMap { key -> Double? in
                guard let a = heldJoints[key], let b = body[key],
                      min(a.confidence, b.confidence) >= CoachingPoseFraming.drawConfidence else { return nil }
                return hypot(a.x - b.x, (a.y - b.y) * 0.6)
            }
            guard !distances.isEmpty else { return nil }
            let distance = distances.reduce(0, +) / Double(distances.count)
            return distance < 0.22 ? (distance, body) : nil
        }.sorted { $0.0 < $1.0 }
        if let match = matches.first, matches.count == 1 || matches[1].0 - match.0 > 0.035 {
            if CoachingPoseFraming.hasReadablePerson(match.1) {
                heldJoints = match.1
                absentSince = nil
                return .init(joints: match.1, personCount: 1)
            }
            if absentSince == nil { absentSince = now }
            if let absentSince, now.timeIntervalSince(absentSince) < Self.releaseAfter {
                return .init(joints: match.1, personCount: 1, held: true)
            }
        }
        if absentSince == nil { absentSince = now }
        if let absentSince, now.timeIntervalSince(absentSince) >= Self.releaseAfter {
            heldJoints = [:]
            self.absentSince = nil
            return .init(joints: [:], personCount: 0)
        }
        return .init(joints: heldJoints, personCount: 1, held: true)
    }
}

/// Counts completed repetitions using body-relative angles and adaptive peak-valley hysteresis.
/// A twitch faster than `minimumCycle` is ignored, and body sway or walk-in drift self-heals.
struct CoachingRepCounter: Sendable {
    private(set) var count = 0
    /// Drawable joints can still form an angle. Green stays at the higher person threshold.
    var minimumConfidence = CoachingPoseFraming.drawConfidence
    var edgeMargin = 0.04
    var minimumCycle: TimeInterval = 0.4
    private var phase = CoachingRepPhase.lockout
    private var cycleStartedAt: Date?
    private var sawDepth = false

    private enum MetricChannel: Equatable, Hashable, Sendable {
        case kneeAngle
        case hipY
        case elbowAngle
        case wristToElbowY
        case hipAngle
        case shoulderY
        case wristToShoulderY
        case wristSpreadX
    }

    private struct MetricSample: Sendable {
        var channel: MetricChannel
        var value: Double
        var departThreshold: Double
        var minReversal: Double
        var turnaroundTolerance: Double
        var fixedDirection: Double?
    }

    private var lastMovement: CoachingMovement?
    private var pullUpV2 = PullUpRepCounterV2()
    private var v2BaseCount = 0
    private var v2ExerciseID: String?
    private var activeRouteLabel: String?
    private(set) var lastPullUpStep: PullUpStepResult?
    private(set) var lastExerciseRouteLabel: String?
    private var baselines: [MetricChannel: Double] = [:]
    private var activeChannel: MetricChannel?
    private var activeDirection: Double = 0
    private var lockedChannel: MetricChannel?
    private var lockedDirection: Double?
    private var lockConfirmedReps = 0
    private var lastCompletedAt: Date?
    private var startValue: Double = 0
    private var extremeValue: Double = 0
    private var peakReturn: Double = 0
    private var peakReturnReachedAt: Date?
    private var channelMissingSince: Date?

    private var lastHipSample: (value: Double, time: Date)?
    private var returnFraction: Double {
        if lastMovement == .press { return activeDirection > 0 ? 0.84 : 0.82 }
        if lastMovement == .other && activeChannel == .hipY { return 0.90 }
        return 0.70
    }
    private let channelMissingGrace: TimeInterval = 0.5
    private let plateauFinishDelay: TimeInterval = 0.45
    private let unconfirmedLockIdleTimeout: TimeInterval = 2.5
    private let confirmedLockIdleTimeout: TimeInterval = 5.0

    mutating func reset() {
        count = 0
        resetTrackingState()
        lastMovement = nil
        pullUpV2.reset()
        v2BaseCount = 0
        v2ExerciseID = nil
        activeRouteLabel = nil
        lastPullUpStep = nil
        lastExerciseRouteLabel = nil
    }

    /// Keeps confirmed count for pause/camera switch; clears half rep, baseline and filters.
    mutating func cancelPendingRepPreservingCount() {
        resetTrackingState()
        pullUpV2.cancelPendingRep()
        lastMovement = nil
        lastPullUpStep = nil
    }

    private mutating func resetTrackingState() {
        phase = .lockout
        cycleStartedAt = nil
        sawDepth = false
        lastHipSample = nil
        baselines = [:]
        activeChannel = nil
        activeDirection = 0
        lockedChannel = nil
        lockedDirection = nil
        lockConfirmedReps = 0
        lastCompletedAt = nil
        startValue = 0
        extremeValue = 0
        peakReturn = 0
        peakReturnReachedAt = nil
        channelMissingSince = nil
    }

    mutating func observe(movement: CoachingMovement, frame: CoachingPoseFrame, now: Date, resting: Bool = false) -> CoachingRepObservation {
        if resting {
            return CoachingRepObservation(count: count, signal: .seated, phase: .lockout)
        }
        guard movement.countsCameraReps,
              CoachingPoseFraming.canCount(movement, frame, minimumConfidence: minimumConfidence) else {
            if channelMissingSince == nil { channelMissingSince = now }
            if let missing = channelMissingSince, now.timeIntervalSince(missing) >= channelMissingGrace {
                resetTrackingState()
            }
            return CoachingRepObservation(count: count, signal: .lost, phase: phase)
        }
        if let lastMovement, lastMovement != movement {
            resetTrackingState()
        }
        lastMovement = movement
        updateWave(movement: movement, frame: frame, now: now)
        let seated = (movement == .squat || movement == .lunge || movement == .hinge) && isSeated(frame)
        // A squat or hinge held at the bottom also bends the hips and knees.
        // Only call that seated rest after the lifter has stood back up.
        if seated, phase == .lockout { return CoachingRepObservation(count: count, signal: .seated, phase: phase) }
        // The internal phase tracks departure and return. A bottom-start
        // press departs upwards, so the audible instruction must flip too.
        var reportedPhase = phase
        if movement == .press, activeChannel == .elbowAngle, activeDirection > 0 {
            reportedPhase = phase == .descending ? .ascending : .descending
        }
        return CoachingRepObservation(count: count, signal: phase == .lockout ? .lockout : .working, phase: reportedPhase)
    }

    /// Routes by stable exercise ID when V2 is enabled; otherwise keeps the legacy path unchanged.
    mutating func observe(
        exerciseID: String,
        movement: CoachingMovement,
        frame: CoachingPoseFrame,
        now: Date,
        monotonicTime: TimeInterval,
        frameSeq: Int = 0,
        framePTS: TimeInterval? = nil,
        facing: CoachingCameraFacing = .front,
        cameraStable: Bool? = nil,
        up: CGPoint? = nil,
        v2Enabled: Bool,
        sessionID: String = "session",
        setID: String = "set",
        resting: Bool = false
    ) -> CoachingRepObservation {
        let route = CoachingExerciseRoute.resolve(exerciseID: exerciseID, movement: movement, v2Enabled: v2Enabled)
        let routeLabel = route.label
        lastExerciseRouteLabel = routeLabel
        if activeRouteLabel != routeLabel || v2ExerciseID != exerciseID {
            resetTrackingState()
            resetActivePullUpState()
            if case .pullUpV2 = route {
                v2BaseCount = count
                v2ExerciseID = exerciseID
            } else if case .unsupportedVariant = route {
                v2BaseCount = count
                v2ExerciseID = exerciseID
            } else {
                v2BaseCount = 0
                v2ExerciseID = exerciseID
            }
            activeRouteLabel = routeLabel
        }
        if resting {
            resetTrackingState()
            pullUpV2.reset()
            lastPullUpStep = nil
            return CoachingRepObservation(count: count, signal: .seated, phase: .lockout)
        }
        switch route {
        case .legacy:
            lastPullUpStep = nil
            return observe(movement: movement, frame: frame, now: now)
        case .unsupportedVariant(_):
            pullUpV2.reset()
            var record = CoachingTraceRecord()
            record.kind = "route"
            record.profile = PullUpCountingConfig.version
            record.exerciseID = exerciseID
            record.setID = setID
            record.route = routeLabel
            record.rejectReason = PullUpRejectReason.unsupportedVariant.rawValue
            record.monotonicTime = monotonicTime
            lastPullUpStep = PullUpStepResult(
                count: 0, stateBefore: .seek, stateAfter: .seek, features: nil,
                rejectReason: .unsupportedVariant, repEvent: nil, readyEvent: false, trace: record)
            return CoachingRepObservation(count: count, signal: .lockout, phase: .lockout)
        case .pullUpV2:
            let step = pullUpV2.observe(
                frame, at: monotonicTime, frameSeq: frameSeq, framePTS: framePTS,
                exerciseID: exerciseID, sessionID: sessionID, setID: setID,
                facing: facing, cameraStable: cameraStable, up: up)
            lastPullUpStep = step
            count = v2BaseCount + step.count
            let phase: CoachingRepPhase
            let signal: CoachingRestSignal
            switch step.stateAfter {
            case .up, .top:
                phase = .descending
                signal = .working
            case .down:
                phase = .ascending
                signal = .working
            case .ready, .seek:
                phase = .lockout
                if step.rejectReason == .personLost || step.rejectReason == .multiplePeople {
                    signal = .lost
                } else {
                    signal = .lockout
                }
            }
            return CoachingRepObservation(count: count, signal: signal, phase: phase)
        }
    }

    private mutating func resetActivePullUpState() {
        pullUpV2.reset()
        lastPullUpStep = nil
    }

    private mutating func updateWave(movement: CoachingMovement, frame: CoachingPoseFrame, now: Date) {
        let candidates = metricCandidates(for: movement, frame: frame)
        // A cut or a change of tracked person can move the hips across the
        // frame in one sample. Never join the two sides into one squat.
        if movement == .squat, let hip = candidates.first(where: { $0.channel == .hipY }) {
            if let previous = lastHipSample, now.timeIntervalSince(previous.time) < 0.3,
               abs(previous.value - hip.value) > 0.45 {
                resetTrackingState()
                seedBaselines(from: candidates)
            }
            lastHipSample = (hip.value, now)
        }
        if let channel = activeChannel {
            guard let sample = candidates.first(where: { $0.channel == channel }) else {
                if channelMissingSince == nil { channelMissingSince = now }
                if let missing = channelMissingSince, now.timeIntervalSince(missing) >= channelMissingGrace {
                    resetTrackingState()
                    seedBaselines(from: candidates)
                }
                return
            }
            channelMissingSince = nil
            advanceActive(sample: sample, now: now)
            return
        }
        channelMissingSince = nil
        guard !candidates.isEmpty else { return }

        // Release a stale channel/direction lock if it stays idle in lockout so a single
        // false-positive setup rep cannot permanently block the real exercise axis.
        if let locked = lockedChannel, let completedAt = lastCompletedAt {
            let idleLimit = lockConfirmedReps >= 2 ? confirmedLockIdleTimeout : unconfirmedLockIdleTimeout
            if now.timeIntervalSince(completedAt) >= idleLimit {
                lockedChannel = nil
                lockedDirection = nil
                lockConfirmedReps = 0
                lastCompletedAt = nil
                if let sample = candidates.first(where: { $0.channel == locked }) {
                    baselines[locked] = sample.value
                }
            }
        }

        // Don't start a second cycle on another joint during the same return.
        // A missing channel still allows another visible joint to take over.
        let hasLock = candidates.contains { $0.channel == lockedChannel && $0.fixedDirection == nil }
        var chosen: (sample: MetricSample, base: Double, strength: Double)?
        for sample in candidates where !hasLock || sample.channel == lockedChannel {
            guard let base = baselines[sample.channel] else {
                baselines[sample.channel] = sample.value
                continue
            }
            // An initial mid-press is not a full cycle. Anchor at the first
            // flexed rack (<= ~104°) or extended lockout (>= ~130°), allowing either starting position.
            if movement == .press, sample.channel == .elbowAngle, lockedChannel == nil,
               base > 0.58, base < 0.72 {
                baselines[sample.channel] = sample.value
                continue
            }
            // A raised free leg can stay flexed through a single-leg squat.
            if movement == .squat, sample.channel == .kneeAngle, base < 0.70,
               candidates.contains(where: { $0.channel == .hipY }) {
                baselines[sample.channel] = max(base, sample.value)
                continue
            }
            let delta = sample.value - base
            var expectedDir = sample.fixedDirection ?? (sample.channel == lockedChannel ? lockedDirection : nil)
            if movement == .press, sample.channel == .elbowAngle, expectedDir == nil {
                expectedDir = base <= 0.58 ? 1 : -1
            }
            if let dir = expectedDir {
                if delta * dir < 0 {
                    // Continuing back toward lockout extends the baseline instead of starting a reverse rep.
                    baselines[sample.channel] = sample.value
                    continue
                }
                guard delta * dir >= sample.departThreshold else { continue }
            } else {
                guard abs(delta) >= sample.departThreshold else { continue }
            }
            let ratio = abs(delta) / sample.departThreshold
            let strength = ratio + (sample.channel == lockedChannel ? 0.5 : 0)
            if chosen == nil || strength > chosen!.strength {
                chosen = (sample, base, strength)
            }
        }

        if let win = chosen {
            activeChannel = win.sample.channel
            activeDirection = win.sample.value >= win.base ? 1 : -1
            startValue = win.base
            extremeValue = win.sample.value
            peakReturn = win.sample.value
            peakReturnReachedAt = nil
            cycleStartedAt = now
            sawDepth = true
            phase = .descending
        }
    }

    private mutating func advanceActive(sample: MetricSample, now: Date) {
        let v = sample.value
        let dir = activeDirection
        let excursion = (extremeValue - startValue) * dir
        let reversal = (v - extremeValue) * (-dir)

        if (v - peakReturn) * (-dir) > 0 {
            peakReturn = v
            peakReturnReachedAt = now
        }
        let bestReversal = (peakReturn - extremeValue) * (-dir)

        // Condition 1: returned at least `returnFraction` of excursion back toward start.
        if reversal >= sample.minReversal && reversal >= excursion * returnFraction {
            completeCycle(channel: sample.channel, direction: dir, landing: v, now: now)
            return
        }

        // Condition 2: after a walk-in offset, reversed clearly and then turned around into the next rep.
        let dropFromPeakReturn = (peakReturn - v) * (-dir)
        // A small bounce near the bottom is still part of this rep.
        if bestReversal >= max(sample.minReversal, excursion * 0.5),
           dropFromPeakReturn >= sample.turnaroundTolerance {
            if let start = cycleStartedAt, now.timeIntervalSince(start) >= minimumCycle {
                count += 1
                if lockedChannel == sample.channel && lockedDirection == dir {
                    lockConfirmedReps += 1
                } else {
                    lockedChannel = sample.channel
                    lockedDirection = dir
                    lockConfirmedReps = 1
                }
                lastCompletedAt = now
            }
            baselines = [sample.channel: peakReturn]
            startValue = peakReturn
            extremeValue = v
            peakReturn = v
            peakReturnReachedAt = nil
            cycleStartedAt = now
            sawDepth = true
            phase = .descending
            return
        }

        // Condition 3: returned clearly toward top and paused there (single rep after a walk-in shift).
        if phase == .ascending,
           reversal >= sample.minReversal,
           dropFromPeakReturn <= sample.turnaroundTolerance,
           let reachedAt = peakReturnReachedAt,
           now.timeIntervalSince(reachedAt) >= plateauFinishDelay {
            completeCycle(channel: sample.channel, direction: dir, landing: peakReturn, now: now)
            return
        }

        if (v - extremeValue) * dir > 0 {
            extremeValue = v
            peakReturn = v
            peakReturnReachedAt = nil
            phase = .descending
        } else if reversal >= sample.minReversal {
            if peakReturnReachedAt == nil { peakReturnReachedAt = now }
            phase = .ascending
        } else {
            phase = .descending
        }
    }

    private mutating func completeCycle(channel: MetricChannel, direction: Double, landing: Double, now: Date) {
        if let start = cycleStartedAt, now.timeIntervalSince(start) >= minimumCycle {
            count += 1
            if lockedChannel == channel && lockedDirection == direction {
                lockConfirmedReps += 1
            } else {
                lockedChannel = channel
                lockedDirection = direction
                lockConfirmedReps = 1
            }
            lastCompletedAt = now
        }
        activeChannel = nil
        activeDirection = 0
        startValue = 0
        extremeValue = 0
        peakReturn = 0
        peakReturnReachedAt = nil
        cycleStartedAt = nil
        sawDepth = false
        phase = .lockout
        baselines = [channel: landing]
    }

    private mutating func seedBaselines(from candidates: [MetricSample]) {
        for sample in candidates {
            baselines[sample.channel] = sample.value
        }
    }

    private func metricCandidates(for movement: CoachingMovement, frame: CoachingPoseFrame) -> [MetricSample] {
        let angleDepart = 22.0 / 180.0
        let angleMinReversal = 18.0 / 180.0
        let angleTurnaround = 10.0 / 180.0
        let posDepart = 0.06
        let posMinReversal = 0.045
        let posTurnaround = 0.025

        var samples: [MetricSample] = []
        switch movement {
        case .squat, .lunge:
            if let knee = bilateralKnee(frame) {
                samples.append(.init(
                    channel: .kneeAngle, value: knee / 180.0,
                    departThreshold: angleDepart, minReversal: angleMinReversal,
                    turnaroundTolerance: angleTurnaround, fixedDirection: -1))
            }
            if let hipY = meanY([.leftHip, .rightHip], in: frame) {
                samples.append(.init(
                    channel: .hipY, value: hipY,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: -1))
            }
        case .curl, .row:
            if let elbow = bilateralElbow(frame) {
                samples.append(.init(
                    channel: .elbowAngle, value: elbow / 180.0,
                    departThreshold: angleDepart, minReversal: angleMinReversal,
                    turnaroundTolerance: angleTurnaround, fixedDirection: -1))
            }
            if let relY = wristToElbowY(frame) {
                samples.append(.init(
                    channel: .wristToElbowY, value: relY,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: 1))
            }
        case .press:
            if let elbow = bilateralElbow(frame) {
                samples.append(.init(
                    channel: .elbowAngle, value: elbow / 180.0,
                    departThreshold: angleDepart, minReversal: angleMinReversal,
                    turnaroundTolerance: angleTurnaround, fixedDirection: nil))
            } else if let relY = wristToShoulderY(frame) {
                samples.append(.init(
                    channel: .wristToShoulderY, value: relY,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: nil))
            } else if let relElbow = wristToElbowY(frame) {
                samples.append(.init(
                    channel: .wristToElbowY, value: relElbow,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: nil))
            }
        case .hinge:
            if let hip = bilateralHip(frame) {
                samples.append(.init(
                    channel: .hipAngle, value: hip / 180.0,
                    departThreshold: angleDepart, minReversal: angleMinReversal,
                    turnaroundTolerance: angleTurnaround, fixedDirection: nil))
            }
            if let shoulderY = meanY([.leftShoulder, .rightShoulder], in: frame) {
                samples.append(.init(
                    channel: .shoulderY, value: shoulderY,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: nil))
            }
            if let hipY = meanY([.leftHip, .rightHip], in: frame) {
                samples.append(.init(
                    channel: .hipY, value: hipY,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: nil))
            }
        case .other:
            if let relY = wristToShoulderY(frame) {
                samples.append(.init(
                    channel: .wristToShoulderY, value: relY,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: nil))
            }
            if let spread = wristSpreadX(frame) {
                samples.append(.init(
                    channel: .wristSpreadX, value: spread,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: nil))
            }
            if let shoulderY = meanY([.leftShoulder, .rightShoulder], in: frame) {
                samples.append(.init(
                    channel: .shoulderY, value: shoulderY,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: nil))
            }
            if let hipY = meanY([.leftHip, .rightHip], in: frame) {
                samples.append(.init(
                    channel: .hipY, value: hipY,
                    departThreshold: posDepart, minReversal: posMinReversal,
                    turnaroundTolerance: posTurnaround, fixedDirection: nil))
            }
        }
        return samples
    }

    private func meanY(_ joints: [CoachingJoint], in frame: CoachingPoseFrame) -> Double? {
        let ys = joints.compactMap { joint -> Double? in
            guard let point = frame.joints[joint], readable(point) else { return nil }
            return point.y
        }
        guard !ys.isEmpty else { return nil }
        return ys.reduce(0, +) / Double(ys.count)
    }

    private func wristToElbowY(_ frame: CoachingPoseFrame) -> Double? {
        let values = [BodySide.left, .right].compactMap { side -> Double? in
            guard let elbow = frame.joints[side.elbow], readable(elbow),
                  let wrist = frame.joints[side.wrist], readable(wrist) else { return nil }
            return wrist.y - elbow.y
        }
        return values.max()
    }

    private func wristToShoulderY(_ frame: CoachingPoseFrame) -> Double? {
        let values = [BodySide.left, .right].compactMap { side -> Double? in
            guard let shoulder = frame.joints[side.shoulder], readable(shoulder),
                  let wrist = frame.joints[side.wrist], readable(wrist) else { return nil }
            return wrist.y - shoulder.y
        }
        return values.max()
    }

    private func wristSpreadX(_ frame: CoachingPoseFrame) -> Double? {
        guard let left = frame.joints[.leftWrist], readable(left),
              let right = frame.joints[.rightWrist], readable(right) else { return nil }
        return abs(left.x - right.x)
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
        guard let hip = frame.joints[side.hip], readable(hip),
              let knee = frame.joints[side.knee], readable(knee) else { return nil }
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

/// Only completed, consecutive cycles can trigger a correction. Keep cooldown across gaps.
struct CoachingPace: Sendable {
    private var previous: TimeInterval?
    private var streak = 0
    private var lastCue: TimeInterval?
    private(set) var cueAt: TimeInterval?
    private(set) var spoken = false

    static func target(tempo: Tempo?, movement: CoachingMovement, prescribed: Double? = nil) -> Double? {
        guard movement != .other, tempo != .explosive, tempo != .isometric else { return nil }
        if let prescribed, (0.65...10).contains(prescribed) { return prescribed }
        switch tempo {
        case .strength, .hypertrophy: return 2.5
        default: return nil
        }
    }

    mutating func breakSequence() {
        previous = nil
        streak = 0
        cueAt = nil
    }

    mutating func observe(previousCount: Int, count: Int, at time: TimeInterval, target: Double?) {
        guard let target, count == previousCount + 1 else { breakSequence(); return }
        defer { previous = time }
        guard let previous else { return }
        let interval = time - previous
        guard interval >= 0.65, interval < target * 0.7 else { breakSequence(); return }
        streak += 1
        if streak >= 3, time - (lastCue ?? -.infinity) >= 25 {
            lastCue = time
            cueAt = time
            spoken = false
            streak = 0
        }
    }

    mutating func takeSpeech(at time: TimeInterval) -> Bool {
        guard !spoken, let cueAt, (0.6...2.5).contains(time - cueAt) else { return false }
        spoken = true
        return true
    }
}

/// Completes a set after the lifter stops, even when the target has already been reached.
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


// MARK: - Pull-up counting V2

/// Independent feature switch. Off by default; the legacy counter stays untouched when off.
enum PullUpCountingV2Switch {
    static let defaultsKey = "cameraPullUpCountingV2Enabled"
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }
}

/// Opt-in local pose trace. The trace keeps only de-identified joint numbers and timestamps.
enum CoachingDebugTraceSwitch {
    static let defaultsKey = "cameraCoachingDebugTraceEnabled"
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }
}

/// Stable exercise definition. It is selected by exercise ID and variant, never by display name.
struct CoachingExerciseDefinition: Equatable, Sendable {
    enum Family: String, Equatable, Sendable { case pullUp = "pull_up" }
    enum Support: String, Equatable, Sendable { case fixedOverheadBar = "fixed_overhead_bar" }
    enum MainMotion: String, Equatable, Sendable { case shoulderAndHipTowardWrist = "shoulder_and_hip_toward_wrist" }
    enum StartEnd: String, Equatable, Sendable { case extendedHang = "extended_hang" }
    enum CountMoment: String, Equatable, Sendable { case bottomReturnConfirmed = "bottom_return_confirmed" }

    var exerciseID: String
    var variantID: String
    var family: Family
    var supported: Bool
    var support: Support
    var primaryMotion: MainMotion
    var corroborators: [String]
    var counterexamples: [String]
    var startState: StartEnd
    var endState: StartEnd
    var countMoment: CountMoment
    var allowedViews: [String]
    var unjudgeable: [String]
}

enum CoachingExerciseDefinitionCatalog {
    static let pullUpNormal = CoachingExerciseDefinition(
        exerciseID: "pull_up",
        variantID: "standard_fixed_bar",
        family: .pullUp,
        supported: true,
        support: .fixedOverheadBar,
        primaryMotion: .shoulderAndHipTowardWrist,
        corroborators: [
            "wrist stays near the fixed bar anchor",
            "elbow flexion increases from the extended start",
            "both visible high-quality sides move in phase"
        ],
        counterexamples: [
            "hanging knee raise or leg swing",
            "scapular shrug without shoulder and hip rise",
            "pull-down toward the body while the torso stays still",
            "assisted, kipping, archer, one-arm, weighted or towel variants"
        ],
        startState: .extendedHang,
        endState: .extendedHang,
        countMoment: .bottomReturnConfirmed,
        allowedViews: ["front", "rear", "oblique_front", "oblique_rear", "side"],
        unjudgeable: [
            "wrist anchor not visible or not fixed",
            "too little vertical torso projection (extreme low/high camera)",
            "moving camera without reliable compensation",
            "person switch or multiple competing people",
            "elbow and upper arm both unreadable from the start"
        ])

    static func isPullUpFamily(_ exerciseID: String) -> Bool {
        exerciseID == "pull_up" || exerciseID.hasPrefix("pull_up_")
    }

    static func definition(exerciseID: String) -> CoachingExerciseDefinition? {
        if exerciseID == "pull_up" { return pullUpNormal }
        guard isPullUpFamily(exerciseID) else { return nil }
        var definition = pullUpNormal
        definition.exerciseID = exerciseID
        definition.variantID = String(exerciseID.dropFirst("pull_up".count).trimmingCharacters(in: CharacterSet(charactersIn: "_")))
        definition.supported = false
        return definition
    }
}

enum CoachingExerciseRoute: Equatable, Sendable {
    case legacy(CoachingMovement, knownID: Bool)
    case pullUpV2(CoachingExerciseDefinition)
    case unsupportedVariant(CoachingExerciseDefinition)

    static func resolve(exerciseID: String, movement: CoachingMovement, v2Enabled: Bool) -> CoachingExerciseRoute {
        guard v2Enabled else { return .legacy(movement, knownID: true) }
        if let definition = CoachingExerciseDefinitionCatalog.definition(exerciseID: exerciseID) {
            return definition.supported ? .pullUpV2(definition) : .unsupportedVariant(definition)
        }
        return .legacy(movement, knownID: false)
    }

    var label: String {
        switch self {
        case .legacy(_, let knownID): return knownID ? "legacy" : "legacy-unknown-id"
        case .pullUpV2: return "pullup-v2"
        case .unsupportedVariant: return "unsupported-pullup-variant"
        }
    }
}

enum PullUpState: String, Equatable, Sendable {
    case seek, ready, up, top, down
}

enum PullUpRejectReason: String, Equatable, Sendable {
    case duplicateFrame = "duplicate_frame"
    case timeWentBackward = "time_went_backward"
    case personLost = "person_lost"
    case multiplePeople = "multiple_people"
    case cameraMoved = "camera_moved"
    case lowSampleRate = "low_sample_rate"
    case gapExceeded = "gap_exceeded"
    case rawJump = "raw_jump"
    case boneLengthJump = "bone_length_jump"
    case requiredJointMissing = "required_joint_missing"
    case elbowInvisibleAtStart = "elbow_invisible_at_start"
    case elbowUnavailable = "elbow_unavailable"
    case gravityProjectionShort = "gravity_projection_short"
    case wristNotFixed = "wrist_not_fixed"
    case frozenTooLong = "frozen_too_long"
    case unstableBaseline = "unstable_baseline"
    case incompleteReturn = "incomplete_return"
    case topNotReached = "top_not_reached"
    case inconsistentSides = "inconsistent_sides"
    case timeout
    case unsupportedVariant = "unsupported_variant"
    case unknownExercise = "unknown_exercise"
    case halfRep = "half_rep"
    case personChanged = "person_changed"
}

/// Versioned development defaults. All thresholds are in seconds, degrees and torso lengths.
struct PullUpCountingConfig: Equatable, Sendable {
    static let version = "pullup-v2.0.0"

    var minimumConfidence = 0.35
    var edgeMargin = 0.02
    var lowPassTau = 0.06
    var maxGap = 0.25
    var minSampleRate = 12.0
    var sampleRateWindow = 1.0
    var sampleRateMinSpan = 0.5
    var sampleRateMinSamples = 5

    var readyHold = 0.35
    var readyMinDS = 0.55
    var readyMinElbow = 145.0
    var readyMinStraightness = 0.92
    var readyMaxJitter = 0.08
    var readyMaxTorsoRange = 0.08
    var readyWindowSlack = 0.03
    var readyMaxBuffer = 0.8
    var minSegment = 0.12
    var fallbackMinSegment = 0.10
    var minVerticalTorsoProjection = 0.45

    var startFloor = 0.12
    var startSigmaFactor = 4.0
    var topFloor = 0.42
    var returnThreshold = 0.08
    var maxStartThreshold = 0.20
    var maxBNoise = 0.16
    var noiseSamples = 36
    var noiseBlend = 0.15

    var wristLimit = 0.15
    var wristHardLimit = 0.30
    var wristStableLimit = 0.10
    var freezeLimit = 0.15

    var upHold = 0.08
    var upG = 0.08
    var upBMin = 0.04
    var upHMin = 0.03
    var upSlopeWindow = 0.20
    var trendWindow = 0.25
    var trendMinSpan = 0.08
    var trendDeadzone = 0.02

    var topG = 0.32
    var topB = 0.25
    var topH = 0.22
    var topMaxGH = 0.30
    var topElbowDelta = 35.0
    var topFallbackDelta = 30.0
    var topSupportFraction = 0.85

    var downDropFloor = 0.10
    var downShoulderDrop = 0.02
    var returnB = 0.15
    var returnGH = 0.16
    var returnElbowDelta = 20.0
    var returnNearBottom = 0.06
    var returnWristWindow = 0.25
    var returnWristLimit = 0.10

    var minCycle = 0.55
    var attemptTimeout = 12.0

    var jumpWrist = 0.35
    var jumpTorso = 0.25
    var jumpOther = 0.35
    var boneLengthJump = 0.50

    var highQualityConfidence = 0.55
    var sideConsistencyG = 0.35
    var sideConsistencyMinG = 0.04
    var sideConsistencyMinA = 0.06
    var sideTopFraction = 0.70
}

struct PullUpFeatures: Equatable, Sendable {
    var a: Double = 0
    var b: Double = 0
    var g: Double = 0
    var h: Double = 0
    var w: Double = 0
    var c: Double? = nil
    var elbowAngle: Double? = nil
    var fallbackDelta: Double? = nil
    var straightness: Double? = nil
    var scale: Double = 0
    var side: String = ""
}

struct PullUpRepEvent: Equatable, Sendable {
    var sessionID: String
    var setID: String
    var attemptID: String
    var repID: String
    var count: Int
    var upTime: TimeInterval
    var topTime: TimeInterval?
    var commitTime: TimeInterval
    var side: String

    var uniqueKey: String { "\(sessionID)|\(setID)|\(attemptID)" }
}

struct CoachingTraceJoint: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var valid: Bool
    var confidence: Double
}

/// One de-identified trace line. Frame, rep, and speech timeline entries share this shape.
struct CoachingTraceRecord: Codable, Equatable, Sendable {
    var kind: String?
    var profile: String?
    var setID: String?
    var exerciseID: String?
    var trackID: String?
    var frameSeq: Int?
    var framePTS: Double?
    var monotonicTime: Double?
    var camera: String?
    var side: String?
    var imageWidth: Double?
    var imageHeight: Double?
    var joints: [String: CoachingTraceJoint]?
    var scale: Double?
    var features: [String: Double]?
    var stateBefore: String?
    var stateAfter: String?
    var rejectReason: String?
    var repID: String?
    var attemptID: String?
    var countCommitTime: Double?
    var queuedAt: Double?
    var speechStartAt: Double?
    var speechCancelledReason: String?
    var phrase: String?
    var count: Int?
    var ready: Bool?
    var route: String?
    var setKey: String?

    init() {}
}

struct PullUpStepResult: Equatable, Sendable {
    var count: Int
    var stateBefore: PullUpState
    var stateAfter: PullUpState
    var features: PullUpFeatures?
    var rejectReason: PullUpRejectReason?
    var repEvent: PullUpRepEvent?
    var readyEvent: Bool
    var trace: CoachingTraceRecord?
}

/// Serial de-duplication keyed by (sessionID, setID, attemptID).
struct CoachingRepCommitLedger: Equatable, Sendable {
    private var accepted: Set<String> = []

    mutating func reset() { accepted.removeAll() }

    mutating func commit(_ event: PullUpRepEvent) -> Bool {
        accepted.insert(event.uniqueKey).inserted
    }

    func contains(_ event: PullUpRepEvent) -> Bool {
        accepted.contains(event.uniqueKey)
    }
}

enum CoachingSpeechGateReason: String, Codable, Equatable, Sendable {
    case duplicateRep = "duplicate_rep"
    case staleSet = "stale_set"
    case expired
    case superseded
    case muted
    case notCounted = "not_counted"
}

struct CoachingSpeechItem: Equatable, Sendable {
    var sessionID: String
    var setID: String
    var attemptID: String
    var repID: String
    var count: Int
    var phrase: String
    var queuedAt: TimeInterval
    var startedAt: TimeInterval? = nil
    var cancelledReason: CoachingSpeechGateReason? = nil
}

/// Filters old-set, duplicate and expired number speech. It models queue and software start only;
/// real speaker latency still has to be measured outside the phone.
struct CoachingNumberSpeechGate: Equatable, Sendable {
    var maxQueueDelay: TimeInterval = 1.5
    private var activeSetID: String?
    private var pending: CoachingSpeechItem?
    private var active: CoachingSpeechItem?
    private var spokenKeys: Set<String> = []

    mutating func setActiveSet(sessionID: String, setID: String) -> [CoachingSpeechItem] {
        let next = "\(sessionID)|\(setID)"
        guard activeSetID != next else { return [] }
        var events = cancelPending(.staleSet)
        events += cancelActive(.staleSet)
        activeSetID = next
        spokenKeys.removeAll()
        return events
    }

    mutating func offer(
        sessionID: String, setID: String, attemptID: String, repID: String,
        count: Int, phrase: String, now: TimeInterval
    ) -> [CoachingSpeechItem] {
        var events = setActiveSet(sessionID: sessionID, setID: setID)
        let key = "\(sessionID)|\(setID)|\(attemptID)"
        if spokenKeys.contains(key) || pending?.attemptID == attemptID && pending?.setID == setID
            || active?.attemptID == attemptID && active?.setID == setID {
            events.append(CoachingSpeechItem(
                sessionID: sessionID, setID: setID, attemptID: attemptID, repID: repID,
                count: count, phrase: phrase, queuedAt: now, startedAt: nil, cancelledReason: .duplicateRep))
            return events
        }
        if var old = pending {
            pending = nil
            old.cancelledReason = .superseded
            events.append(old)
        }
        let item = CoachingSpeechItem(
            sessionID: sessionID, setID: setID, attemptID: attemptID, repID: repID,
            count: count, phrase: phrase, queuedAt: now, startedAt: nil, cancelledReason: nil)
        pending = item
        events.append(item)
        return events
    }

    mutating func takeReady(now: TimeInterval) -> (item: CoachingSpeechItem?, events: [CoachingSpeechItem]) {
        guard var item = pending else { return (nil, []) }
        pending = nil
        guard now - item.queuedAt <= maxQueueDelay else {
            item.cancelledReason = .expired
            return (nil, [item])
        }
        var events: [CoachingSpeechItem] = []
        if let previous = active {
            active = nil
            var cancelled = previous
            cancelled.cancelledReason = .superseded
            events.append(cancelled)
        }
        item.startedAt = now
        active = item
        spokenKeys.insert("\(item.sessionID)|\(item.setID)|\(item.attemptID)")
        events.append(item)
        return (item, events)
    }

    mutating func consumeWithoutSpeech(reason: CoachingSpeechGateReason) -> [CoachingSpeechItem] {
        guard var item = pending else { return [] }
        pending = nil
        item.cancelledReason = reason
        return [item]
    }

    mutating func cancelPending(_ reason: CoachingSpeechGateReason) -> [CoachingSpeechItem] {
        guard var item = pending else { return [] }
        pending = nil
        item.cancelledReason = reason
        return [item]
    }

    mutating func cancelActive(_ reason: CoachingSpeechGateReason) -> [CoachingSpeechItem] {
        guard var item = active else { return [] }
        active = nil
        item.cancelledReason = reason
        return [item]
    }

    mutating func reset(reason: CoachingSpeechGateReason = .staleSet) -> [CoachingSpeechItem] {
        var events = cancelPending(reason)
        events += cancelActive(reason)
        activeSetID = nil
        spokenKeys.removeAll()
        return events
    }
}

/// Writes opt-in de-identified trace lines locally. Never contains images, names or video files.
final class CoachingTraceFile: @unchecked Sendable {
    static let shared = CoachingTraceFile()
    private let queue = DispatchQueue(label: "maso.camera-coaching.trace")
    private let encoder = JSONEncoder()

    var fileURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("masso-camera-trace.jsonl")
    }

    func append(_ record: CoachingTraceRecord) {
        guard CoachingDebugTraceSwitch.isEnabled() else { return }
        guard let data = try? encoder.encode(record), let line = String(data: data, encoding: .utf8) else { return }
        queue.async { [fileURL] in
            let lineData = Data((line + "\n").utf8)
            if FileManager.default.fileExists(atPath: fileURL.path),
               let handle = try? FileHandle(forWritingTo: fileURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: lineData)
                try? handle.close()
            } else {
                try? lineData.write(to: fileURL, options: .atomic)
            }
        }
    }
}

/// Pure, deterministic pull-up rep counter shared by live capture, offline replay and tests.
struct PullUpRepCounterV2: Sendable {
    var config = PullUpCountingConfig()
    private(set) var count = 0
    private(set) var state: PullUpState = .seek

    private enum ElbowMode: String, Sendable { case elbow, fallback }
    private enum PullUpSide: String, Sendable {
        case left, right
        var shoulder: CoachingJoint { self == .left ? .leftShoulder : .rightShoulder }
        var elbow: CoachingJoint { self == .left ? .leftElbow : .rightElbow }
        var wrist: CoachingJoint { self == .left ? .leftWrist : .rightWrist }
        var hip: CoachingJoint { self == .left ? .leftHip : .rightHip }
        var other: PullUpSide { self == .left ? .right : .left }
    }

    private struct SideSnapshot: Sendable {
        var side: PullUpSide
        var wrist: CGPoint
        var elbow: CGPoint?
        var shoulder: CGPoint
        var hip: CGPoint
        var L: Double
        var dS: Double
        var dH: Double
        var verticalProjection: Double
        var elbowAngle: Double?
        var straightness: Double?
        var upperTorsoAngle: Double?
        var meanConfidence: Double
        var elbowMode: ElbowMode?
    }

    private struct ReadyObservation: Sendable {
        var time: TimeInterval
        var snapshot: SideSnapshot
        var confidence: Double
    }

    private struct PullUpBaseline: Sendable {
        var side: PullUpSide
        var L: Double
        var dS0: Double
        var dH0: Double
        var W0: CGPoint
        var S0: CGPoint
        var H0: CGPoint
        var E0: CGPoint?
        var angle0: Double?
        var fallbackAngle0: Double?
        var elbowMode: ElbowMode
        var sigmaA: Double
        var sigmaB: Double
        var A: Double
        var P: Double
    }

    private struct TimedFeatures: Sendable {
        var time: TimeInterval
        var features: PullUpFeatures
    }

    private struct PreviousValid: Sendable {
        var state: PullUpState
        var item: TimedFeatures
    }

    private struct Attempt: Sendable {
        var attemptID: String
        var serial: Int
        var startTime: TimeInterval
        var topTime: TimeInterval?
        var peakA: Double
        var peakG: Double
        var peakH: Double
        var peakB: Double
        var peakAt: TimeInterval
        var downStartedAt: TimeInterval?
        var valleyA: Double
        var valleyAt: TimeInterval
        var reTopCount: Int = 0
    }

    private var lastSubmitTime: TimeInterval?
    private var lastValidTime: TimeInterval?
    private var lastRawByJoint: [CoachingJoint: (point: CGPoint, time: TimeInterval)] = [:]
    private var lastBoneLength: [String: (length: Double, time: TimeInterval)] = [:]
    private var filtered: [CoachingJoint: CGPoint] = [:]
    private var lastFilterTime: [CoachingJoint: TimeInterval] = [:]
    private var rawPixels: [CoachingJoint: CGPoint] = [:]
    private var rawConfidence: [CoachingJoint: Double] = [:]
    private var validMask: [CoachingJoint: Bool] = [:]
    private var currentUpVector = CGPoint(x: 0, y: 1)
    private var scaleEstimate: Double = 0
    private var torsoMid: (point: CGPoint, length: Double, time: TimeInterval)?
    private var validFrameTimes: [TimeInterval] = []

    private var readyTrackers: [PullUpSide: [ReadyObservation]] = [:]
    private var baseline: PullUpBaseline?
    private var secondaryBaseline: PullUpBaseline?
    private var noiseA: [Double] = []
    private var noiseB: [Double] = []
    private var featuresHistory: [TimedFeatures] = []
    private var previousValid: PreviousValid?
    private var upQualifyStart: TimeInterval?
    private var upQualifyCount = 0
    private var freezeStart: TimeInterval?
    private var frozenReason: PullUpRejectReason?
    private var attempt: Attempt?
    private var attemptSerial = 0
    private var lastRejectReason: PullUpRejectReason?

    mutating func reset() {
        count = 0
        state = .seek
        lastSubmitTime = nil
        lastRejectReason = nil
        resetTracking(clearIdentity: true)
        rawPixels.removeAll()
        rawConfidence.removeAll()
        validMask.removeAll()
    }

    /// Clears half rep, calibration and expired candidate state while keeping confirmed counts.
    mutating func cancelPendingRep() {
        state = .seek
        lastRejectReason = nil
        resetTracking(clearIdentity: true)
    }

    private mutating func resetTracking(clearIdentity: Bool) {
        lastValidTime = nil
        lastRawByJoint.removeAll()
        lastBoneLength.removeAll()
        filtered.removeAll()
        lastFilterTime.removeAll()
        currentUpVector = CGPoint(x: 0, y: 1)
        scaleEstimate = 0
        torsoMid = nil
        validFrameTimes.removeAll()
        readyTrackers.removeAll()
        baseline = nil
        secondaryBaseline = nil
        noiseA.removeAll()
        noiseB.removeAll()
        featuresHistory.removeAll()
        previousValid = nil
        upQualifyStart = nil
        upQualifyCount = 0
        freezeStart = nil
        frozenReason = nil
        attempt = nil
        if clearIdentity { }
    }

    private mutating func cancelToSeek(reason: PullUpRejectReason) {
        state = .seek
        lastRejectReason = reason
        resetTracking(clearIdentity: true)
        validFrameTimes.removeAll()
        lastValidTime = nil
    }

    mutating func observe(
        _ frame: CoachingPoseFrame,
        at time: TimeInterval,
        frameSeq: Int = 0,
        framePTS: TimeInterval? = nil,
        exerciseID: String = "pull_up",
        sessionID: String = "session",
        setID: String = "set",
        facing: CoachingCameraFacing = .front,
        cameraStable: Bool? = nil,
        up: CGPoint? = nil
    ) -> PullUpStepResult {
        let stateBefore = state
        let upVector = normalized(up ?? CGPoint(x: 0, y: 1)) ?? CGPoint(x: 0, y: 1)
        currentUpVector = upVector

        // Convert normalized Vision coordinates into the upright, uncropped pixel space first.
        let width = frame.imageSize?.width ?? 0
        let height = frame.imageSize?.height ?? 0
        let hasSize = width > 1 && height > 1
        rawPixels.removeAll(keepingCapacity: true)
        rawConfidence.removeAll(keepingCapacity: true)
        validMask.removeAll(keepingCapacity: true)
        for joint in CoachingJoint.allCases {
            guard let point = frame.joints[joint] else { validMask[joint] = false; continue }
            let pixels = CGPoint(
                x: point.x * (hasSize ? width : 1),
                y: point.y * (hasSize ? height : 1))
            rawPixels[joint] = pixels
            rawConfidence[joint] = point.confidence
            validMask[joint] = point.confidence >= config.minimumConfidence
                && point.x >= config.edgeMargin && point.x <= 1 - config.edgeMargin
                && point.y >= config.edgeMargin && point.y <= 1 - config.edgeMargin
        }

        func finish(
            reason: PullUpRejectReason?,
            features: PullUpFeatures? = nil,
            repEvent: PullUpRepEvent? = nil,
            ready: Bool = false
        ) -> PullUpStepResult {
            let record = makeTraceRecord(
                stateBefore: stateBefore, features: features, reason: reason, repEvent: repEvent,
                ready: ready, frame: frame, time: time, frameSeq: frameSeq, framePTS: framePTS,
                exerciseID: exerciseID, sessionID: sessionID, setID: setID, facing: facing)
            return PullUpStepResult(
                count: count, stateBefore: stateBefore, stateAfter: state,
                features: features, rejectReason: reason, repEvent: repEvent,
                readyEvent: ready, trace: record)
        }

        if let last = lastSubmitTime {
            if abs(time - last) <= 0.0000001 {
                return finish(reason: .duplicateFrame)
            }
            if time < last {
                cancelToSeek(reason: .timeWentBackward)
                lastSubmitTime = time
                return finish(reason: .timeWentBackward)
            }
        }
        lastSubmitTime = time

        guard frame.personCount == 1 else {
            cancelToSeek(reason: frame.personCount > 1 ? .multiplePeople : .personLost)
            return finish(reason: frame.personCount > 1 ? .multiplePeople : .personLost)
        }
        if cameraStable == false {
            cancelToSeek(reason: .cameraMoved)
            return finish(reason: .cameraMoved)
        }
        lastRejectReason = nil

        // Effective sample rate over a trailing one-second window. Low-rate streams do not count.
        validFrameTimes.append(time)
        if let first = validFrameTimes.first, time - first > config.sampleRateWindow {
            validFrameTimes.removeAll { $0 < time - config.sampleRateWindow }
        }
        if let first = validFrameTimes.first, validFrameTimes.count >= config.sampleRateMinSamples,
           time - first >= config.sampleRateMinSpan {
            let rate = Double(validFrameTimes.count - 1) / max(time - first, 0.0001)
            if rate < config.minSampleRate {
                if state != .seek || baseline != nil {
                    cancelToSeek(reason: .lowSampleRate)
                } else {
                    readyTrackers.removeAll()
                    lastRejectReason = .lowSampleRate
                }
                return finish(reason: .lowSampleRate, features: nil)
            }
        }

        // A gap longer than 250 ms invalidates the half rep and starts a new search.
        if let lastValid = lastValidTime, time - lastValid > config.maxGap {
            cancelToSeek(reason: .gapExceeded)
            lastValidTime = time
            return finish(reason: .gapExceeded)
        }

        // Raw jump and bone-length checks happen before the low-pass filter.
        var effectiveValid = validMask
        var rawJumpFound = false
        var boneJumpFound = false
        if scaleEstimate > 1 {
            for (joint, raw) in rawPixels where validMask[joint] == true {
                guard let previous = lastRawByJoint[joint], time - previous.time <= config.maxGap else { continue }
                let limitRatio: Double
                switch joint {
                case .leftWrist, .rightWrist, .leftElbow, .rightElbow: limitRatio = config.jumpWrist
                case .leftShoulder, .rightShoulder, .leftHip, .rightHip: limitRatio = config.jumpTorso
                default: limitRatio = config.jumpOther
                }
                if distance(raw, previous.point) / scaleEstimate > limitRatio {
                    effectiveValid[joint] = false
                    rawJumpFound = true
                }
            }
        }
        for side in [PullUpSide.left, .right] {
            guard effectiveValid[side.shoulder] == true, effectiveValid[side.elbow] == true,
                  effectiveValid[side.wrist] == true,
                  let shoulder = rawPixels[side.shoulder], let elbow = rawPixels[side.elbow],
                  let wrist = rawPixels[side.wrist] else { continue }
            let bones: [(String, Double)] = [
                ("\(side.rawValue)-upper", distance(shoulder, elbow)),
                ("\(side.rawValue)-forearm", distance(elbow, wrist))
            ]
            for (name, length) in bones {
                guard let previous = lastBoneLength[name], time - previous.time <= config.maxGap, previous.length > 1 else { continue }
                if abs(length - previous.length) / previous.length > config.boneLengthJump {
                    effectiveValid[side.elbow] = false
                    boneJumpFound = true
                }
            }
            if let previous = lastBoneLength["\(side.rawValue)-torso"], time - previous.time <= config.maxGap, previous.length > 1 {
                let current = distance(shoulder, rawPixels[side.hip] ?? shoulder)
                if abs(current - previous.length) / previous.length > config.boneLengthJump {
                    effectiveValid[side.shoulder] = false
                    effectiveValid[side.hip] = false
                    boneJumpFound = true
                }
            }
        }
        if !rawJumpFound && !boneJumpFound {
            // Update raw joint history only for valid joints, so one spike cannot poison the next frame.
            for (joint, raw) in rawPixels where effectiveValid[joint] == true {
                lastRawByJoint[joint] = (raw, time)
            }
            for side in [PullUpSide.left,.right] {
                if effectiveValid[side.shoulder] == true, effectiveValid[side.elbow] == true,
                   let s = rawPixels[side.shoulder], let e = rawPixels[side.elbow] {
                    lastBoneLength["\(side.rawValue)-upper"] = (distance(s, e), time)
                }
                if effectiveValid[side.elbow] == true, effectiveValid[side.wrist] == true,
                   let e = rawPixels[side.elbow], let w = rawPixels[side.wrist] {
                    lastBoneLength["\(side.rawValue)-forearm"] = (distance(e, w), time)
                }
                if effectiveValid[side.shoulder] == true, effectiveValid[side.hip] == true,
                   let s = rawPixels[side.shoulder], let h = rawPixels[side.hip] {
                    lastBoneLength["\(side.rawValue)-torso"] = (distance(s, h), time)
                }
            }
        }
        // Raw coordinate snapshot for the trace should show which joints survived quality checks.
        for joint in CoachingJoint.allCases where effectiveValid[joint] != true {
            validMask[joint] = false
        }

        // Causal low-pass filter, alpha = 1 - exp(-dt / 0.06); short missing points stay frozen.
        for (joint, raw) in rawPixels where effectiveValid[joint] == true {
            if let previous = filtered[joint], let lastAt = lastFilterTime[joint], time - lastAt <= config.maxGap {
                let dt = max(0, time - lastAt)
                let alpha = 1 - exp(-dt / config.lowPassTau)
                filtered[joint] = CGPoint(
                    x: previous.x + alpha * (raw.x - previous.x),
                    y: previous.y + alpha * (raw.y - previous.y))
            } else {
                filtered[joint] = raw
            }
            lastFilterTime[joint] = time
        }

        // Person switch / frame-level move: compare raw torso midpoints and torso length.
        if let rawLeftS = rawPixels[.leftShoulder], let rawRightS = rawPixels[.rightShoulder],
           let rawLeftH = rawPixels[.leftHip], let rawRightH = rawPixels[.rightHip],
           effectiveValid[.leftShoulder] == true, effectiveValid[.rightShoulder] == true,
           effectiveValid[.leftHip] == true, effectiveValid[.rightHip] == true {
            let shoulderMid = CGPoint(x: (rawLeftS.x + rawRightS.x) / 2, y: (rawLeftS.y + rawRightS.y) / 2)
            let hipMid = CGPoint(x: (rawLeftH.x + rawRightH.x) / 2, y: (rawLeftH.y + rawRightH.y) / 2)
            let mid = CGPoint(x: (shoulderMid.x + hipMid.x) / 2, y: (shoulderMid.y + hipMid.y) / 2)
            let length = distance(rawLeftS, rawLeftH) + distance(rawRightS, rawRightH)
            let torso = length / 2
            if torso > 1 {
                if scaleEstimate <= 1 { scaleEstimate = torso }
                if let previous = torsoMid, time - previous.time <= config.maxGap {
                    // Pull-up moves the body vertically; only a horizontal swap or large scale change is a person switch.
                    let shift = abs(Double(mid.x - previous.point.x)) / max(scaleEstimate, 1)
                    let lengthRatio = torso / max(previous.length, 1)
                    if shift > 0.30 || lengthRatio > 1.40 || lengthRatio < 0.70 {
                        cancelToSeek(reason: .personChanged)
                        return finish(reason: .personChanged)
                    }
                }
                torsoMid = (mid, torso, time)
            }
        }

        // Identity check: a frame where one side is readable is enough to keep seeking.
        let effectiveReason: PullUpRejectReason? = rawJumpFound ? .rawJump : (boneJumpFound ? .boneLengthJump : nil)
        if let effectiveReason {
            return handleFreezeOrCancel(reason: effectiveReason, time: time, stateBefore: stateBefore,
                                        frame: frame, frameSeq: frameSeq, framePTS: framePTS,
                                        exerciseID: exerciseID, sessionID: sessionID, setID: setID,
                                        facing: facing, upVector: upVector)
        }
        lastValidTime = time

        // Build side snapshots from filtered points.
        let snapshots = sideSnapshots(effectiveValid: effectiveValid, upVector: upVector)
        let lockedSide = baseline?.side
        let primarySnapshot = lockedSide.flatMap { snapshots[$0] }
        let secondarySnapshot = secondaryBaseline.flatMap { snapshots[$0.side] }

        // Extreme camera angle / insufficient vertical projection stops judging.
        if let primarySnapshot, primarySnapshot.verticalProjection < config.minVerticalTorsoProjection {
            cancelToSeek(reason: .gravityProjectionShort)
            return finish(reason: .gravityProjectionShort)
        }

        if baseline == nil {
            // SEEK: look for a stable extended hang on one side for ~0.35 s.
            let result = updateReadyTrackers(snapshots: snapshots, time: time, stateBefore: stateBefore,
                                             frame: frame, frameSeq: frameSeq, framePTS: framePTS,
                                             exerciseID: exerciseID, sessionID: sessionID, setID: setID,
                                             facing: facing, upVector: upVector)
            if let result { return result }
            return finish(reason: lastRejectReason)
        }

        guard var activeBaseline = baseline else { return finish(reason: nil) }
        var currentFeatures: PullUpFeatures? = nil
        var featureReason: PullUpRejectReason? = nil

        if let snapshot = primarySnapshot {
            if snapshot.verticalProjection < config.minVerticalTorsoProjection {
                cancelToSeek(reason: .gravityProjectionShort)
                return finish(reason: .gravityProjectionShort)
            }
            if let f = computeFeatures(snapshot: snapshot, baseline: activeBaseline) {
                if f.w > config.wristHardLimit {
                    cancelToSeek(reason: .wristNotFixed)
                    return finish(reason: .wristNotFixed, features: f)
                }
                if snapshot.elbowMode != activeBaseline.elbowMode {
                    featureReason = .elbowUnavailable
                } else if f.w > config.wristLimit {
                    featureReason = .wristNotFixed
                } else {
                    currentFeatures = f
                }
            } else {
                featureReason = activeBaseline.elbowMode == .elbow ? .elbowUnavailable : .elbowUnavailable
            }
        } else {
            featureReason = primarySnapshot == nil ? .requiredJointMissing : .elbowUnavailable
        }

        if let reason = featureReason {
            return handleFreezeOrCancel(reason: reason, time: time, stateBefore: stateBefore,
                                        frame: frame, frameSeq: frameSeq, framePTS: framePTS,
                                        exerciseID: exerciseID, sessionID: sessionID, setID: setID,
                                        facing: facing, upVector: upVector)
        }
        guard let features = currentFeatures else { return finish(reason: .requiredJointMissing) }
        freezeStart = nil
        frozenReason = nil
        lastRejectReason = nil

        let timed = TimedFeatures(time: time, features: features)
        featuresHistory.append(timed)
        let cutoff = time - config.trendWindow - 0.10
        featuresHistory.removeAll { $0.time < cutoff }
        let previousSnapshot = previousValid

        // Update the attempt's own peak and time.
        if var activeAttempt = attempt {
            if features.a > activeAttempt.peakA {
                activeAttempt.peakA = features.a
                activeAttempt.peakAt = time
            }
            activeAttempt.peakG = max(activeAttempt.peakG, features.g)
            activeAttempt.peakH = max(activeAttempt.peakH, features.h)
            activeAttempt.peakB = max(activeAttempt.peakB, features.b)
            if state == .down, features.a < activeAttempt.valleyA {
                activeAttempt.valleyA = features.a
                activeAttempt.valleyAt = time
            }
            attempt = activeAttempt
        }

        var reason: PullUpRejectReason? = nil
        var repEvent: PullUpRepEvent? = nil
        let readyEvent = false

        if let activeAttempt = attempt, (state == .up || state == .top || state == .down),
           time - activeAttempt.startTime > config.attemptTimeout {
            cancelToSeek(reason: .timeout)
            return finish(reason: .timeout, features: features)
        }
        let secondaryFeatures: PullUpFeatures? = {
            guard let secondary = secondaryBaseline, let secSnap = secondarySnapshot else { return nil }
            return computeFeatures(snapshot: secSnap, baseline: secondary)
        }()

        switch state {
        case .seek:
            break
        case .ready:
            // Noise updates only at a confirmed still bottom; baseline geometry stays frozen.
            if isStillBottom(features, baseline: activeBaseline) {
                updateNoise(a: features.a, b: features.b)
                if let updated = updateThresholds() {
                    activeBaseline.sigmaA = updated.sigmaA
                    activeBaseline.sigmaB = updated.sigmaB
                    activeBaseline.A = updated.A
                    activeBaseline.P = updated.P
                    baseline = activeBaseline
                } else {
                    cancelToSeek(reason: .unstableBaseline)
                    return finish(reason: .unstableBaseline, features: features)
                }
            }
            if upStartCondition(features: features, baseline: activeBaseline, history: featuresHistory, now: time) {
                if let start = upQualifyStart {
                    if time - start >= config.upHold - 0.0001 && upQualifyCount >= 1 {
                        // Check high-quality bilateral phase agreement before opening an attempt.
                        if let secondary = secondaryBaseline, let secondarySnap = secondarySnapshot,
                           secondarySnap.meanConfidence >= config.highQualityConfidence,
                           let sf = computeFeatures(snapshot: secondarySnap, baseline: secondary) {
                            let samePhase = sf.g >= config.sideConsistencyMinG && sf.a >= config.sideConsistencyMinA
                                && abs(sf.g - features.g) <= config.sideConsistencyG
                            if !samePhase {
                                cancelToSeek(reason: .inconsistentSides)
                                return finish(reason: .inconsistentSides, features: features)
                            }
                        }
                        attemptSerial += 1
                        let activeAttempt = Attempt(
                            attemptID: "\(sessionID)|\(setID)|a\(attemptSerial)",
                            serial: attemptSerial, startTime: time,
                            topTime: nil,
                            peakA: features.a, peakG: features.g, peakH: features.h, peakB: features.b,
                            peakAt: time, downStartedAt: nil,
                            valleyA: features.a, valleyAt: time)
                        attempt = activeAttempt
                        state = .up
                        upQualifyStart = nil
                        upQualifyCount = 0
                    } else {
                        upQualifyCount += 1
                    }
                } else {
                    upQualifyStart = time
                    upQualifyCount = 1
                }
            } else {
                upQualifyStart = nil
                upQualifyCount = 0
            }
        case .up:
            if topSupported(current: timed, previous: previousSnapshot, state: state,
                            baseline: activeBaseline, secondary: secondaryBaseline,
                            secondarySnapshot: secondarySnapshot, secondaryFeatures: secondaryFeatures) {
                state = .top
                if var updated = attempt {
                    updated.topTime = time
                    attempt = updated
                }
            } else if returnWithoutTop(features: features, baseline: activeBaseline, time: time,
                                       attempt: attempt, history: featuresHistory) {
                state = .ready
                attempt = nil
                reason = .topNotReached
                lastRejectReason = reason
                featuresHistory.removeAll()
                upQualifyStart = nil
                upQualifyCount = 0
            }
        case .top:
            if let activeAttempt = attempt,
               downCondition(features: features, baseline: activeBaseline, attempt: activeAttempt,
                             history: featuresHistory, now: time) {
                state = .down
                if var updated = attempt {
                    updated.downStartedAt = time
                    updated.valleyA = features.a
                    updated.valleyAt = time
                    attempt = updated
                }
            }
        case .down:
            if let activeAttempt = attempt {
                let rePullDrop = max(config.downDropFloor, 3 * activeBaseline.sigmaA)
                let recentForSlope = featuresHistory.filter { $0.time >= time - config.trendWindow && $0.time <= time }
                let slopeA = robustSlope(recentForSlope.map { ($0.time, $0.features.a) })
                let rePulled = features.a >= activeAttempt.valleyA + rePullDrop && (slopeA ?? 0) > 0
                if rePulled && topSupported(current: timed, previous: previousSnapshot, state: state,
                                baseline: activeBaseline, secondary: secondaryBaseline,
                                secondarySnapshot: secondarySnapshot, secondaryFeatures: secondaryFeatures) {
                    state = .top
                    if var updated = attempt {
                        updated.topTime = time
                        updated.reTopCount += 1
                        attempt = updated
                    }
                } else if returnSupported(
                    current: timed, previous: previousSnapshot, stateBefore: state,
                    baseline: activeBaseline, attempt: activeAttempt, history: featuresHistory) {
                    count += 1
                    let event = PullUpRepEvent(
                        sessionID: sessionID, setID: setID,
                        attemptID: activeAttempt.attemptID,
                        repID: "\(sessionID)|\(setID)|a\(activeAttempt.serial)|r\(count)",
                        count: count, upTime: activeAttempt.startTime,
                        topTime: activeAttempt.topTime, commitTime: time,
                        side: activeBaseline.side.rawValue)
                    repEvent = event
                    state = .ready
                    attempt = nil
                    featuresHistory.removeAll()
                    upQualifyStart = nil
                    upQualifyCount = 0
                }
            }
        }

        if state == .ready || state == .up || state == .top || state == .down {
            // Keep the current valid observation for adjacent-frame support on the next frame.
            previousValid = PreviousValid(state: state, item: timed)
            if state == .ready { previousValid = PreviousValid(state: .ready, item: timed) }
        }
        lastRejectReason = reason
        return finish(reason: reason, features: features, repEvent: repEvent, ready: readyEvent)
    }

    // MARK: - Freeze / cancel

    private mutating func handleFreezeOrCancel(
        reason: PullUpRejectReason, time: TimeInterval, stateBefore: PullUpState,
        frame: CoachingPoseFrame, frameSeq: Int, framePTS: TimeInterval?,
        exerciseID: String, sessionID: String, setID: String,
        facing: CoachingCameraFacing, upVector: CGPoint
    ) -> PullUpStepResult {
        previousValid = nil
        featuresHistory.removeAll()
        upQualifyStart = nil
        upQualifyCount = 0
        readyTrackers.removeAll()
        if let start = freezeStart, time - start > config.freezeLimit {
            cancelToSeek(reason: reason)
            let record = makeTraceRecord(
                stateBefore: stateBefore, features: nil, reason: reason, repEvent: nil, ready: false,
                frame: frame, time: time, frameSeq: frameSeq, framePTS: framePTS,
                exerciseID: exerciseID, sessionID: sessionID, setID: setID, facing: facing)
            return PullUpStepResult(
                count: count, stateBefore: stateBefore, stateAfter: state,
                features: nil, rejectReason: reason, repEvent: nil, readyEvent: false, trace: record)
        }
        if freezeStart == nil { freezeStart = time }
        frozenReason = reason
        let record = makeTraceRecord(
            stateBefore: stateBefore, features: nil, reason: reason, repEvent: nil, ready: false,
            frame: frame, time: time, frameSeq: frameSeq, framePTS: framePTS,
            exerciseID: exerciseID, sessionID: sessionID, setID: setID, facing: facing)
        return PullUpStepResult(
            count: count, stateBefore: stateBefore, stateAfter: state,
            features: nil, rejectReason: reason, repEvent: nil, readyEvent: false, trace: record)
    }

    // MARK: - Side geometry

    private func sideSnapshots(effectiveValid: [CoachingJoint: Bool], upVector: CGPoint) -> [PullUpSide: SideSnapshot] {
        var snapshots: [PullUpSide: SideSnapshot] = [:]
        for side in [PullUpSide.left, .right] {
            guard effectiveValid[side.wrist] == true,
                  effectiveValid[side.shoulder] == true,
                  effectiveValid[side.hip] == true,
                  let wrist = filtered[side.wrist],
                  let shoulder = filtered[side.shoulder],
                  let hip = filtered[side.hip] else { continue }
            let torso = distance(shoulder, hip)
            guard torso > 1 else { continue }
            let vertical = abs(dot(subtract(hip, shoulder), upVector)) / torso
            let dS = dot(subtract(wrist, shoulder), upVector) / torso
            let dH = dot(subtract(wrist, hip), upVector) / torso
            let elbow: CGPoint? = effectiveValid[side.elbow] == true ? filtered[side.elbow] : nil

            var elbowAngle: Double? = nil
            var straightness: Double? = nil
            var upperTorsoAngle: Double? = nil
            if let elbow {
                let upper = distance(shoulder, elbow)
                let fore = distance(elbow, wrist)
                if upper >= config.minSegment * torso && fore >= config.minSegment * torso {
                    elbowAngle = angleAt(elbow, a: shoulder, b: wrist)
                }
                if upper >= config.fallbackMinSegment * torso && fore >= config.fallbackMinSegment * torso {
                    let direct = distance(wrist, shoulder)
                    straightness = direct / max(upper + fore, 0.0001)
                }
                if upper >= config.fallbackMinSegment * torso {
                    upperTorsoAngle = angleAt(shoulder, a: elbow, b: hip)
                }
            }
            var mode: ElbowMode? = nil
            if elbowAngle != nil { mode = .elbow }
            else if straightness != nil && upperTorsoAngle != nil { mode = .fallback }
            let confidences = [side.wrist, side.shoulder, side.hip, side.elbow].compactMap { joint -> Double? in
                rawConfidence[joint]
            }
            let meanConfidence = confidences.isEmpty ? 0 : confidences.reduce(0, +) / Double(confidences.count)
            snapshots[side] = SideSnapshot(
                side: side, wrist: wrist, elbow: elbow, shoulder: shoulder, hip: hip,
                L: torso, dS: dS, dH: dH, verticalProjection: vertical,
                elbowAngle: elbowAngle, straightness: straightness, upperTorsoAngle: upperTorsoAngle,
                meanConfidence: meanConfidence, elbowMode: mode)
        }
        return snapshots
    }

    private func computeFeatures(snapshot: SideSnapshot, baseline: PullUpBaseline) -> PullUpFeatures? {
        guard snapshot.L > 1 else { return nil }
        let L = baseline.L
        let up = currentUpVector
        let dS = dot(subtract(snapshot.wrist, snapshot.shoulder), up) / L
        let dH = dot(subtract(snapshot.wrist, snapshot.hip), up) / L
        let a = baseline.dS0 - dS
        let b = baseline.dH0 - dH
        let g = dot(subtract(snapshot.shoulder, baseline.S0), up) / L
        let h = dot(subtract(snapshot.hip, baseline.H0), up) / L
        let w = distance(snapshot.wrist, baseline.W0) / L
        var c: Double? = nil
        var elbowAngle: Double? = nil
        var fallbackDelta: Double? = nil
        switch baseline.elbowMode {
        case .elbow:
            guard let current = snapshot.elbowAngle, let base = baseline.angle0 else { return nil }
            elbowAngle = current
            c = base - current
        case .fallback:
            guard let current = snapshot.upperTorsoAngle, let base = baseline.fallbackAngle0 else { return nil }
            fallbackDelta = base - current
        }
        return PullUpFeatures(
            a: a, b: b, g: g, h: h, w: w, c: c, elbowAngle: elbowAngle,
            fallbackDelta: fallbackDelta, straightness: snapshot.straightness,
            scale: L, side: baseline.side.rawValue)
    }

    // MARK: - SEEK / READY calibration

    private mutating func updateReadyTrackers(
        snapshots: [PullUpSide: SideSnapshot], time: TimeInterval, stateBefore: PullUpState,
        frame: CoachingPoseFrame, frameSeq: Int, framePTS: TimeInterval?,
        exerciseID: String, sessionID: String, setID: String,
        facing: CoachingCameraFacing, upVector: CGPoint
    ) -> PullUpStepResult? {
        var missingElbowCoverage = false
        for side in [PullUpSide.left, .right] {
            guard let snapshot = snapshots[side] else {
                readyTrackers[side] = []
                continue
            }
            guard snapshot.verticalProjection >= config.minVerticalTorsoProjection else {
                readyTrackers[side] = []
                lastRejectReason = .gravityProjectionShort
                continue
            }
            guard let mode = snapshot.elbowMode else {
                readyTrackers[side] = []
                missingElbowCoverage = true
                continue
            }
            let extended: Bool
            if mode == .elbow {
                extended = (snapshot.elbowAngle ?? 0) >= config.readyMinElbow
            } else {
                extended = (snapshot.straightness ?? 0) >= config.readyMinStraightness
                    && snapshot.upperTorsoAngle != nil
            }
            guard snapshot.dS >= config.readyMinDS, extended else {
                readyTrackers[side] = []
                continue
            }
            var entries = readyTrackers[side] ?? []
            entries.append(ReadyObservation(time: time, snapshot: snapshot, confidence: snapshot.meanConfidence))
            entries.removeAll { $0.time < time - config.readyMaxBuffer }
            readyTrackers[side] = entries

            guard let ready = tryReady(entries: entries, side: side, time: time) else { continue }
            // Choose the better side when both are ready; lock one side for the attempt.
            let other = side.other
            if let otherReady = readyTrackers[other].flatMap({ tryReady(entries: $0, side: other, time: time) }),
               otherReady.score > ready.score {
                continue
            }
            baseline = ready.baseline
            secondaryBaseline = ready.secondary
            noiseA = ready.residualA
            noiseB = ready.residualB
            state = .ready
            readyTrackers.removeAll()
            featuresHistory.removeAll()
            previousValid = nil
            upQualifyStart = nil
            upQualifyCount = 0
            lastRejectReason = nil
            let zero = PullUpFeatures(
                a: 0, b: 0, g: 0, h: 0, w: 0, c: ready.baseline.elbowMode == .elbow ? 0 : nil,
                elbowAngle: ready.baseline.angle0, fallbackDelta: ready.baseline.elbowMode == .fallback ? 0 : nil,
                straightness: 1, scale: ready.baseline.L, side: side.rawValue)
            let record = makeTraceRecord(
                stateBefore: stateBefore, features: zero, reason: nil, repEvent: nil,
                ready: true, frame: frame, time: time, frameSeq: frameSeq, framePTS: framePTS,
                exerciseID: exerciseID, sessionID: sessionID, setID: setID, facing: facing)
            return PullUpStepResult(
                count: count, stateBefore: stateBefore, stateAfter: state,
                features: zero, rejectReason: nil, repEvent: nil, readyEvent: true, trace: record)
        }
        if missingElbowCoverage && snapshots.isEmpty {
            lastRejectReason = .elbowInvisibleAtStart
        } else if missingElbowCoverage {
            lastRejectReason = .elbowInvisibleAtStart
        } else if lastRejectReason == nil || lastRejectReason == .elbowInvisibleAtStart {
            lastRejectReason = snapshots.isEmpty ? lastRejectReason : nil
        }
        return nil
    }

    private struct ReadyCandidate {
        var score: Double
        var baseline: PullUpBaseline
        var secondary: PullUpBaseline?
        var residualA: [Double]
        var residualB: [Double]
    }

    private func tryReady(entries: [ReadyObservation], side: PullUpSide, time: TimeInterval) -> ReadyCandidate? {
        let start = time - config.readyHold - config.readyWindowSlack
        var window = entries.filter { $0.time >= start && $0.time <= time }
        if let firstIndex = entries.firstIndex(where: { $0.time >= start }), firstIndex > 0 {
            // Include the observation just before the window so frame quantisation still spans readyHold.
            window.insert(entries[firstIndex - 1], at: 0)
        }
        guard window.count >= 2, let first = window.first, let last = window.last,
              last.time - first.time >= config.readyHold - 0.0001 else { return nil }
        guard let firstMode = window.first?.snapshot.elbowMode,
              window.allSatisfy({ $0.snapshot.elbowMode == firstMode }) else { return nil }
        let L = median(window.map(\.snapshot.L))
        guard L > 1 else { return nil }
        // Hand jitter radius and shoulder/hip vertical ranges within 0.08 L.
        let wristMedian = CGPoint(
            x: median(window.map { Double($0.snapshot.wrist.x) }),
            y: median(window.map { Double($0.snapshot.wrist.y) }))
        let maxWristDistance = window.map { distance($0.snapshot.wrist, wristMedian) }.max() ?? 0
        guard maxWristDistance / L <= config.readyMaxJitter else { return nil }
        let shoulderY = window.map { dot($0.snapshot.shoulder, currentUpVector) }
        let hipY = window.map { dot($0.snapshot.hip, currentUpVector) }
        let shoulderRange = ((shoulderY.max() ?? 0) - (shoulderY.min() ?? 0)) / L
        let hipRange = ((hipY.max() ?? 0) - (hipY.min() ?? 0)) / L
        guard shoulderRange <= config.readyMaxTorsoRange, hipRange <= config.readyMaxTorsoRange else { return nil }
        let dSvals = window.map { dot(subtract($0.snapshot.wrist, $0.snapshot.shoulder), currentUpVector) / L }
        let dHvals = window.map { dot(subtract($0.snapshot.wrist, $0.snapshot.hip), currentUpVector) / L }
        let dS0 = median(dSvals)
        let dH0 = median(dHvals)
        let residualA = dSvals.map { dS0 - $0 }
        let residualB = dHvals.map { dH0 - $0 }
        let sigmaA = robustSigma(residualA)
        let sigmaB = robustSigma(residualB)
        let A = max(config.startFloor, config.startSigmaFactor * sigmaA)
        let P = max(config.topFloor, 2 * A)
        guard A <= config.maxStartThreshold, 4 * sigmaB <= config.maxBNoise else { return nil }
        let W0 = CGPoint(
            x: median(window.map { Double($0.snapshot.wrist.x) }),
            y: median(window.map { Double($0.snapshot.wrist.y) }))
        let S0 = CGPoint(
            x: median(window.map { Double($0.snapshot.shoulder.x) }),
            y: median(window.map { Double($0.snapshot.shoulder.y) }))
        let H0 = CGPoint(
            x: median(window.map { Double($0.snapshot.hip.x) }),
            y: median(window.map { Double($0.snapshot.hip.y) }))
        let E0: CGPoint?
        if window.allSatisfy({ $0.snapshot.elbow != nil }) {
            let ex = window.compactMap { $0.snapshot.elbow }.map { Double($0.x) }
            let ey = window.compactMap { $0.snapshot.elbow }.map { Double($0.y) }
            E0 = CGPoint(x: median(ex), y: median(ey))
        } else {
            E0 = nil
        }
        let angleValues = window.compactMap { $0.snapshot.elbowAngle }
        let fallbackValues = window.compactMap { $0.snapshot.upperTorsoAngle }
        let angle0: Double? = firstMode == .elbow && !angleValues.isEmpty ? median(angleValues) : nil
        let fallback0: Double? = firstMode == .fallback && !fallbackValues.isEmpty ? median(fallbackValues) : nil
        if firstMode == .elbow && angle0 == nil { return nil }
        if firstMode == .fallback && fallback0 == nil { return nil }
        let baseline = PullUpBaseline(
            side: side, L: L, dS0: dS0, dH0: dH0, W0: W0, S0: S0, H0: H0, E0: E0,
            angle0: angle0, fallbackAngle0: fallback0, elbowMode: firstMode,
            sigmaA: sigmaA, sigmaB: sigmaB, A: A, P: P)
        let meanConfidence = window.map(\.confidence).reduce(0, +) / Double(window.count)
        let secondary = secondaryCandidateFromOtherSide(primary: side, window: window)
        return ReadyCandidate(
            score: meanConfidence, baseline: baseline, secondary: secondary,
            residualA: residualA, residualB: residualB)
    }

    private func secondaryCandidateFromOtherSide(primary: PullUpSide, window: [ReadyObservation]) -> PullUpBaseline? {
        let other = primary.other
        guard let entries = readyTrackers[other] else { return nil }
        let start = window.first?.time ?? 0
        let end = window.last?.time ?? 0
        let otherWindow = entries.filter { $0.time >= start && $0.time <= end }
        guard otherWindow.count >= 2,
              let mode = otherWindow.first?.snapshot.elbowMode,
              otherWindow.allSatisfy({ $0.snapshot.elbowMode == mode }),
              otherWindow.allSatisfy({ $0.confidence >= config.highQualityConfidence }) else { return nil }
        let L = median(otherWindow.map(\.snapshot.L))
        guard L > 1 else { return nil }
        let dS0 = median(otherWindow.map { dot(subtract($0.snapshot.wrist, $0.snapshot.shoulder), currentUpVector) / L })
        let dH0 = median(otherWindow.map { dot(subtract($0.snapshot.wrist, $0.snapshot.hip), currentUpVector) / L })
        let residualA = otherWindow.map { dS0 - dot(subtract($0.snapshot.wrist, $0.snapshot.shoulder), currentUpVector) / L }
        let residualB = otherWindow.map { dH0 - dot(subtract($0.snapshot.wrist, $0.snapshot.hip), currentUpVector) / L }
        let sigmaA = robustSigma(residualA)
        let sigmaB = robustSigma(residualB)
        let W0 = CGPoint(x: median(otherWindow.map { Double($0.snapshot.wrist.x) }),
                         y: median(otherWindow.map { Double($0.snapshot.wrist.y) }))
        let S0 = CGPoint(x: median(otherWindow.map { Double($0.snapshot.shoulder.x) }),
                         y: median(otherWindow.map { Double($0.snapshot.shoulder.y) }))
        let H0 = CGPoint(x: median(otherWindow.map { Double($0.snapshot.hip.x) }),
                         y: median(otherWindow.map { Double($0.snapshot.hip.y) }))
        let angleValues = otherWindow.compactMap { $0.snapshot.elbowAngle }
        let fallbackValues = otherWindow.compactMap { $0.snapshot.upperTorsoAngle }
        let angle0: Double? = mode == .elbow && !angleValues.isEmpty ? median(angleValues) : nil
        let fallback0: Double? = mode == .fallback && !fallbackValues.isEmpty ? median(fallbackValues) : nil
        return PullUpBaseline(
            side: other, L: L, dS0: dS0, dH0: dH0, W0: W0, S0: S0, H0: H0, E0: nil,
            angle0: angle0, fallbackAngle0: fallback0, elbowMode: mode,
            sigmaA: sigmaA, sigmaB: sigmaB,
            A: max(config.startFloor, config.startSigmaFactor * sigmaA),
            P: max(config.topFloor, 2 * max(config.startFloor, config.startSigmaFactor * sigmaA)))
    }

    // MARK: - Thresholds / noise / trends

    private func isStillBottom(_ f: PullUpFeatures, baseline: PullUpBaseline) -> Bool {
        abs(f.a) <= 0.04 && abs(f.b) <= 0.04 && abs(f.g) <= 0.04 && abs(f.h) <= 0.04
            && f.w <= 0.08 && f.w <= config.wristStableLimit
    }

    private mutating func updateNoise(a: Double, b: Double) {
        noiseA.append(a)
        noiseB.append(b)
        if noiseA.count > config.noiseSamples { noiseA.removeFirst(noiseA.count - config.noiseSamples) }
        if noiseB.count > config.noiseSamples { noiseB.removeFirst(noiseB.count - config.noiseSamples) }
    }

    private mutating func updateThresholds() -> (sigmaA: Double, sigmaB: Double, A: Double, P: Double)? {
        let rawA = robustSigma(noiseA)
        let rawB = robustSigma(noiseB)
        guard var active = baseline else { return nil }
        let sigmaA = (1 - config.noiseBlend) * active.sigmaA + config.noiseBlend * rawA
        let sigmaB = (1 - config.noiseBlend) * active.sigmaB + config.noiseBlend * rawB
        let A = max(config.startFloor, config.startSigmaFactor * sigmaA)
        let P = max(config.topFloor, 2 * A)
        guard A <= config.maxStartThreshold, 4 * sigmaB <= config.maxBNoise else { return nil }
        active.sigmaA = sigmaA
        active.sigmaB = sigmaB
        active.A = A
        active.P = P
        baseline = active
        return (sigmaA, sigmaB, A, P)
    }

    private func upStartCondition(
        features: PullUpFeatures, baseline: PullUpBaseline,
        history: [TimedFeatures], now: TimeInterval
    ) -> Bool {
        guard features.a >= baseline.A, features.g >= config.upG else { return false }
        guard features.b >= max(config.upBMin, 2 * baseline.sigmaB),
              features.h >= config.upHMin else { return false }
        let recent = history.filter { $0.time >= now - config.trendWindow && $0.time <= now }
        guard let slopeB = robustSlope(recent.map { ($0.time, $0.features.b) }),
              let slopeH = robustSlope(recent.map { ($0.time, $0.features.h) }) else { return false }
        let deadB = max(config.trendDeadzone, 2 * baseline.sigmaB)
        let deadH = max(config.trendDeadzone, 2 * baseline.sigmaA)
        return slopeB > 0 && slopeB * config.upSlopeWindow >= deadB
            && slopeH > 0 && slopeH * config.upSlopeWindow >= deadH
    }

    private func meetsTop(_ f: PullUpFeatures, baseline: PullUpBaseline, fraction: Double) -> Bool {
        guard f.a >= baseline.P * fraction,
              f.g >= config.topG * fraction,
              f.b >= config.topB * fraction,
              f.h >= config.topH * fraction,
              abs(f.g - f.h) <= config.topMaxGH else { return false }
        switch baseline.elbowMode {
        case .elbow:
            guard let c = f.c else { return false }
            return c >= config.topElbowDelta * fraction
        case .fallback:
            guard let delta = f.fallbackDelta else { return false }
            return delta >= config.topFallbackDelta * fraction
        }
    }

    private func topSupported(
        current: TimedFeatures, previous: PreviousValid?, state: PullUpState,
        baseline: PullUpBaseline, secondary: PullUpBaseline?,
        secondarySnapshot: SideSnapshot?, secondaryFeatures: PullUpFeatures?
    ) -> Bool {
        if secondary != nil, let snapshot = secondarySnapshot,
           snapshot.meanConfidence >= config.highQualityConfidence,
           let sf = secondaryFeatures {
            let topG = config.topG * config.sideTopFraction
            let topA = baseline.P * config.sideTopFraction
            guard sf.g >= topG, sf.a >= topA,
                  abs(sf.g - current.features.g) <= config.sideConsistencyG else { return false }
        }
        let curFull = meetsTop(current.features, baseline: baseline, fraction: 1)
        let curNear = meetsTop(current.features, baseline: baseline, fraction: config.topSupportFraction)
        guard let previous, previous.state == state,
              previous.item.time >= current.time - config.maxGap else { return false }
        let prevFull = meetsTop(previous.item.features, baseline: baseline, fraction: 1)
        let prevNear = meetsTop(previous.item.features, baseline: baseline, fraction: config.topSupportFraction)
        return (curFull && prevNear) || (prevFull && curNear)
    }

    private func downCondition(
        features: PullUpFeatures, baseline: PullUpBaseline, attempt: Attempt,
        history: [TimedFeatures], now: TimeInterval
    ) -> Bool {
        let drop = max(config.downDropFloor, 3 * baseline.sigmaA)
        guard features.a <= attempt.peakA - drop else { return false }
        let recent = history.filter { $0.time >= now - config.trendWindow && $0.time <= now }
        let slopeG = robustSlope(recent.map { ($0.time, $0.features.g) })
        let slopeH = robustSlope(recent.map { ($0.time, $0.features.h) })
        let shoulderDown = features.g <= attempt.peakG - max(config.downShoulderDrop, 2 * baseline.sigmaA)
            || ((slopeG ?? 0) < 0)
        let hipDown = features.h <= attempt.peakH - max(config.downShoulderDrop, 2 * baseline.sigmaB)
            || ((slopeH ?? 0) < 0)
        return shoulderDown && hipDown
    }

    private func returnWithoutTop(
        features: PullUpFeatures, baseline: PullUpBaseline, time: TimeInterval,
        attempt: Attempt?, history: [TimedFeatures]
    ) -> Bool {
        guard let attempt, time - attempt.startTime >= 0.05 else { return false }
        guard features.a <= config.returnThreshold,
              abs(features.b) <= config.returnB,
              abs(features.g) <= config.returnGH,
              abs(features.h) <= config.returnGH,
              features.w <= config.returnWristLimit else { return false }
        switch baseline.elbowMode {
        case .elbow:
            guard let angle = features.elbowAngle, let base = baseline.angle0 else { return false }
            guard abs(angle - base) <= config.returnElbowDelta else { return false }
        case .fallback:
            guard let straight = features.straightness, straight >= config.readyMinStraightness else { return false }
        }
        return true
    }

    private func returnSupported(
        current: TimedFeatures, previous: PreviousValid?, stateBefore: PullUpState,
        baseline: PullUpBaseline, attempt: Attempt, history: [TimedFeatures]
    ) -> Bool {
        guard stateBefore == .down,
              current.time - attempt.startTime >= config.minCycle else { return false }
        guard let previous, previous.state == .down,
              previous.item.time >= current.time - config.maxGap else { return false }
        let f = current.features
        guard f.a <= config.returnThreshold,
              abs(f.b) <= config.returnB,
              abs(f.g) <= config.returnGH,
              abs(f.h) <= config.returnGH,
              f.w <= config.returnWristLimit else { return false }
        switch baseline.elbowMode {
        case .elbow:
            guard let angle = f.elbowAngle, let base = baseline.angle0,
                  abs(angle - base) <= config.returnElbowDelta else { return false }
        case .fallback:
            guard let straight = f.straightness, straight >= config.readyMinStraightness else { return false }
        }
        // Wrist must still be stable over the recent return window.
        let recent = history.filter { $0.time >= current.time - config.returnWristWindow && $0.time <= current.time }
        guard !recent.isEmpty, recent.allSatisfy({ $0.features.w <= config.returnWristLimit }) else { return false }
        let prevA = previous.item.features.a
        let nearAndDescending = prevA <= config.returnThreshold + config.returnNearBottom
            && prevA >= f.a - 0.005
        return nearAndDescending
    }

    // MARK: - Trace

    private func makeTraceRecord(
        stateBefore: PullUpState, features: PullUpFeatures?, reason: PullUpRejectReason?,
        repEvent: PullUpRepEvent?, ready: Bool, frame: CoachingPoseFrame, time: TimeInterval,
        frameSeq: Int, framePTS: TimeInterval?, exerciseID: String, sessionID: String, setID: String,
        facing: CoachingCameraFacing
    ) -> CoachingTraceRecord {
        var record = CoachingTraceRecord()
        record.kind = repEvent == nil ? "frame" : "frame+rep"
        record.profile = PullUpCountingConfig.version
        record.setID = setID
        record.exerciseID = exerciseID
        record.trackID = "\(facing.rawValue)-primary"
        record.frameSeq = frameSeq
        record.framePTS = framePTS ?? time
        record.monotonicTime = time
        record.camera = facing.rawValue
        record.side = baseline?.side.rawValue
        record.imageWidth = frame.imageSize?.width ?? 0
        record.imageHeight = frame.imageSize?.height ?? 0
        var joints: [String: CoachingTraceJoint] = [:]
        for joint in CoachingJoint.allCases {
            let point = frame.joints[joint]
            let pixel = rawPixels[joint]
            joints[joint.rawValue] = CoachingTraceJoint(
                x: Double(pixel?.x ?? 0), y: Double(pixel?.y ?? 0),
                valid: validMask[joint] ?? false,
                confidence: point?.confidence ?? 0)
        }
        record.joints = joints
        record.scale = baseline?.L ?? scaleEstimate
        if let features {
            var values: [String: Double] = [
                "a": features.a, "b": features.b, "g": features.g, "h": features.h,
                "w": features.w, "scale": features.scale
            ]
            if let c = features.c { values["c"] = c }
            if let elbow = features.elbowAngle { values["elbowAngle"] = elbow }
            if let fallback = features.fallbackDelta { values["fallbackDelta"] = fallback }
            if let straight = features.straightness { values["straightness"] = straight }
            record.features = values
        }
        record.stateBefore = stateBefore.rawValue
        record.stateAfter = state.rawValue
        record.rejectReason = reason?.rawValue
        if let repEvent {
            record.repID = repEvent.repID
            record.attemptID = repEvent.attemptID
            record.countCommitTime = repEvent.commitTime
            record.count = repEvent.count
        }
        record.ready = ready ? true : nil
        return record
    }

    // MARK: - Math helpers

    private func subtract(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: a.x - b.x, y: a.y - b.y)
    }

    private func dot(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(a.x * b.x + a.y * b.y)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
        return (dx * dx + dy * dy).squareRoot()
    }

    private func normalized(_ vector: CGPoint) -> CGPoint? {
        let length = (Double(vector.x) * Double(vector.x) + Double(vector.y) * Double(vector.y)).squareRoot()
        guard length > 0.0001 else { return nil }
        return CGPoint(x: vector.x / length, y: vector.y / length)
    }

    private func angleAt(_ joint: CGPoint, a: CGPoint, b: CGPoint) -> Double? {
        let v1 = subtract(a, joint)
        let v2 = subtract(b, joint)
        let m1 = (Double(v1.x) * Double(v1.x) + Double(v1.y) * Double(v1.y)).squareRoot()
        let m2 = (Double(v2.x) * Double(v2.x) + Double(v2.y) * Double(v2.y)).squareRoot()
        guard m1 > 0.0001, m2 > 0.0001 else { return nil }
        let cosine = min(1, max(-1, (Double(v1.x * v2.x + v1.y * v2.y)) / (m1 * m2)))
        return acos(cosine) * 180 / .pi
    }

    private func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 0 { return (sorted[middle - 1] + sorted[middle]) / 2 }
        return sorted[middle]
    }

    private func robustSigma(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let center = median(values)
        let deviations = values.map { abs($0 - center) }
        return 1.4826 * median(deviations)
    }

    private func robustSlope(_ samples: [(TimeInterval, Double)]) -> Double? {
        guard samples.count >= 2, let first = samples.first, let last = samples.last,
              last.0 - first.0 >= config.trendMinSpan else { return nil }
        var slopes: [Double] = []
        for i in 0..<samples.count {
            for j in (i + 1)..<samples.count {
                let dt = samples[j].0 - samples[i].0
                guard dt > 0.001 else { continue }
                slopes.append((samples[j].1 - samples[i].1) / dt)
            }
        }
        return slopes.isEmpty ? nil : median(slopes)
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
