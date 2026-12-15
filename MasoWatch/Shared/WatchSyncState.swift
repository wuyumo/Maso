import Foundation

// iPhone ⇄ Watch 训练状态镜像协议 — 两个 target 共同编译这份文件
// (project.yml: Maso sources 包含 MasoWatch/Shared).
//
// 设计: 手机 (TrainingSessionStore) 是唯一 source of truth, 每次 mutation 把完整状态
// 推过来 (last-write-wins); 手表只渲染 + 回传动作指令. 没有双向状态合并, 不会脑裂.

/// 一帧完整的训练镜像状态. JSON 编码后塞在 WCSession 消息的 "s" key 里.
struct WatchSyncState: Codable, Equatable {
    enum Mode: String, Codable {
        case idle       // 没有进行中的训练
        case exercise   // 正在做某一组
        case rest       // 组间休息
        case done       // 训练完成 (等用户在手机上收尾)
    }

    var mode: Mode = .idle
    var planName: String = ""
    var workoutSessionID: String? = nil
    var heartRateSharingEnabled: Bool? = nil

    // exercise 态
    var exerciseName: String = ""
    var setN: Int = 0
    var setTotal: Int = 0
    /// 预格式化的目标行 ("8 reps · 60 kg" / "30s") — 手机端做本地化, 手表直接显示
    var detail: String = ""
    /// true = 力量组, 等用户打勾; false = 计时段 (倒计时自动走)
    var manualConfirm: Bool = false

    var context: String? = nil
    var stepID: String? = nil
    var reps: Int? = nil
    var weight: Double? = nil // canonical kg; display with weightUnit
    var expectsWeight: Bool? = nil
    var weightUnit: String? = nil
    var rows: [WatchExerciseRow]? = nil
    var canUndo: Bool? = nil
    var restDuration: Int? = nil
    var discarded: Bool? = nil

    // rest 态
    var nextExercise: String? = nil

    // 倒计时: playing 时给 endsAt (手表本地 1Hz 算剩余); 暂停时给 pausedRemaining 静态显示
    var endsAt: Date? = nil
    var paused: Bool = false
    var pausedRemaining: Int? = nil

    // 总进度 (完成组数 / 总组数)
    var doneSets: Int = 0
    var totalSets: Int = 0

    /// 手机发出这帧的时刻 — 手表端陈旧判定用 (配对手机关机/失联后, applicationContext
    /// 会永远停留在最后一帧训练; 手表见到 6h+ 的旧帧自动回落 idle, 跟手机端
    /// autoCompleteAfter 的 6h 语义对齐). optional: 旧版本帧没有这个字段 → 视为陈旧.
    /// 注意: 去重比较 (WatchSyncManager.sync) 刻意忽略它, 时间戳不算"状态变化".
    var sentAt: Date? = nil

    static let idle = WatchSyncState()

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }
    static func decode(_ data: Data) -> WatchSyncState? {
        try? JSONDecoder().decode(WatchSyncState.self, from: data)
    }

    /// Exercise to show under the current one. Nil on the last exercise, and nil
    /// when a rest has no upcoming exercise, so the watch does not render a blank row.
    var displayedNextExercise: String? {
        switch mode {
        case .rest:
            return cleaned(exerciseName) ?? cleaned(nextExercise)
        case .exercise:
            return cleaned(nextExercise) ?? nextExerciseFromQueue
        case .idle, .done:
            return nil
        }
    }

    private var nextExerciseFromQueue: String? {
        guard let rows, let stepID, let index = rows.firstIndex(where: { $0.id == stepID }) else { return nil }
        let next = index + 1
        guard rows.indices.contains(next) else { return nil }
        return cleaned(rows[next].name)
    }

    private func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// watch → phone 的动作指令 (sendMessage ["a": rawValue]).
enum WatchAction: String {
    case advance      // 完成当前组 / 跳过休息 — 同手机上的主按钮
    case togglePlay   // 暂停 / 继续
    /// 手表已开 HKWorkoutSession — 手机端这次训练跳过自己的 HealthKit 写入,
    /// 由手表保存 (带实时心率 + 实测卡路里, 数据更全), 防止 Health 里双计.
    case hkActive
}

/// Optional additions keep older phone/watch payloads decodable.
struct WatchExerciseRow: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var detail: String
    var completed: Int
    var total: Int
}

struct WatchCommand: Codable {
    enum Kind: String, Codable { case advance, togglePlay, undo, jump, reps, weight, rest, finish, discard }
    var id = UUID().uuidString
    var sessionID: String
    var context: String
    var kind: Kind
    var stepID: String? = nil
    var value: Double? = nil
}

/// Pinned training footer. The list, heart rate, and More controls stay inside
/// the safe area instead of scrolling away with the exercise content.
struct WatchPlayerLayout {
    static let footerHeight: CGFloat = 44
    static let horizontalInset: CGFloat = 12
    /// Comfortable gap. Shorter watches drop this to zero before anything leaves the screen.
    static let stackSpacing: CGFloat = 2
    static let setLineHeight: CGFloat = 14
    static let nextLineHeight: CGFloat = 14
    static let parameterHeight: CGFloat = 30
    /// Green capsule drawn inside the hit slot. The hit slot is the control's frame.
    static let primaryVisualHeight: CGFloat = 36
    static let primaryHeight: CGFloat = 44
    static let titleLineHeight: CGFloat = 16

    struct Screen: Equatable {
        var name: String
        var width: CGFloat
        var height: CGFloat
        var safeTop: CGFloat
        var safeBottom: CGFloat
        var safeLeading: CGFloat
        var safeTrailing: CGFloat
    }

    struct Footer: Equatable {
        var minY: CGFloat
        var height: CGFloat
        var controlWidth: CGFloat
    }

    /// Point sizes of watches this app still runs on, including Series 10–12 and Ultra 3.
    ///
    /// `contentHeight` is what a root GeometryReader reports: the screen minus the top
    /// and bottom safe insets. On the round 40/41/44/45mm watches those insets were
    /// measured equal (the bottom inset keeps controls off the bezel). The previous
    /// table used a bottom inset about half that large, so the fixed stack was taller
    /// than the 40mm and 41mm screens and the footer drew off the glass. 42/46/49mm
    /// and Ultra 3 follow the same top-equals-bottom rule; the live layout still
    /// measures the real GeometryReader height, so a slightly different device only
    /// changes which of the candidates below is chosen.
    static let supportedScreens: [Screen] = [
        .init(name: "40mm", width: 162, height: 197, safeTop: 28, safeBottom: 28, safeLeading: 0.5, safeTrailing: 0.5),
        .init(name: "41mm", width: 176, height: 215, safeTop: 34, safeBottom: 34, safeLeading: 1, safeTrailing: 1),
        .init(name: "42mm", width: 187, height: 223, safeTop: 34, safeBottom: 34, safeLeading: 2, safeTrailing: 2),
        .init(name: "44mm", width: 184, height: 224, safeTop: 31, safeBottom: 31, safeLeading: 0.5, safeTrailing: 0.5),
        .init(name: "45mm", width: 198, height: 242, safeTop: 35, safeBottom: 35, safeLeading: 1, safeTrailing: 1),
        .init(name: "46mm", width: 208, height: 248, safeTop: 36, safeBottom: 36, safeLeading: 2, safeTrailing: 2),
        .init(name: "49mm", width: 205, height: 251, safeTop: 37, safeBottom: 37, safeLeading: 2, safeTrailing: 2),
        .init(name: "49mm-ultra3", width: 211, height: 257, safeTop: 38, safeBottom: 38, safeLeading: 2, safeTrailing: 2)
    ]

    static func footer(on screen: Screen) -> Footer {
        let width = screen.width - screen.safeLeading - screen.safeTrailing - horizontalInset * 2
        return Footer(minY: screen.height - screen.safeBottom - footerHeight, height: footerHeight, controlWidth: width / 3)
    }

    static func footerIsReachable(_ footer: Footer, on screen: Screen) -> Bool {
        footer.height >= 44
            && footer.controlWidth >= 36
            && footer.minY >= screen.safeTop
            && footer.minY + footer.height <= screen.height - screen.safeBottom + 0.5
    }

    /// One fitted player column. Heights are exact slots, so a long title cannot
    /// push the load digits or the footer past the safe area.
    struct Column: Equatable {
        var titleLines: Int
        var titleHeight: CGFloat
        var titleFont: CGFloat
        var setMinY: CGFloat
        var setHeight: CGFloat
        var nextInline: Bool
        var nextMinY: CGFloat
        var nextHeight: CGFloat
        var parameterMinY: CGFloat
        var parameterHeight: CGFloat
        var primaryMinY: CGFloat
        var primaryHeight: CGFloat
        var footerMinY: CGFloat
        var footerHeight: CGFloat
        var spacing: CGFloat
        var contentHeight: CGFloat
        var stackHeight: CGFloat
        var fits: Bool
        /// Height of the scrolling header when `fits` is false. Primary and footer stay pinned.
        var headerBudget: CGFloat
        var setMaxY: CGFloat { setMinY + setHeight }
        var nextMaxY: CGFloat { nextMinY + nextHeight }
        var parameterMaxY: CGFloat { parameterMinY + parameterHeight }
        /// Height the view actually occupies. The scroll fallback never exceeds the safe area.
        var arrangedHeight: CGFloat {
            fits ? stackHeight : headerBudget + spacing * 2 + primaryHeight + footerHeight
        }
    }

    private struct Candidate {
        var titleLines: Int
        var lineHeight: CGFloat
        var setHeight: CGFloat
        var spacing: CGFloat
        var parameter: CGFloat
        var nextStacked: Bool
    }

    /// Richest layout first. A short watch gives up a second title line, then gaps,
    /// then digit size, and finally puts the next exercise on the set row.
    private static let candidates: [Candidate] = [
        .init(titleLines: 2, lineHeight: 16, setHeight: 14, spacing: 2, parameter: 30, nextStacked: true),
        .init(titleLines: 2, lineHeight: 16, setHeight: 14, spacing: 1, parameter: 30, nextStacked: true),
        .init(titleLines: 2, lineHeight: 16, setHeight: 14, spacing: 0, parameter: 28, nextStacked: true),
        .init(titleLines: 2, lineHeight: 16, setHeight: 14, spacing: 0, parameter: 24, nextStacked: true),
        .init(titleLines: 1, lineHeight: 16, setHeight: 14, spacing: 2, parameter: 30, nextStacked: true),
        .init(titleLines: 1, lineHeight: 16, setHeight: 14, spacing: 1, parameter: 30, nextStacked: true),
        .init(titleLines: 1, lineHeight: 16, setHeight: 14, spacing: 0, parameter: 30, nextStacked: true),
        .init(titleLines: 1, lineHeight: 16, setHeight: 14, spacing: 0, parameter: 26, nextStacked: true),
        .init(titleLines: 1, lineHeight: 16, setHeight: 14, spacing: 0, parameter: 24, nextStacked: true),
        .init(titleLines: 1, lineHeight: 16, setHeight: 14, spacing: 0, parameter: 22, nextStacked: true),
        .init(titleLines: 1, lineHeight: 16, setHeight: 14, spacing: 2, parameter: 30, nextStacked: false),
        .init(titleLines: 1, lineHeight: 16, setHeight: 14, spacing: 0, parameter: 24, nextStacked: false),
        .init(titleLines: 1, lineHeight: 15, setHeight: 14, spacing: 0, parameter: 22, nextStacked: false)
    ]

    /// Safe-area content box. The system clock and round bezel sit outside it.
    static func contentHeight(on screen: Screen) -> CGFloat {
        screen.height - screen.safeTop - screen.safeBottom
    }

    static func titleLineCount(contentHeight: CGFloat) -> Int {
        column(contentHeight: contentHeight, showsNext: true).titleLines
    }

    /// `showsNext` reserves a line for the following exercise. The last exercise
    /// passes false so that row is not an empty gap.
    static func column(contentHeight: CGFloat, showsNext: Bool) -> Column {
        let chosen = candidates.first { candidate in
            stackHeight(candidate, showsNext: showsNext) <= contentHeight + 0.5
        } ?? candidates[candidates.count - 1]
        return makeColumn(chosen, contentHeight: contentHeight, showsNext: showsNext)
    }

    static func column(on screen: Screen, showsNext: Bool) -> Column {
        column(contentHeight: contentHeight(on: screen), showsNext: showsNext)
    }

    private static func stackHeight(_ candidate: Candidate, showsNext: Bool) -> CGFloat {
        let next = showsNext && candidate.nextStacked ? nextLineHeight : 0
        let rows = 5 + (next > 0 ? 1 : 0)
        return candidate.lineHeight * CGFloat(candidate.titleLines) + candidate.setHeight + next
            + candidate.parameter + primaryHeight + footerHeight + candidate.spacing * CGFloat(rows - 1)
    }

    private static func makeColumn(_ candidate: Candidate, contentHeight: CGFloat, showsNext: Bool) -> Column {
        let stacked = showsNext && candidate.nextStacked
        let nextHeight = stacked ? nextLineHeight : 0
        let spacing = candidate.spacing
        let titleHeight = candidate.lineHeight * CGFloat(candidate.titleLines)
        var y = titleHeight
        y += spacing
        let setMinY = y
        y += candidate.setHeight
        let nextMinY: CGFloat
        if stacked {
            y += spacing
            nextMinY = y
            y += nextHeight
        } else {
            nextMinY = setMinY
        }
        y += spacing
        let parameterMinY = y
        y += candidate.parameter
        y += spacing
        let primaryMinY = y
        y += primaryHeight
        y += spacing
        let footerMinY = y
        y += footerHeight
        let fits = y <= contentHeight + 0.5
        let budget = max(0, contentHeight - primaryHeight - footerHeight - spacing * 2)
        return Column(titleLines: candidate.titleLines, titleHeight: titleHeight,
                      titleFont: candidate.lineHeight >= 16 ? 13 : 12,
                      setMinY: setMinY, setHeight: candidate.setHeight,
                      nextInline: showsNext && !stacked, nextMinY: nextMinY, nextHeight: nextHeight,
                      parameterMinY: parameterMinY, parameterHeight: candidate.parameter,
                      primaryMinY: primaryMinY, primaryHeight: primaryHeight,
                      footerMinY: footerMinY, footerHeight: footerHeight,
                      spacing: spacing, contentHeight: contentHeight, stackHeight: y, fits: fits,
                      headerBudget: budget)
    }
}

/// DEBUG watch preview. Production sync never reads these keys.
///
/// - `MASSO_WATCH_PREVIEW`: `exercise` (default), `rest`, `timed`, `queue`, `more`, `edit`
/// - `MASSO_WATCH_PREVIEW_NAME`: title override. The token `long` uses `longExerciseName`.
/// - `MASSO_WATCH_MARKETING_HEART`: `0` means no sample (the heart shows —). `1` means a synthetic sample.
/// - `MASSO_WATCH_MARKETING_BPM`: bpm used when the heart key is `1`. Missing or invalid falls back to 128.
/// - `MASSO_WATCH_MARKETING_EXERCISE` / `_REPS` / `_WEIGHT` / `_SET`: existing marketing capture fields.
/// Large text has no environment key. The first screen keeps the set line and load digits
/// in fixed slots and truncates the title; it does not scale that block over the button.
enum WatchPreviewFixture {
    static let longExerciseName = "Single-Arm Half-Kneeling Landmine Press to a Long Catalog Name"

    struct HeartSample: Equatable {
        var bpm: Int
        var date: Date
    }

    struct Snapshot: Equatable {
        var scene: String
        var state: WatchSyncState
        var heart: HeartSample?
        /// True for every preview. The simulator Text Size setting supplies the size.
        var textSizeComesFromSystemSettings: Bool
    }

    static func snapshot(environment: [String: String], language: String, now: Date) -> Snapshot? {
        guard let raw = environment["MASSO_WATCH_PREVIEW"] else { return nil }
        let scene = raw.isEmpty ? "exercise" : raw
        let zh = language.hasPrefix("zh")
        let ar = language.hasPrefix("ar")
        let de = language.hasPrefix("de")
        let hant = language.hasPrefix("zh-Hant") || language.hasPrefix("zh-TW") || language.hasPrefix("zh-HK")
        var state = WatchSyncState()
        state.mode = scene == "rest" ? .rest : .exercise
        state.exerciseName = zh ? (hant ? "彎舉（啞鈴）" : "弯举（哑铃）") : ar ? "ثني الذراع (دمبل)" : de ? "Bizeps-Curl (Kurzhantel)" : "Bicep Curl (Dumbbell)"
        state.setN = 2
        state.setTotal = 3
        state.weightUnit = "kg"
        state.stepID = "one"
        state.workoutSessionID = "preview"
        state.context = "preview"
        state.sentAt = now
        state.doneSets = 1
        state.totalSets = 9
        state.canUndo = true
        state.restDuration = 90
        if scene == "timed" {
            state.manualConfirm = false
            state.reps = nil
            state.weight = nil
            state.expectsWeight = false
            state.paused = true
            state.pausedRemaining = 45
            state.detail = "45s"
        } else {
            state.manualConfirm = true
            state.reps = 8
            state.weight = 20
            state.expectsWeight = true
            state.paused = true
            state.pausedRemaining = 75
        }
        if let exercise = environment["MASSO_WATCH_MARKETING_EXERCISE"] {
            state.exerciseName = marketingName(exercise, language: language) ?? state.exerciseName
            if let reps = Int(environment["MASSO_WATCH_MARKETING_REPS"] ?? "") { state.reps = reps }
            if let weight = Double(environment["MASSO_WATCH_MARKETING_WEIGHT"] ?? "") { state.weight = weight }
            if let set = Int(environment["MASSO_WATCH_MARKETING_SET"] ?? "") {
                state.setN = set
                state.doneSets = max(0, set - 1)
            }
        }
        if let name = environment["MASSO_WATCH_PREVIEW_NAME"], !name.isEmpty {
            state.exerciseName = name == "long" ? longExerciseName : name
        }
        state.rows = [
            WatchExerciseRow(id: "one", name: state.exerciseName, detail: "", completed: 1, total: 3),
            WatchExerciseRow(id: "two", name: zh ? (hant ? "上斜臥推（啞鈴）" : "上斜卧推（哑铃）") : ar ? "ضغط مائل (دمبل)" : "Incline Press (Dumbbell)", detail: "", completed: 0, total: 3),
            WatchExerciseRow(id: "three", name: zh ? (hant ? "伏地挺身" : "俯卧撑") : ar ? "تمرين الضغط" : "Push Up", detail: "", completed: 0, total: 3)
        ]
        return Snapshot(scene: scene, state: state, heart: heartSample(environment: environment, now: now), textSizeComesFromSystemSettings: true)
    }

    /// `1` publishes a sample. `0`, a blank value, or a missing key publishes none.
    static func heartSample(environment: [String: String], now: Date) -> HeartSample? {
        guard environment["MASSO_WATCH_MARKETING_HEART"] == "1" else { return nil }
        let bpm = Int(environment["MASSO_WATCH_MARKETING_BPM"] ?? "") ?? 128
        guard bpm > 0 else { return nil }
        return HeartSample(bpm: bpm, date: now)
    }

    /// Names as the phone renders the same exercise, so a capture pairing both devices
    /// reads as one moment. Only the exercises used by marketing captures need entries.
    static func marketingName(_ id: String, language: String) -> String? {
        guard id == "bench_press_machine" else { return nil }
        if language.hasPrefix("zh-Hant") || language.hasPrefix("zh-TW") || language.hasPrefix("zh-HK") {
            return "推胸（器械）"
        }
        if language.hasPrefix("zh") { return "推胸（器械）" }
        if language.hasPrefix("ja") { return "チェストプレス (マシン · 機械)" }
        if language.hasPrefix("ko") { return "가슴 압박 (머신)" }
        if language.hasPrefix("es") { return "Chest Press (Máquina)" }
        if language.hasPrefix("fr") { return "Presse thoracique (Machine)" }
        if language.hasPrefix("de") { return "Brustpresse (Maschine)" }
        if language.hasPrefix("it") { return "Chest Press (Macchina)" }
        if language.hasPrefix("pt-BR") { return "Prensa do tórax (Máquina)" }
        if language.hasPrefix("ru") { return "Чест-пресс (Тренажёр · машина)" }
        if language.hasPrefix("ar") { return "Chest Press (جهاز)" }
        return "Chest Press (Machine)"
    }
}
