import Foundation

/// A suggestion is a planned target, never evidence that a set was performed.
struct ExerciseParameterSuggestion: Codable, Hashable, Sendable {
    enum Source: String, Codable, Sendable {
        case history, preference, userInput, shared, crossExercise, personalHistory, roughEstimate, fullBodyRough
    }
    let value: Double
    let source: Source
    var exerciseID: String?
    var recordID: String?
    var recordedAt: Date?
    var ruleID: String? = nil
    var isCrossExerciseEstimate: Bool {
        source == .crossExercise || source == .personalHistory || source == .roughEstimate || source == .fullBodyRough
    }
}

// 训练计划的一个步骤 (= web 端 PlanStep)
struct PlanStep: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var exerciseId: String
    var sets: Int = 1
    var reps: Int?
    var weight: Double?
    /// 逐组覆盖 (#3) — 用户在训练中开"每组不同重量"后存. nil 数组 = 全组用统一 reps/weight;
    /// 数组里某项 nil = 该组回退统一值. 长度通常 == sets (短了/长了都按 index 安全取).
    var setReps: [Int?]? = nil
    var setWeights: [Double?]? = nil
    /// 逐组时长覆盖 (计时类动作 — 平板支撑等). 用户训练中途改过某组时长后存. 语义同 setReps/setWeights:
    /// nil 数组 = 全组用统一 duration; 数组里某项 nil = 该组回退 duration. Codable 默认 nil → 旧数据/旧 QR 兼容.
    var setDurations: [Int?]? = nil
    /// 有氧 / 灵活性段的时长 (秒); strength 则为 nil
    var duration: Int?
    /// 组间休息 (秒)
    var restBetweenSets: Int = 90
    /// 步骤之间额外的休息 (秒); 默认 0
    var rest: Int = 0

    /// Set when the user picks an implement this family has no concrete member for.
    /// Nil uses the member selected by `exerciseId`. Old plans omit the key.
    var equipmentOverride: String? = nil

    /// Optional provenance: legacy values stay explicit/unknown; never infer their origin.
    var parameterSuggestions: [String: ExerciseParameterSuggestion]? = nil
    var prescribedRepRange: ClosedRange<Int>? = nil
    var targetRIR: ClosedRange<Int>? = nil
    var targetRepSeconds: Double? = nil

    /// An explicit change to the rep target takes precedence over the generated range.
    var repRange: ClosedRange<Int>? {
        guard let range = prescribedRepRange, reps == range.lowerBound,
              setReps?.contains(where: { $0 != nil }) != true else { return nil }
        return range
    }

    var repsLabel: String? {
        if let range = repRange { return "\(range.lowerBound)–\(range.upperBound)" }
        return reps.map(String.init)
    }

    var effortLabel: String? {
        targetRIR.map {
            String(format: NSLocalizedString("%d–%d reps in reserve", comment: "Working set effort target"),
                   $0.lowerBound, $0.upperBound)
        }
    }

    func isSuggested(_ parameter: String) -> Bool {
        guard let suggestion = parameterSuggestions?[parameter] else { return false }
        switch parameter {
        case "sets": return suggestion.value == Double(sets)
        case "reps": return suggestion.value == reps.map(Double.init) && setReps?.contains(where: { $0 != nil }) != true
        case "weight": return suggestion.value == weight && setWeights?.contains(where: { $0 != nil }) != true
        case "duration": return suggestion.value == duration.map(Double.init) && setDurations?.contains(where: { $0 != nil }) != true
        default: return false
        }
    }

    mutating func confirmParameter(_ parameter: String) {
        parameterSuggestions?.removeValue(forKey: parameter)
        if parameterSuggestions?.isEmpty == true { parameterSuggestions = nil }
    }

    mutating func markSuggested(_ parameter: String, value: Double, source: ExerciseParameterSuggestion.Source,
                                exerciseID: String? = nil, recordID: String? = nil, recordedAt: Date? = nil, ruleID: String? = nil) {
        if parameterSuggestions == nil { parameterSuggestions = [:] }
        parameterSuggestions?[parameter] = .init(value: value, source: source, exerciseID: exerciseID,
                                                recordID: recordID, recordedAt: recordedAt, ruleID: ruleID)
    }

    /// 第 n 组 (1-based) 的目标 reps — 有逐组覆盖用它, 否则回退统一 reps.
    func repsForSet(_ n: Int) -> Int? {
        if let arr = setReps, arr.indices.contains(n - 1), let v = arr[n - 1] { return v }
        return reps
    }
    /// 第 n 组 (1-based) 的目标 weight — 有逐组覆盖用它, 否则回退统一 weight.
    func weightForSet(_ n: Int) -> Double? {
        if let arr = setWeights, arr.indices.contains(n - 1), let v = arr[n - 1] { return v }
        return weight
    }
    /// 第 n 组 (1-based) 的目标 duration (秒) — 有逐组覆盖用它, 否则回退统一 duration.
    func durationForSet(_ n: Int) -> Int? {
        if let arr = setDurations, arr.indices.contains(n - 1), let v = arr[n - 1] { return v }
        return duration
    }
    /// 是否启用了逐组不同 (任一 set 数组非空).
    var hasPerSetOverrides: Bool {
        (setReps?.isEmpty == false) || (setWeights?.isEmpty == false) || (setDurations?.isEmpty == false)
    }

    /// One shared reps, weight, and duration, taken from `anchorSet` (1-based, default the first set).
    /// Per-set arrays are cleared. A step that is already shared is returned unchanged.
    func forcingUniformParameters(anchorSet: Int = 1) -> PlanStep {
        var copy = self
        let count = max(sets, 1)
        let n = min(max(anchorSet, 1), count)
        let resolvedReps = repsForSet(n)
        let resolvedWeight = weightForSet(n)
        let resolvedDuration = durationForSet(n)
        if resolvedReps != reps || setReps?.contains(where: { $0 != nil }) == true {
            copy.confirmParameter("reps")
        }
        if resolvedWeight != weight || setWeights?.contains(where: { $0 != nil }) == true {
            copy.confirmParameter("weight")
        }
        if resolvedDuration != duration || setDurations?.contains(where: { $0 != nil }) == true {
            copy.confirmParameter("duration")
        }
        copy.reps = resolvedReps
        copy.weight = resolvedWeight
        copy.duration = resolvedDuration
        copy.setReps = nil
        copy.setWeights = nil
        copy.setDurations = nil
        return copy
    }
}

// 训练计划 (= web 端 Plan)
/// 一条 routine 的来源 — 决定列表里挂 AI / Classics 标签.
enum PlanSource: String, Codable, Hashable, Sendable {
    case custom    // 用户自建 / 系统推荐种子 — 不挂标签
    case ai        // AI 生成
    case classics  // 从 Classics(经典模板)采纳
    /// **本地规则生成** — AI 够不到时由内置模板 + LocalRoutineRules 拼出来的.
    /// 单独一档而不是并进 .custom: 用户在 Coach 里明明是让 AI 生成, 结果拿到的不是 AI 的东西,
    /// 必须让他看得出来 —— 否则跟他自己手建的 routine 长得一模一样, 等于默默糊弄.
    case builtIn
}

/// 一条"生成依据" —— 用户提过、并且**已经被强制执行**的约束.
/// label 在生成那一刻就本地化好并存下来: 计划是历史记录, 事后换语言不该改写当时的凭据.
struct PlanConstraint: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case equipment     // 只用哑铃 / 徒手
        case duration      // 45 分钟以内
        case avoid         // 不练腿 (含伤病规避)
        case focus         // 多练胸
        case coverage      // 覆盖 N 个主要肌群 / 点名的肌群
        case unmet         // 器械、伤病或时长让覆盖无法完成
    }
    let kind: Kind
    /// 机器可读值 (equipment=EquipmentCategory.rawValue / duration=分钟数 / avoid|focus=MuscleGroup.rawValue)
    let value: String
    /// 展示用短语, e.g. "Dumbbells only" / "45 min cap" / "No legs"
    let label: String

    var id: String { "\(kind.rawValue):\(value)" }

    var icon: String {
        switch kind {
        case .equipment: return "dumbbell"
        case .duration:  return "clock"
        case .avoid:     return "hand.raised"
        case .focus:     return "target"
        case .coverage:  return "square.grid.3x3"
        case .unmet:     return "exclamationmark.triangle"
        }
    }
}

struct Plan: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var name: String
    var steps: [PlanStep]
    var createdAt: Date
    var updatedAt: Date
    /// 是否为系统自动生成 (推荐计划 / 自由训练即时合成的)
    var autoGenerated: Bool = false
    var lastUsedAt: Date?
    /// 来源 (AI / Classics / 自建). optional + nil: 旧数据缺这个 key 也能解码 (跟 SetRecord.planName 同套路).
    var source: PlanSource? = nil
    /// AI 生成时 LLM 给出的一句话理由 (为什么这么排) — 露在卡片上, 让用户一眼看出"这是真 AI". 仅 .ai 计划有.
    var rationale: String? = nil

    /// 生成这份计划时用户提的约束 (只有哑铃 / 45 分钟 / 不练腿 …) —— **契约**, 不是装饰.
    ///
    /// 为什么要存进 Plan: 竞品调研里 6 个不同开发商的用户在骂同一件事 —— "我明明填了器械/伤病,
    /// 它生成的还是用我没有的机器"。空白不在"能不能表达", 在"表达完到底算不算数"。
    /// 所以这里做两件事: ① 生成后**硬过滤**一遍 (见 LocalRoutineRules.apply);
    /// ② 把当时依据的约束钉在计划上给用户看见 —— 他能自己核对 app 有没有说到做到.
    ///
    /// ⚠️ 必须 Optional: Plan 会整体落盘, Swift 合成的 Codable 对**缺失的 key 直接抛错**,
    ///    老用户的存档里没有这个字段 (跟 Session.completionOrder / Plan.source 同一个坑).
    var constraints: [PlanConstraint]? = nil
    /// Exact screenshot exercise identities survive saving and default-version projection.
    var preservesExerciseVariants: Bool? = nil
    /// Direct working sets across the generated week, captured when the routine was generated.
    var weeklyHardSets: [MuscleGroup: Int]? = nil

    var unmetWeeklyVolume: [PlanConstraint] {
        (constraints ?? []).filter { $0.kind == .unmet && $0.value.hasPrefix("weekly-volume-") }
    }

    /// 解析后的来源: 有显式 source 用它; 否则按 id 前缀兜底 (旧数据 / savePlan 重 id 前的); 都不命中 → custom.
    var resolvedSource: PlanSource {
        if let source { return source }
        if id.hasPrefix("plan-ai-") { return .ai }
        if id.hasPrefix("plan-community-") { return .classics }
        return .custom
    }
}

/// Explicit confirmation of an already completed standardized bench-press 6RM.
/// Snapshot matching prevents later numeric corrections from silently changing the evidence.
struct SixRMReference: Codable, Hashable, Sendable {
    let kilograms: Double
    var protocolID = "bench-press-6rm-2013-v1"
}

// 历史记录 (= web 端 SetRecord)
struct SetRecord: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var exerciseId: String
    let exerciseName: String
    let category: ExerciseCategory
    var weight: Double?
    var reps: Int?
    var duration: Int?
    let performedAt: Date
    var planId: String?
    /// 落库时的 plan 名快照 — plan 之后被删, 历史卡名不再退化成"自由训练".
    /// optional + 默认 nil: 旧记录缺这个 key 也能解码 (沿用原 fallback 链).
    var planName: String? = nil
    var workoutSessionID: String? = nil
    var stepID: String? = nil
    var setNumber: Int? = nil
    var activeIntervals: [WorkoutActiveInterval]? = nil
    var restBeforeSeconds: Double? = nil
    var sixRMReference: SixRMReference? = nil
    /// Implement the user picked when it is not the concrete member's own equipment.
    /// Nil on older records, which stay on that member's family + equipment series.
    var equipmentOverride: String? = nil
    /// True only when this completed load was a real entry, not an unconfirmed estimate.
    var manualLoad: Bool? = nil
    /// Camera-coaching clip for this set, relative to Documents. Nil when the set was not recorded.
    /// The file is the camera only; the player UI is not burned in. Missing on older records.
    var coachingVideoRelativePath: String? = nil
    /// Whole-session camera files, in recording order. The same list is stored on each set of that session.
    var coachingSessionVideoPaths: [String]? = nil
    /// Planner output for that session video. Empty means play the saved files in full.
    var coachingSessionCut: [CoachingCutClip]? = nil
    var hasConfirmedSixRM: Bool {
        sixRMReference?.protocolID == "bench-press-6rm-2013-v1" && reps == 6
            && weight == sixRMReference?.kilograms && (weight ?? 0) > 0
    }
    var activeSeconds: Double? { activeIntervals.map { $0.reduce(0) { $0 + $1.seconds } } }
}

/// Observed App playback intervals, never inferred time under muscular tension.
struct WorkoutActiveInterval: Codable, Hashable, Sendable {
    let start: Date
    let end: Date
    var seconds: Double { max(0, end.timeIntervalSince(start)) }
}

struct WorkoutSetTiming: Codable, Hashable, Sendable {
    var intervals: [WorkoutActiveInterval] = []
    var openSince: Date?
    var completeCoverage = true
    mutating func open(at date: Date) { if openSince == nil { openSince = date } }
    mutating func close(at date: Date) {
        if let start = openSince, date > start { intervals.append(.init(start: start, end: date)) }
        openSince = nil
    }
    func measuredIntervals(at date: Date) -> [WorkoutActiveInterval] {
        var copy = self; copy.close(at: date); return copy.intervals
    }
}

/// Set-aligned report built from exact completed-record IDs; old records remain valid.
struct WorkoutTimelineReport {
    let records: [SetRecord]
    var measuredSets: [SetRecord] { records.filter { $0.activeIntervals != nil } }
    var activeSeconds: Double? {
        let values = records.compactMap(\.activeSeconds)
        return values.isEmpty ? nil : values.reduce(0, +)
    }
    var restSeconds: Double? {
        let values = records.compactMap(\.restBeforeSeconds)
        return values.isEmpty ? nil : values.reduce(0, +)
    }
    var volumeKg: Double? {
        let values = records.compactMap { record -> Double? in
            guard let weight = record.weight, weight >= 0, let reps = record.reps, reps > 0 else { return nil }
            return weight * Double(reps)
        }
        return values.isEmpty ? nil : values.reduce(0, +)
    }
    /// Contains ordinary workout data only. HealthKit heart-rate data stays local.
    var coachEvidence: String {
        let duration = activeSeconds.map { String(Int($0.rounded())) } ?? "unavailable"
        let rest = restSeconds.map { String(Int($0.rounded())) } ?? "unavailable"
        return "Workout evidence: \(records.count) completed sets, tracked active seconds \(duration) (\(measuredSets.count) measured sets), recorded rest seconds \(rest). Tracked App time is not time under tension. Missing timing is unknown."
    }
}

/// Consecutive occurrences stay separate, even when the same exercise appears twice.
struct WorkoutReportExerciseBlock: Identifiable {
    let records: [SetRecord]
    var id: String { records[0].id }
    var exerciseId: String { records[0].exerciseId }
    var start: Date? { records.flatMap { $0.activeIntervals ?? [] }.map(\.start).min() }
    var end: Date? { records.flatMap { $0.activeIntervals ?? [] }.map(\.end).max() }
    var trackedSeconds: Double? {
        let values = records.compactMap(\.activeSeconds)
        return values.isEmpty ? nil : values.reduce(0, +)
    }
    var hasMissingTiming: Bool { records.contains { $0.activeIntervals == nil } }

    static func group(_ records: [SetRecord]) -> [WorkoutReportExerciseBlock] {
        var groups: [[SetRecord]] = []
        for record in records.sorted(by: { $0.performedAt < $1.performedAt }) {
            if let last = groups.last?.last,
               last.exerciseId == record.exerciseId,
               last.workoutSessionID == record.workoutSessionID,
               last.stepID == record.stepID {
                groups[groups.count - 1].append(record)
            } else { groups.append([record]) }
        }
        return groups.map { WorkoutReportExerciseBlock(records: $0) }
    }

    static func totalsByExercise(_ records: [SetRecord]) -> [WorkoutReportExerciseBlock] {
        var positions: [String: Int] = [:]
        var groups: [[SetRecord]] = []
        for record in records.sorted(by: { $0.performedAt < $1.performedAt }) {
            if let index = positions[record.exerciseId] { groups[index].append(record) }
            else { positions[record.exerciseId] = groups.count; groups.append([record]) }
        }
        return groups.map { WorkoutReportExerciseBlock(records: $0) }
    }
}
