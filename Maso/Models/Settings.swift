import Foundation

enum TrainingEnvironment: String, CaseIterable, Codable, Sendable, Identifiable {
    case gym, home, bodyweight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .gym: NSLocalizedString("Gym", comment: "training environment")
        case .home: NSLocalizedString("Home", comment: "training environment")
        case .bodyweight: NSLocalizedString("Bodyweight", comment: "training environment")
        }
    }

    /// An explicit one-off equipment request may override the saved environment.
    static func forEquipmentOverride(_ categories: [String], current: Self?) -> Self? {
        guard current == .home || current == .bodyweight else { return current }
        let portable: Set<String> = ["dumbbell", "bands", "kettlebell", "barbell", "pullupBar"]
        return Set(categories).isSubset(of: portable) ? .home : .gym
    }
}

/// Explicit home capabilities, rather than assuming a gym's benches and attachments.
enum HomeTrainingEquipment: String, CaseIterable, Sendable, Identifiable {
    case dumbbell, bands, kettlebell
    case pullupBar = "pull_up_bar"
    case flatBench = "bench_flat"
    case adjustableBench = "adjustable_bench"
    case barbell
    case rack = "squat_rack"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dumbbell: EquipmentCategory.dumbbell.displayName
        case .bands: EquipmentCategory.bands.displayName
        case .kettlebell: EquipmentCategory.kettlebell.displayName
        case .barbell: EquipmentCategory.barbell.displayName
        case .pullupBar: NSLocalizedString("Pull-up bar", comment: "home equipment")
        case .adjustableBench: NSLocalizedString("Adjustable bench", comment: "home equipment")
        default: Exercise.equipmentDisplayName(for: rawValue)
        }
    }
    var promptName: String {
        switch self {
        case .dumbbell: "dumbbells"
        case .bands: "resistance bands"
        case .kettlebell: "kettlebells"
        case .pullupBar: "pull-up bar (not dip bars or rings)"
        case .flatBench: "flat bench (no incline/decline)"
        case .adjustableBench: "adjustable bench (flat/incline, no decline assumed)"
        case .barbell: "straight barbell and plates (no rack assumed)"
        case .rack: "squat rack"
        }
    }
    func provides(_ raw: String) -> Bool {
        switch self {
        case .dumbbell: ["dumbbell", "dumbbells"].contains(raw)
        case .bands: ["band", "bands", "resistance_band"].contains(raw)
        case .kettlebell: ["kettlebell", "kettlebells"].contains(raw)
        case .pullupBar: raw == "pull_up_bar"
        case .flatBench: ["bench", "bench_flat"].contains(raw)
        case .adjustableBench: ["bench", "bench_flat", "bench_incline"].contains(raw)
        case .barbell: ["barbell", "barbells", "weight_plate", "plates"].contains(raw)
        case .rack: ["rack", "power_rack", "squat_rack"].contains(raw)
        }
    }
}

/// Shared editing state; switching environment retains the user's home selection.
struct TrainingEquipmentDraft: Equatable {
    var environment: TrainingEnvironment? = .gym
    var homeEquipment: Set<HomeTrainingEquipment> = []
    var gymEquipment: Set<String> = []

    init() {}
    init(settings: UserSettings) {
        environment = settings.trainingEnvironment
        homeEquipment = Set((settings.homeEquipment ?? (environment == .home ? settings.availableEquipment : []))
            .compactMap(HomeTrainingEquipment.init(rawValue:)))
        gymEquipment = Set(settings.gymEquipment ?? (environment == .home || environment == .bodyweight ? [] : settings.availableEquipment))
    }
    var displayedEnvironment: TrainingEnvironment {
        environment ?? (gymEquipment == ["bodyweight"] ? .bodyweight : .gym)
    }
    var availableEquipment: [String] {
        switch environment {
        case .home: homeEquipment.isEmpty ? ["bodyweight"] : HomeTrainingEquipment.allCases.filter(homeEquipment.contains).map(\.rawValue)
        case .bodyweight: ["bodyweight"]
        case .gym, nil: gymEquipment.sorted()
        }
    }
    mutating func select(_ value: TrainingEnvironment) {
        environment = value
        if value == .gym, gymEquipment == ["bodyweight"] { gymEquipment = [] }
    }
    func apply(to settings: inout UserSettings) {
        settings.trainingEnvironment = environment
        settings.homeEquipment = HomeTrainingEquipment.allCases.filter(homeEquipment.contains).map(\.rawValue)
        settings.gymEquipment = gymEquipment.sorted()
        settings.availableEquipment = availableEquipment
    }
}

/// Shared choices for first-run onboarding and later training preferences.
enum TrainingSessionLength {
    static let options = [30, 45, 60, 90]
    static let defaultMinutes = 45

    // Keep an existing custom/legacy value selectable without migrating the profile.
    static func options(including savedMinutes: Int?) -> [Int] {
        guard let savedMinutes, savedMinutes > 0, !options.contains(savedMinutes) else { return options }
        return (options + [savedMinutes]).sorted()
    }

    /// A template size budget, not a promise of elapsed workout time.
    static func exerciseLimit(for minutes: Int) -> Int {
        switch minutes {
        case ...30: 3
        case ...45: 4
        case ...60: 6
        default: 8
        }
    }
}

/// Shared ISO weekday arrangement for count edits; never inferred as workout history.
enum TrainingWeekSchedule {
    static func automatic(days: Int) -> [Int] {
        switch min(7, max(1, days)) {
        case 1: [1]
        case 2: [2, 5]
        case 3: [1, 3, 5]
        case 4: [1, 2, 4, 6]
        case 5: [1, 2, 4, 5, 6]
        case 6: [1, 2, 3, 4, 5, 6]
        default: Array(1...7)
        }
    }
}

/// 上线开关.
enum MasoFlags {
    /// Apple subscriptions are the current purchase route in all storefronts.
    static let iapEnabled = true
    /// Legacy checkout is no longer offered; existing licenses remain validatable.
    static let externalPaywallEnabled = false

    /// 美区 storefront 的 ISO 3166-1 alpha-3 码 (StoreKit Storefront.countryCode).
    static let usStorefrontCode = "USA"
    /// 产品分析编译期总开关. true → 事件按门控 (用户 opt-out / showcase) 缓冲到本地;
    /// Phase 0 默认 NoOpSink, 不离开设备. false → track() 全静默 (彻底关).
    static let analyticsEnabled = true
}

enum WeightUnit: String, Codable, Sendable { case kg, lb }

/// Why the current display unit is what it is. Missing on profiles saved before
/// this field means the stored unit is already theirs and must not be replaced.
enum WeightUnitDefaultOrigin: String, Codable, Sendable {
    case pending, ip, device, manual
}

extension WeightUnit {
    /// 显示用单位标签.
    var label: String { self == .kg ? "kg" : "lb" }
    static let lbPerKg: Double = 2.2046226218
    /// canonical kg → 当前单位数值 (显示 / 编辑用). 全 app 重量 canonical 存 kg.
    func fromKg(_ kg: Double) -> Double { self == .kg ? kg : kg * Self.lbPerKg }
    /// 当前单位数值 → canonical kg (存储用).
    func toKg(_ v: Double) -> Double { self == .kg ? v : v / Self.lbPerKg }
    /// 训练负重步进增量 (kg 2.5 / lb 5).
    var weightStep: Double { self == .kg ? 2.5 : 5 }
    /// 体重步进增量 (kg 1 / lb 2).
    var bodyWeightStep: Double { self == .kg ? 1 : 2 }
    /// 训练负重上限 (canonical 500kg ≈ 1100lb).
    var weightMax: Double { self == .kg ? 500 : 1100 }
}

/// 全局当前重量单位 — 显示 helper (weightLabel) 读它, 免在几十个子视图里穿线传 unit.
/// RootView 在 settings.weightUnit 变化时 (含首帧) 更新; 仅 UI 线程读写.
enum WeightUnitProvider {
    /// 只在主线程读写 (RootView 更新 / 显示 helper 读), 用 nonisolated(unsafe) 让自由函数 helper 也能读.
    nonisolated(unsafe) static var current: WeightUnit = .kg
}
enum DistanceUnit: String, Codable, Sendable { case km, mi }
enum Gender: String, Codable, Sendable { case male, female, other }
enum ProgramStyle: String, Codable, Sendable { case fullBody = "full-body", balanced, split }

/// 一周从哪天开始 — 影响日历 / 本周 stats / 周分组所有 calendar 计算.
/// 默认 .system, 跟随用户 iOS 系统 locale (US/JP 默认周日 = 1, 中欧大陆默认周一 = 2).
/// 用户可在 Settings 显式 override.
enum WeekStartDay: String, Codable, Sendable, CaseIterable {
    case system   // 跟随 iOS 系统 locale
    case sunday
    case monday

    /// 解析成 Calendar.firstWeekday 兼容的 Int (1 = Sunday, 2 = Monday, etc.)
    /// .system 时返回 nil — caller 用 Calendar.current 默认值.
    var resolvedFirstWeekday: Int? {
        switch self {
        case .system: return nil
        case .sunday: return 1
        case .monday: return 2
        }
    }

    /// 给 UI 显示的名字 (英文 — Localizable.strings 走 LocalizedStringKey 查表).
    var displayName: String {
        switch self {
        case .system: return "System default"
        case .sunday: return "Sunday"
        case .monday: return "Monday"
        }
    }
}

// 订阅相关
enum SubscriptionTier: String, Codable, Sendable {
    case monthly, yearly, lifetime
}

struct ProSubscription: Codable, Sendable, Equatable {
    let tier: SubscriptionTier
    let startedAt: Date
    /// nil = lifetime (没有结束日)
    let renewsAt: Date?
}

extension SubscriptionTier: Equatable {}

// 用户设置 — 跟 web 端的 Settings 1:1 对齐
struct UserSettings: Codable, Sendable {
    /// Explicit completions; nil marks profiles that predate completion tracking.
    var workoutCompletions: [WorkoutCompletion]? = nil
    /// Optional for backward-compatible decoding of existing profiles.
    var sleepRecords: [String: Double]? = nil
    var sleepStageRecords: [String: SleepStagesRecord]? = nil
    var mealCheckIns: [MealCheckIn]? = nil
    var wellnessGoals: [String: DailyWellnessGoal]? = nil
    var showCalendarRecovery: Bool? = nil
    var dietEnabled: Bool? = nil
    var sleepEnabled: Bool? = nil
    var sleepPreferences: SleepPreferences? = nil
    var dietPreferences: DietPreferences? = nil
    var dailyDietPlan: DailyDietPlan? = nil
    var weightUnit: WeightUnit = .kg
    /// New installs start pending. A missing key decodes as nil and stays locked.
    var weightUnitOrigin: String? = WeightUnitDefaultOrigin.pending.rawValue
    /// Per-exercise inputs; legacy values and insertion order remain stored for compatibility.
    var exerciseWeightInputs: [String: Double]? = nil
    var loadProgression: LoadProgressionPreferences? = nil
    var exerciseWeightInputOrder: [String]? = nil
    /// Legacy inputs may include auto-seeded values. Only new explicit edits earn this marker.
    var confirmedExerciseWeightInputIDs: [String]? = nil
    /// Latest real 3-set anchor for the approved full-body rough table. Nil on older profiles.
    var fullBodyLoadAnchor: FullBodyLoadAnchor? = nil
    var distanceUnit: DistanceUnit = .km
    /// Optional for older profiles; ordinary browsing folds specialist versions by default.
    var hideRareVariants: Bool? = nil
    var hidesRareVariants: Bool { hideRareVariants ?? true }
    var defaultRestSeconds: Int = 90
    /// 动作之间的休息 (秒) — Plan 内 step 之间默认插入的过渡 rest
    /// 跟 defaultRestSeconds (同动作组间) 分开, 因为换动作往往需要更长时间走位 / 调器械
    var defaultBetweenExerciseRestSeconds: Int = 120
    var hapticOnSetComplete: Bool = true
    var language: String = "zh-Hans"
    var sleepGoalHours: Int = 8

    var onboardingCompleted: Bool = false
    /// Optional for older saved settings; first-run offer is for fresh installs.
    var hasSeenWelcomePaywall: Bool? = nil
    /// Armed only when the new-user onboarding finishes; nil preserves older profiles.
    var coachIntroTipPending: Bool? = nil
    var firstHomeMuscleIntroPending: Bool? = nil
    var coachBodyPhotoTipSeen: Bool? = nil
    /// Consumed only when the shared weight-source explanation first appears.
    var hasSeenWeightEstimateExplanation: Bool? = nil
    /// Missing on older profiles. Off until the user turns it on.
    var preferPerformedExercises: Bool? = nil
    var prefersPerformedExercises: Bool { preferPerformedExercises ?? false }
    var weeklyTrainingDays: Int = 3 {
        didSet {
            if oldValue != weeklyTrainingDays, trainingWeekdays != nil {
                trainingWeekdays = TrainingWeekSchedule.automatic(days: weeklyTrainingDays)
            }
        }
    }
    /// Optional for old profiles. ISO weekday numbers: Monday = 1, Sunday = 7.
    var trainingWeekdays: [Int]? = nil
    var recommendedPlanIds: [String] = []
    var programStyle: ProgramStyle = .fullBody

    /// 用户希望加强的肌群 (优先 2x / week)
    var wantStrengthen: [MuscleGroup] = []
    /// 用户希望维持的肌群 (优先 1x / week)
    var wantMaintain: [MuscleGroup] = []

    var gender: Gender?
    var age: Int?
    var weight: Double?
    var heightCentimeters: Double? = nil
    var bodyActivityHealth: BodyActivityHealthState? = nil
    var workoutHeartRateEnabled: Bool? = nil
    var workoutHeartRateShowCard: Bool? = nil
    var workoutHeartRateAssistEnabled: Bool? = nil
    /// Automatic actions require a separate opt-in from the earlier suggestion-only experiment.
    var workoutHeartRateAutomaticEnabled: Bool? = nil
    var workoutHeartRateLimit: Int? = nil
    /// nil preserves existing profiles: a saved limit is manual; no limit uses the recommendation.
    var workoutHeartRateUseRecommendation: Bool? = nil

    /// 教练记忆 (Coaching Memory) — 用户用自然语言写下的长期训练偏好 / 限制
    /// (e.g. "肩膀有伤,别过顶" / "偏好哑铃" / "想练线条"). 纯自由文本, 每次生成 routine
    /// 时注进 prompt 让 AI 持续个性化. 来源两处: ① AI 对话框发送时自动 append; ② 训练偏好
    /// sheet 里可直接读 / 改 / 清的多行编辑器. Codable 默认空串 → 老数据安全解码.
    var coachMemory: String = ""

    /// Pro 订阅状态 (旧 StoreKit 路径) — nil = free 用户. externalPaywallEnabled=true 时 isPro 不读它.
    var proSubscription: ProSubscription? = nil

    // MARK: - 外部付费 (Polar) 状态 — 都是可携带凭证/缓存, 持久化以支持离线 + 换设备恢复.
    /// 用户输入/深链带回的 Polar license key (激活凭证). nil = 从没激活过.
    var polarLicenseKey: String? = nil
    /// 最近一次 Worker 校验结果 (active). isPro 在美区读它.
    var polarProActive: Bool = false
    /// 订阅到期时间 (Polar 返回). 过期硬闸: 到点即使没重校验也判 not pro.
    var polarExpiresAt: Date? = nil
    /// 最近一次成功校验时间 — 离线宽限判断用 (网络挂了保留上次状态).
    var polarValidatedAt: Date? = nil
    /// 当前 App Store storefront 国家码 (StoreKit alpha-3, US="USA"). nil = 未解析.
    /// 只有 == "USA" 才进付费判定; 其他区/未知 → 免费全解锁.
    var appStoreCountry: String? = nil

    // Legacy daily counters remain decodable; per-request reminders replace the cap.
    var aiCoachDay: Date = .distantPast
    var aiCoachCountToday: Int = 0

    /// ⚠️ 调试专用解锁 Pro — 仅 Debug 包里 Settings 的 "Debug" 开关能置位, 且 isPro 也仅在
    /// #if DEBUG 下读它. Release/上架包既无 UI 可写、isPro 又不读 → 永远 false, 零影响
    /// (字段本身保留只为 Codable 跨 Debug/Release 兼容). 测 Pro 功能用, 上线 archive 自动剔除逻辑.
    var debugProUnlock: Bool = false

    /// ⚠️ 调试专用 — 强制把 storefront 当美区 (appStoreCountry="USA"), 让非美区 Apple ID 也能
    /// 在真机上预览/测美区付费墙 + 激活流程. 仅 refreshStorefrontCountry 在 #if DEBUG 下读它.
    /// Release/上架包既无 UI 可写又不读 → 零影响. (测付费墙时把 debugProUnlock 关掉才看得到墙.)
    var debugForceUSStorefront: Bool = false

    /// Cached entitlements are revalidated on launch/foreground. An expired
    /// subscription or stale legacy license never unlocks merely because it exists.
    var isPro: Bool {
        #if DEBUG
        if debugProUnlock { return true }
        #endif
        if !MasoFlags.iapEnabled && !MasoFlags.externalPaywallEnabled { return true }
        if let subscription = proSubscription,
           subscription.tier == .lifetime || (subscription.renewsAt.map { $0 > Date() } ?? false) {
            return true
        }
        if hasActiveLegacyPro { return true }
        return false
    }

    var hasActiveLegacyPro: Bool {
        guard polarProActive, let validatedAt = polarValidatedAt,
              Date().timeIntervalSince(validatedAt) < PolarEntitlement.offlineGrace,
              polarExpiresAt.map({ $0 > Date() }) ?? true else { return false }
        return true
    }

    var showProUpsell: Bool {
        (MasoFlags.iapEnabled || MasoFlags.externalPaywallEnabled) && !isPro
    }

    /// Apple Fitness (HealthKit) 同步开关.
    /// 用户在 Settings 主动打开 → 触发 HealthKit 授权对话框 → 已存训练补写 + 之后每次完成都写.
    /// 默认 false — 不能未经允许就写入用户健康数据.
    var healthKitSyncEnabled: Bool = false
    /// Reading is opt-in and independent from writing Masso workouts to Health.
    var externalWorkoutImportEnabled: Bool? = nil
    var externalWorkouts: [ExternalWorkout]? = nil
    var deletedExternalWorkoutIDs: [String]? = nil

    /// 已经成功写到 HealthKit 的 session id 集合 (sessionId = "planId|day" 格式或自由组).
    /// 避免同一次训练重复 push.
    var healthKitSyncedSessionIds: Set<String> = []

    /// 是否已经请求过 App Store 评分 — 只在用户练到一定次数后请求一次 (iOS 自身也会限频, 每年至多 3 次).
    var hasRequestedReview: Bool = false

    /// 召回提醒开关 — 默认开 (opt-out). 语义仍是"停训后的恢复窗口轻推一次", 全本地不打扰;
    /// 通知权限不在冷启动要, 而是在首个训练完成的正向时刻软问一次 (见 shouldOfferReminderPrompt +
    /// PlanPlayerScreen 软提示) —— 提醒本来在第一次训练前也无意义. 用户可随时在 Settings 关掉.
    var workoutRemindersEnabled: Bool = true
    var mealRemindersEnabled: Bool? = nil

    /// 是否已经在训练完成的正向时刻请求过一次通知权限 (默认开后这是首个权限入口) — 全生命周期只问一次, 不纠缠.
    /// 用户若先在 Settings 里手动开/关过, 那条路径也会置此位, 避免事后重复弹.
    var hasOfferedReminderPrompt: Bool = false

    /// 是否启用 AI 训练计划生成. 默认开 (Path B: 代理 server-side 已配, 真 AI 默认跑, 失败自动回落本地).
    /// 现已不再作为 gate (各调用点只看 AIWorkoutService.isConfigured); 保留作未来用户开关位.
    var aiWorkoutEnabled: Bool = true

    /// 偏好社区计划. 默认关. 打开后: 推荐计划 (AI Plans) 不再从模板自动生成, 而是从 Community
    /// 里挑一套符合用户 days/week + 训练目标的成熟计划 materialize 进来 (按 exercises-per-plan 微调).
    /// 即"少自动生成, 多采用社区已验证的计划". 见 DataStore.regenerateRecommendedPlans.
    var preferCommunityPlans: Bool = false

    /// #1 健身房可用器械 — 存 EquipmentCategory.rawValue. 空 = 不限制 (默认, 全器械可用).
    /// 非空 = 只用所选器械 (+ 自重永远可用) 出计划; AI / 本地推荐都按这个约束选动作.
    /// 用户场景: 进健身房前勾上"我这家健身房有的设备", 之后推荐 / AI 只出这些器械能做的动作.
    var availableEquipment: [String] = []
    /// Optional additions preserve decoding of existing profiles.
    var trainingEnvironment: TrainingEnvironment? = nil
    var homeEquipment: [String]? = nil
    var gymEquipment: [String]? = nil

    /// 肌肉分区颗粒度. true (默认): 暴露 sub-muscle (上胸/下胸/股二头/股内肌...).
    /// false: UI 只暴露 major (chest / back / quads / hamstrings...). 身体图也合并描边显示成大块.
    /// 影响:
    ///   - QuickMuscleStep 是否显示 sub chip
    ///   - BodyHint 渲染时是否画 sub 间分隔线
    ///   - 身体图 tap → 始终落到 major (无论开关, sub 折叠到 major 都是 Step 1 的语义)
    /// 新手 / 不在意分区的用户关掉可以减少认知负担; 专业用户开着拿精确度.
    var muscleDetailEnabled: Bool = true

    /// Routines 卡动作 chip 的部位前缀显示方式 (owner 的可切换展示偏好):
    /// false = 部位文字 (e.g. "Chest", 现状默认); true = 迷你肌肉部位图 (MuscleRegionIcon).
    var exerciseChipMuscleIcon: Bool = false

    /// 全局动作参数同步 (R3). 默认 OFF (opt-in) — 默认开会把"重量日/轻量日"这类
    /// 逐计划周期化配置静默压平 (UX 审查 P0#4), 想要"一处改全局更新"的用户自己打开.
    /// true: 在任意 routine / 训练中改了某动作的参数 (组数/次数/重量/休息/逐组覆盖),
    ///       会传播到所有含该动作的 routine — "一处改, 全局更新".
    /// false: 各 routine 的同一动作参数互相独立; 新 routine 里加该动作时默认从
    ///        该动作最近一次记录 (lastSet) 回填数值.
    var globalExerciseParamSyncEnabled: Bool = false

    /// When true, every set of an exercise shares one reps, weight, and duration.
    /// Nil on older profiles and stays off, so existing per-set targets are unchanged
    /// until the user turns this on in Training Preferences.
    var uniformSetParameters: Bool? = nil
    var forcesUniformSetParameters: Bool { uniformSetParameters ?? false }

    /// 训练时保持屏幕常亮 (P1#12). 默认开 — 力量组是 manual-confirm 不倒计时, 做组 40-60s
    /// 而系统默认 30s 自动锁屏, 每组结束屏幕大概率已黑, 一场训练要解锁十几次.
    /// 生效条件在 RootView: 播放器全屏在前 + session 活跃 + app 在前台; 任一破即复位
    /// (退后台也复位, 防 isIdleTimerDisabled 泄漏耗电).
    var keepScreenAwakeDuringWorkout: Bool = true

    /// Optional camera stage for the set in progress. Missing on older profiles, and off
    /// until the user turns it on, so an existing workout looks the same.
    var cameraCoachingEnabled: Bool? = nil
    var isCameraCoachingEnabled: Bool { cameraCoachingEnabled ?? false }
    /// Shown once, the first time camera training is actually on. Missing on older profiles.
    var cameraRecordingTipShown: Bool? = nil
    /// Companion coach speech. Missing on older profiles, and on until the user mutes it.
    var cameraCoachSpeechMuted: Bool? = nil
    var isCameraCoachSpeechMuted: Bool { cameraCoachSpeechMuted ?? false }
    /// Identifier of an AVSpeechSynthesisVoice already on the device. Nil uses the language default.
    var cameraCoachVoiceIdentifier: String? = nil

    /// Explicit same-family variant choices, local to this settings snapshot.
    /// Key: programming-group ID (flat bench is not incline or close-grip).
    /// Value: the variant exercise ID the user confirmed.
    /// Written only after an explicit replacement, never by generation, preview, or cancellation.
    /// Stored with the rest of UserSettings in the local data file (Documents, included in device backup).
    /// There is no account system and this map is not added to AI prompts or analytics.
    /// It is removed when that local file is reset or replaced by import. There is no separate clear control.
    var preferredVariantByProgrammingGroup: [String: String]? = nil

    /// 收藏的动作 ID 集合 — 所有"选择动作"列表会把收藏动作排在最前.
    /// (e.g. Library / ExercisePickerSheet / QuickWorkout Step 2 都用.)
    /// Set<String> Codable 自动 work, 用 Array 持久化 (Set 跨语言 Codable 不稳).
    var favoriteExerciseIds: [String] = []

    /// Session 用户照片 — key = SessionSummary.id (e.g. "plan-full-1-1715900000"),
    /// value = JPEG data.
    /// 用户在 ShareCustomizeSheet 加的照片存这里, History 列表 + Session 详情页都会展示.
    /// JPEG 压缩到 quality 0.7 — 在分享视觉清晰度和持久化体积之间妥协 (典型照片 ~100-300KB).
    var sessionPhotos: [String: Data] = [:]

    /// 一周从哪天开始. 默认 .system 跟随 iOS 系统 locale; 用户可在 Settings 显式 override.
    /// 影响: History tab 的日历周排版 / 本周 stats 计算 / 任何 weekOfYear 分组.
    var weekStartDay: WeekStartDay = .system

    /// 用户从 "Rare exercises" 库里"采纳"过的小众动作 ID 集合 —
    /// 一旦采纳, 该 niche 动作就出现在主 picker (跟普通动作并列), 不再被默认筛掉.
    /// 用户在 Exercise Library → "+ Add exercise" → "Browse rare exercises" 路径里 tap "Add" 才会进这个集合.
    /// Array 持久化跟 favoriteExerciseIds 同套路 (Set 跨语言 Codable 不稳).
    var adoptedNicheExerciseIds: [String] = []

    /// 用户自己创建的动作 — 在 Library 里 "+ Add exercise" → "Create your own" 路径创建的.
    /// 跟 bundle 动作并列出现在所有 picker. 数据完全自包含 (没 imageFolder, 用 customImageData 渲图).
    var customExercises: [Exercise] = []

    /// 推荐 plan 每张张多少个动作. 之前硬编码 4 (kMaxStepsPerRecommendedPlan), 现在交给用户.
    /// 1-6 区间. 6 是个上限 — 单次训练超过这个会偏长 (>60 min), 不符合"今日训练"的心智.
    var exercisesPerSession: Int = 4
    /// Optional to keep older profiles decodable; a target, never recorded workout time.
    var trainingSessionMinutes: Int? = nil

    /// 每个动作默认几组. RecommendedPrograms / AI / Free workout 创建 step 都用这个.
    var defaultSetsPerExercise: Int = 3

    /// 训练目标 (内部 loading 档) — 决定默认 reps + 间歇. 三档对应运动科学常见 rep range:
    ///   - strength: 1-5 reps, 长间歇 (3-5 min). 力量训练 / powerlifting style.
    ///   - hypertrophy: 6-12 reps, 60-90s. 增肌主流 (NSCA/ACSM 推荐).
    ///   - endurance: 12-20 reps, 30-60s. 肌耐力 / fat loss.
    /// 默认 hypertrophy — 覆盖最广 (健身房 80%+ 用户的目标).
    /// ⚠️ 现在它是 trainingGoalKind 的派生值 (见下) — UI 不再直接写它, 改写 trainingGoalKind,
    /// 由 didSet 级联设这个 + defaultRestSeconds. 所有既有"读 settings.trainingGoal"保持不变.
    var trainingGoal: TrainingGoal = .hypertrophy

    /// 用户面训练目标 (5 档, 比 trainingGoal 更贴用户心智) — 增肌 / 增力 / 减脂 / 健康 / 耐力.
    /// 改它时级联: trainingGoal = kind.loading (映射到 3 档 loading), defaultRestSeconds = 该目标推荐组间歇.
    /// (跟旧 TrainingGoal 菜单"选目标也设组间歇"的行为一致, 只是上移到 5 档这一层.)
    var trainingGoalKind: TrainingGoalKind = .buildMuscle {
        didSet {
            trainingGoal = trainingGoalKind.loading
            defaultRestSeconds = trainingGoalKind.recommendedRestSeconds()
        }
    }

    /// 匿名安装 ID — 产品分析的 anon_id. 每安装一个 UUID, 删除重装即重置 (非设备级, 不用 IDFV/IDFA).
    /// 跟其它 UserSettings 字段一起进 maso-data.json 快照 (含 iCloud Backup). DataStore bootstrap /
    /// freshInstall 时若为空就铸一个. Codable 有默认值 → 老数据安全解码.
    var anonymousId: String = UUID().uuidString

    /// Legacy opt-out flag kept for Codable compatibility. Transmission also requires
    /// explicit `Analytics.sharingConsentGranted` (Settings → Share anonymous usage data);
    /// default remains false, but consent defaults OFF until the user enables sharing.
    var analyticsOptOut: Bool = false

    /// Progress → Insights 段用户自定义的卡片排序 — 存 InsightCard.rawValue 序列.
    /// 默认 [] = 用 canonical 顺序 (免费卡在前, Pro 卡沉底). 用户长按拖动重排后落库.
    /// 渲染顺序解析 (见 UserSettings.resolvedInsightOrder): 持久化里还存在的 case 按存的顺序,
    /// 加上任何不在里面的 case (未来新增卡) 按 canonical 顺序补到后面 → 向前兼容, 新卡自动出现.
    /// Codable 默认值 → 老数据安全解码.
    var insightCardOrder: [String] = []

    // MARK: - AI Insight Summary 缓存 (§5)
    //
    // LLM 调用付费 + 慢 → 绝不每次开屏都调. 缓存最近一次生成的小结, 开屏先渲缓存;
    // 只在 (data-hash 变了 && (≥3 新 session 或 ≥7 天)) 或用户显式 Refresh 时才后台重生成.
    // 三字段都 optional + 默认 nil → 老数据安全解码.

    /// 编码后的 AISummary (JSON 串). nil = 从没生成过.
    var aiSummaryCacheJSON: String? = nil
    /// Suggestions explicitly dismissed by the user; optional for existing snapshots.
    var dismissedCoachSuggestionIDs: [String]? = nil
    /// 生成缓存时 payload 材料字段的粗粒度 hash — 变了才有资格重生成 (§5 coarse hash).
    var aiSummaryDataHash: String? = nil
    /// 缓存生成时间 — 卡上 "as of <date>" + 7 天 cadence 判断.
    var aiSummaryGeneratedAt: Date? = nil
}

/// 用户面训练目标 (5 档) — 比内部 TrainingGoal (strength/hypertrophy/endurance) 更贴用户心智.
/// 是 TrainingGoal 之上的"薄壳": 每档派生 (loading 档 + 推荐组间歇 + 组数地板), rep 表仍走 TrainingGoal.
/// 科学参考: NSCA / ACSM + 增肌容量 (10-20 hard sets/muscle/wk) 文献.
enum TrainingGoalKind: String, Codable, Sendable, CaseIterable {
    case buildMuscle      // 增肌 → hypertrophy loading
    case getStronger      // 增力 → strength loading
    case loseFat          // 减脂 → hypertrophy loading + 更紧组间歇
    case generalFitness   // 健康 → hypertrophy reps, 组数地板更低
    case endurance        // 耐力 → endurance loading

    var displayName: String {
        switch self {
        case .buildMuscle:    return NSLocalizedString("Build muscle", comment: "training goal")
        case .getStronger:    return NSLocalizedString("Get stronger", comment: "training goal")
        case .loseFat:        return NSLocalizedString("Lose fat / get lean", comment: "training goal")
        case .generalFitness: return NSLocalizedString("Stay fit & healthy", comment: "training goal")
        case .endurance:      return NSLocalizedString("Build endurance", comment: "training goal")
        }
    }

    var subtitle: String {
        switch self {
        case .buildMuscle:    return NSLocalizedString("Add size — moderate reps, higher volume.", comment: "training goal subtitle")
        case .getStronger:    return NSLocalizedString("Lift heavier — low reps, heavy compounds, long rest.", comment: "training goal subtitle")
        case .loseFat:        return NSLocalizedString("Keep muscle while leaning out — compound-heavy, tighter rest.", comment: "training goal subtitle")
        case .generalFitness: return NSLocalizedString("Balanced full-body work, short and sustainable.", comment: "training goal subtitle")
        case .endurance:      return NSLocalizedString("High reps, short rest, circuit-style stamina.", comment: "training goal subtitle")
        }
    }

    /// SF Symbol — 用在引导步选项 + Settings 菜单 (icon 跟语义对齐).
    var icon: String {
        switch self {
        case .buildMuscle:    return "figure.strengthtraining.traditional"
        case .getStronger:    return "dumbbell.fill"
        case .loseFat:        return "flame.fill"
        case .generalFitness: return "heart.fill"
        case .endurance:      return "figure.run"
        }
    }

    /// 映射到内部 loading 档 (rep 表来源). 增肌 / 减脂 / 健康都走 hypertrophy reps.
    var loading: TrainingGoal {
        switch self {
        case .buildMuscle, .loseFat, .generalFitness: return .hypertrophy
        case .getStronger: return .strength
        case .endurance:   return .endurance
        }
    }

    /// 该目标推荐组间歇 (秒). 改目标时级联设 defaultRestSeconds.
    ///   增肌 90 / 增力 180 / 减脂 60 (更密提热量消耗) / 健康 75 / 耐力 45.
    func recommendedRestSeconds() -> Int {
        switch self {
        case .buildMuscle:    return 90
        case .getStronger:    return 180
        case .loseFat:        return 60
        case .generalFitness: return 75
        case .endurance:      return 45
        }
    }

    func routineRestSeconds(compound: Bool) -> Int {
        if compound && (self == .buildMuscle || self == .loseFat) { return 150 }
        return recommendedRestSeconds()
    }

    /// 该目标的每动作组数地板 (Casual lifter): 增力 3 (低 reps 多组) / 健康 2 (短 session) / 其余 3.
    func recommendedSetsFloor() -> Int {
        switch self {
        case .getStronger:    return 3
        case .generalFitness: return 2
        default:              return 3
        }
    }
}

/// 训练目标 — 影响默认 reps + 组间歇.
/// 科学参考: NSCA "Essentials of Strength Training" + ACSM guidelines.
enum TrainingGoal: String, Codable, Sendable, CaseIterable {
    case strength      // 1-5 reps, 长歇
    case hypertrophy   // 6-12 reps, 中歇 (默认)
    case endurance     // 12-20 reps, 短歇

    /// 该目标下, 复合 (compound) 动作的默认 reps. 复合动作偏重负荷, reps 取目标低端.
    func defaultRepsForCompound() -> Int {
        switch self {
        case .strength:    return 5
        case .hypertrophy: return 8
        case .endurance:   return 15
        }
    }
    /// 该目标下, 孤立 (isolation) 动作的默认 reps. 孤立动作偏 volume, reps 取目标高端.
    func defaultRepsForIsolation() -> Int {
        switch self {
        case .strength:    return 8
        case .hypertrophy: return 12
        case .endurance:   return 18
        }
    }

    func routineRepRange(isolation: Bool) -> ClosedRange<Int> {
        switch self {
        case .strength: return isolation ? 8...12 : 3...6
        case .hypertrophy: return isolation ? 12...15 : 8...12
        case .endurance: return isolation ? 18...22 : 15...20
        }
    }
    /// 该目标推荐的组间歇 (秒). 用户在 settings.defaultRestSeconds 显式 override 时优先.
    func recommendedRestSeconds() -> Int {
        switch self {
        case .strength:    return 180
        case .hypertrophy: return 90
        case .endurance:   return 45
        }
    }
    var displayName: String {
        switch self {
        case .strength:    return NSLocalizedString("Strength", comment: "")
        case .hypertrophy: return NSLocalizedString("Hypertrophy", comment: "")
        case .endurance:   return NSLocalizedString("Endurance", comment: "")
        }
    }
    var subtitle: String {
        switch self {
        case .strength:    return NSLocalizedString("1–5 reps, heavy weight, long rest", comment: "")
        case .hypertrophy: return NSLocalizedString("6–12 reps, moderate weight, ~90s rest", comment: "")
        case .endurance:   return NSLocalizedString("12–20 reps, lighter weight, short rest", comment: "")
        }
    }
}

// MARK: - 派生 Calendar (跟着 UserSettings.weekStartDay)

extension UserSettings {
    /// 按用户偏好返回一个 Calendar — 整 app 跟"周"相关的 date math 走这个,
    /// 不要直接 `Calendar.current`. 一改 settings, 整 app 周排版同步.
    /// system 模式直接返回 Calendar.current (firstWeekday 跟系统 locale).
    var calendar: Calendar {
        var cal = Calendar.current
        if let fw = weekStartDay.resolvedFirstWeekday {
            cal.firstWeekday = fw
        }
        return cal
    }
}

// MARK: - Free 用户的软上限

enum FreeLimit {
    /// 免费用户最多保存几个训练计划
    static let maxPlans: Int = ProAccessPolicy.current.freeSavedPlans
}

// MARK: - EquipmentCategory (#1)
//
// 数据里有 80+ 个细粒度 equipment 值 (dumbbell / bench_flat / leg_press_machine …),
// 用户面不可能逐个勾. 归并成 ~9 个大类供"健身房可用器械"多选.
// gate 只看动作的"主器械" (equipmentAll.first / equipment) —— bench / plate / rack 等
// 附件不卡 (有哑铃的健身房默认有凳), 避免过度限制把能做的动作也筛掉.
enum EquipmentCategory: String, CaseIterable, Identifiable, Sendable {
    case dumbbell, barbell, cable, machine, smith, kettlebell, bands, pullupBar, cardio

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dumbbell:   return NSLocalizedString("Dumbbells", comment: "equipment")
        case .barbell:    return NSLocalizedString("Barbell & plates", comment: "equipment")
        case .cable:      return NSLocalizedString("Cable machine", comment: "equipment")
        case .machine:    return NSLocalizedString("Resistance machines", comment: "equipment")
        case .smith:      return NSLocalizedString("Smith machine", comment: "equipment")
        case .kettlebell: return NSLocalizedString("Kettlebells", comment: "equipment")
        case .bands:      return NSLocalizedString("Resistance bands", comment: "equipment")
        case .pullupBar:  return NSLocalizedString("Pull-up / dip bar", comment: "equipment")
        case .cardio:     return NSLocalizedString("Cardio machines", comment: "equipment")
        }
    }

    var icon: String {
        switch self {
        case .dumbbell:   return "dumbbell.fill"
        case .barbell:    return "figure.strengthtraining.traditional"
        case .cable:      return "cablecar"
        case .machine:    return "gearshape.2.fill"
        case .smith:      return "square.split.1x2.fill"
        case .kettlebell: return "figure.core.training"
        case .bands:      return "alternatingcurrent"
        case .pullupBar:  return "figure.gymnastics"
        case .cardio:     return "figure.run"
        }
    }

    /// 这个大类涵盖的细粒度 equipment 值.
    var rawEquipmentValues: Set<String> {
        switch self {
        case .dumbbell:   return ["dumbbell", "dumbbells"]
        case .barbell:    return ["barbell","barbells","ez_bar","ez_curl_bar","trap_bar","axle_bar","safety_squat_bar","weight_plate","squat_rack","rack","power_rack","platform","chains"]
        case .cable:      return ["cable","cables"]
        case .machine:    return ["machine","leverage_machine","leg_press_machine","leg_curl_machine","leg_extension_machine","hack_squat_machine","abductor_machine","adductor_machine","calf_raise_machine","back_extension_machine","glute_kickback_machine","hip_thrust_machine","donkey_calf_machine","belt_squat_machine","sissy_squat_machine","tibialis_machine","reverse_hyper_machine","ghd_machine","preacher_bench","hyperextension_bench"]
        case .smith:      return ["smith_machine","smith"]
        case .kettlebell: return ["kettlebell","kettlebells"]
        case .bands:      return ["resistance_band","band","bands"]
        case .pullupBar:  return ["pull_up_bar","dip_bar","dip_bars","dip_belt","rings","gymnastic_rings","parallel_bars","captains_chair","push_up_handles"]
        case .cardio:     return ["treadmill","stationary_bike","spin_bike","assault_bike","rowing_machine","ski_erg","elliptical","arc_trainer","stairmaster","jump_rope"]
        }
    }

    /// 某细粒度 equipment 值属于哪个大类 (附件/未知 → nil).
    static func category(for raw: String) -> EquipmentCategory? {
        let r = raw.lowercased()
        return allCases.first { $0.rawEquipmentValues.contains(r) }
    }

    /// 在"可用大类"集合下, 动作能不能做.
    ///   - selected 空 → 不限制, 全可用.
    ///   - 自重 / 无器械 → 永远可用.
    ///   - 主器械大类在 selected 里 → 可用; 主器械归不到任何大类 (附件) → 不卡, 视作可用.
    static func allows(_ exercise: Exercise, selected: Set<String>) -> Bool {
        guard !selected.isEmpty else { return true }
        let primary = (exercise.equipmentAll?.first ?? exercise.equipment ?? "").lowercased()
        if primary.isEmpty || primary == "body_only" || primary == "bodyweight" || primary == "none" { return true }
        guard let cat = category(for: primary) else { return true }
        return selected.contains(cat.rawValue)
    }
}

struct SleepPreferences: Codable, Equatable {
    var durationTargetMinutes: Int? = nil
    var bedtimeMinutes = 23 * 60
    var wakeMinutes = 7 * 60
    var bedtimeReminderEnabled: Bool? = nil
    var healthConnected = false
    var recordedGoals: [String: Int] = [:]
    var targetMinutes: Int { durationTargetMinutes ?? ((wakeMinutes - bedtimeMinutes + 1440) % 1440) }
    static func mergedMinutes(_ values: [(Date, Date)]) -> Double {
        var merged: [(Date, Date)] = []
        for value in values.filter({ $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
            if let last = merged.last, value.0 <= last.1 { merged[merged.count - 1].1 = max(last.1, value.1) }
            else { merged.append(value) }
        }
        return merged.reduce(0) { $0 + $1.1.timeIntervalSince($1.0) / 60 }
    }
    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
}


struct SleepStagesRecord: Codable, Sendable {
    var deep: Double
    var rem: Double
    var core: Double
    var awake: Double? = nil
    var inBed: Double? = nil
    var unspecified: Double? = nil
    /// Median of at least three previous nights in the preceding 14 calendar days.
    /// A personal comparison, not a clinical target; excludes the selected night and future data.
    static func deepReference(on day: Date, calendar: Calendar, records: [Date: SleepStagesRecord]) -> Double? {
        let values = priorValues(on: day, calendar: calendar, records: records, stage: \.deep).sorted()
        guard values.count >= 3 else { return nil }
        let middle = values.count / 2
        let median = values.count.isMultiple(of: 2) ? (values[middle - 1] + values[middle]) / 2 : values[middle]
        return median > 0 ? median : nil
    }
    static func priorValues(on day: Date, calendar: Calendar, records: [Date: SleepStagesRecord],
                            stage: KeyPath<SleepStagesRecord, Double>) -> [Double] {
        let end = calendar.startOfDay(for: day)
        guard let start = calendar.date(byAdding: .day, value: -14, to: end) else { return [] }
        let values = records.filter { $0.key >= start && $0.key < end }
            .map { $0.value[keyPath: stage] }.filter { $0.isFinite && $0 >= 0 }
        return values
    }
    /// Personal middle 50% range, not a universal medical target.
    static func reference(_ values: [Double]) -> ClosedRange<Double>? {
        let values = values.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard values.count >= 7 else { return nil }
        return values[(values.count - 1) / 4]...values[(values.count - 1) * 3 / 4]
    }
}


extension UserSettings {
    /// A saved preference takes effect for today's wake-date; previous nights keep their targets.
    mutating func applySleepPreferences(_ updated: SleepPreferences, now: Date = Date()) {
        let key = SleepPreferences.dayKey(now, calendar: calendar)
        var preferences = updated
        preferences.recordedGoals[key] = updated.targetMinutes
        sleepPreferences = preferences
        wellnessGoals?[key]?.sleepMinutes = updated.targetMinutes
    }
}
