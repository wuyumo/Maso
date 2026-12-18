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

/// Semantic RGB tokens for Masso Watch actions.
/// Keeps primary forward actions (Masso green) strictly separated from reversible
/// undo actions (white glass) and destructive actions (system red).
struct WatchSemanticRGB: Equatable {
    var red: Double
    var green: Double
    var blue: Double
}

enum WatchActionPalette {
    /// Masso primary brand green (#1ED760) — forward progression (Log set / Skip rest).
    static let primaryAccent = WatchSemanticRGB(red: 30 / 255, green: 215 / 255, blue: 96 / 255)
    /// White tint — restrained reversible glass/surface for Undo Log Set.
    static let undoTint = WatchSemanticRGB(red: 1.0, green: 1.0, blue: 1.0)
    /// White foreground — label and icon on OLED black and tinted glass.
    static let undoForeground = WatchSemanticRGB(red: 1.0, green: 1.0, blue: 1.0)
    /// Tinted capsule fill opacity on pre-watchOS 26 fallback.
    static let undoSurfaceOpacity: Double = 0.20
    /// Tinted Liquid Glass opacity on watchOS 26+.
    static let undoGlassTintOpacity: Double = 0.24
    /// Subtle border opacity for crisp OLED separation.
    static let undoBorderOpacity: Double = 0.42
}

/// Screen-size tier across all supported Apple Watch case sizes.
enum WatchSizeTier: String, Equatable, CaseIterable {
    case compact   // 40mm (162×197), 41mm (176×215)
    case standard  // 42mm S10–12 (187×223), 44mm (184×224), 45mm (198×242)
    case large     // 46mm S10–12 (208×248), 49mm Ultra 1–4 (205×251 / 211×257)
}

/// Adaptive layout specification for MasoWatch screens across 40mm–49mm Ultra.
/// Uses bezel- and status-clock-aware top/bottom insets instead of watchOS's oversized
/// default navigation-bar safe area (~40–54pt top + ~28–38pt bottom), eliminating dead
/// black bands on 40mm/41mm while scaling typography, controls, and spacing cleanly.
struct WatchLayoutMetrics: Equatable {
    var tier: WatchSizeTier
    var screenWidth: CGFloat
    var screenHeight: CGFloat
    var topInset: CGFloat
    var bottomInset: CGFloat
    var horizontalInset: CGFloat
    var usableHeight: CGFloat

    // Header typography & line budget
    var titleFont: CGFloat
    var titleLineHeight: CGFloat
    var titleLines: Int
    var metaFont: CGFloat
    var metaLineHeight: CGFloat
    var nextFont: CGFloat
    var nextLineHeight: CGFloat
    var nextInline: Bool
    var headerSpacing: CGFloat

    // Middle parameter pill / countdown
    var parameterHeight: CGFloat
    var parameterCornerRadius: CGFloat
    var parameterDigitFont: CGFloat
    var parameterUnitFont: CGFloat
    var countdownDigitFont: CGFloat

    // Primary CTA
    var primaryHeight: CGFloat
    var primaryVisualHeight: CGFloat
    var primaryFont: CGFloat

    // Bottom utility bar
    var footerHeight: CGFloat
    var footerIconFont: CGFloat
    var heartFont: CGFloat
    var heartIconFont: CGFloat

    // Vertical section breathing room
    var sectionSpacing: CGFloat
    var footerSpacing: CGFloat

    // Undo overlay metrics (anchored in the same lower CTA zone as Log set)
    var undoRingSize: CGFloat
    var undoRingLineWidth: CGFloat
    var undoCountdownFont: CGFloat
    var undoButtonHeight: CGFloat
    var undoButtonFont: CGFloat

    // Idle & Done scaling
    var heroMarkSize: CGFloat
    var heroTitleFont: CGFloat
    var heroBodyFont: CGFloat

    var fits: Bool
    var headerBudget: CGFloat

    /// Worst-case vertical stack height (when title uses all allowed `titleLines`).
    func requiredHeight(showsNext: Bool) -> CGFloat {
        let titleBlock = titleLineHeight * CGFloat(titleLines)
        let nextBlock: CGFloat = (showsNext && !nextInline) ? (headerSpacing + nextLineHeight) : 0
        let headerBlock = titleBlock + headerSpacing + metaLineHeight + nextBlock
        return headerBlock + sectionSpacing + parameterHeight + sectionSpacing + primaryHeight + footerSpacing + footerHeight
    }

    static func tier(for screenSize: CGSize) -> WatchSizeTier {
        if screenSize.width <= 180 || screenSize.height <= 216 {
            return .compact
        }
        if screenSize.width <= 200 && screenSize.height <= 244 {
            return .standard
        }
        return .large
    }

    /// Top inset clears the system status-bar clock in the top-right corner with a clean 4–6pt
    /// gap without reserving watchOS's extra ~18–22pt empty navigation title band.
    static func clockClearanceTopInset(for screenSize: CGSize) -> CGFloat {
        guard screenSize.height >= 180 else { return 0 }
        let base = 26 + (screenSize.height - 197) * 0.217
        // Modern Series 10–12 42mm (187×223) has wider corner radius than 44mm SE (184×224),
        // placing the clock ~1–2pt lower.
        let wideCornerBump: CGFloat = (screenSize.width >= 186 && screenSize.height <= 226) ? 1 : 0
        return min(40, max(25, (base + wideCornerBump).rounded()))
    }

    /// Bottom inset keeps the horizontally-inset bottom utility icons safely inside the curved bezel.
    static func bezelBottomInset(for screenSize: CGSize, tier: WatchSizeTier) -> CGFloat {
        guard screenSize.height >= 180 else { return 0 }
        switch tier {
        case .compact:
            return screenSize.height <= 202 ? 6 : 7
        case .standard:
            return 8
        case .large:
            return screenSize.height <= 249 ? 9 : 10
        }
    }

    static func horizontalInset(for screenSize: CGSize, tier: WatchSizeTier) -> CGFloat {
        switch tier {
        case .compact:
            return screenSize.width <= 168 ? 10 : 11
        case .standard:
            return screenSize.width >= 195 ? 13 : 12
        case .large:
            return 14
        }
    }

    static func resolve(screenSize: CGSize, showsNext: Bool) -> WatchLayoutMetrics {
        let tier = Self.tier(for: screenSize)
        let topInset = clockClearanceTopInset(for: screenSize)
        let bottomInset = bezelBottomInset(for: screenSize, tier: tier)
        let hInset = horizontalInset(for: screenSize, tier: tier)
        let usableHeight = max(0, screenSize.height - topInset - bottomInset)
        return resolveForUsableArea(
            screenSize: screenSize,
            tier: tier,
            topInset: topInset,
            bottomInset: bottomInset,
            horizontalInset: hInset,
            usableHeight: usableHeight,
            showsNext: showsNext
        )
    }

    static func resolve(on screen: WatchPlayerLayout.Screen, showsNext: Bool) -> WatchLayoutMetrics {
        resolve(screenSize: CGSize(width: screen.width, height: screen.height), showsNext: showsNext)
    }

    /// Resolves adaptive metrics inside a given usable height (used by both full-bleed
    /// watch screens and constrained-height unit tests).
    static func resolveForUsableArea(
        screenSize: CGSize,
        tier: WatchSizeTier,
        topInset: CGFloat,
        bottomInset: CGFloat,
        horizontalInset: CGFloat,
        usableHeight: CGFloat,
        showsNext: Bool
    ) -> WatchLayoutMetrics {
        let isTiny = screenSize.width <= 168 || usableHeight <= 170
        let isMidStandard = tier == .standard && usableHeight < 192

        var titleFont: CGFloat
        var titleLineHeight: CGFloat
        var titleLines: Int
        var metaFont: CGFloat
        var metaLineHeight: CGFloat
        var nextFont: CGFloat
        var nextLineHeight: CGFloat
        var headerSpacing: CGFloat
        var parameterHeight: CGFloat
        var parameterCornerRadius: CGFloat
        var parameterDigitFont: CGFloat
        var parameterUnitFont: CGFloat
        var countdownDigitFont: CGFloat
        var primaryHeight: CGFloat
        var primaryVisualHeight: CGFloat
        var primaryFont: CGFloat
        var footerHeight: CGFloat
        var footerIconFont: CGFloat
        var heartFont: CGFloat
        var heartIconFont: CGFloat
        var sectionSpacing: CGFloat
        var footerSpacing: CGFloat
        var undoRingSize: CGFloat
        var undoRingLineWidth: CGFloat
        var undoCountdownFont: CGFloat
        var undoButtonHeight: CGFloat
        var undoButtonFont: CGFloat
        var heroMarkSize: CGFloat
        var heroTitleFont: CGFloat
        var heroBodyFont: CGFloat

        switch tier {
        case .compact:
            titleFont = isTiny ? 14.5 : 15
            titleLineHeight = isTiny ? 18 : 17
            titleLines = (isTiny && showsNext) ? 1 : 2
            metaFont = 11.5
            metaLineHeight = isTiny ? 14 : 13.5
            nextFont = 11
            nextLineHeight = 13
            headerSpacing = 2
            parameterHeight = isTiny ? 34 : 35
            parameterCornerRadius = 11
            parameterDigitFont = isTiny ? 18 : 19
            parameterUnitFont = 11
            countdownDigitFont = isTiny ? 28 : 30
            primaryHeight = 44
            primaryVisualHeight = isTiny ? 38 : 39
            primaryFont = 14
            footerHeight = 30
            footerIconFont = 15
            heartFont = 11
            heartIconFont = 9.5
            sectionSpacing = isTiny ? 3 : 2.5
            footerSpacing = 0
            undoRingSize = isTiny ? 54 : 60
            undoRingLineWidth = 3.5
            undoCountdownFont = isTiny ? 24 : 26
            undoButtonHeight = 44
            undoButtonFont = isTiny ? 12.5 : 13
            heroMarkSize = isTiny ? 32 : 36
            heroTitleFont = 14
            heroBodyFont = 12
        case .standard:
            titleFont = isMidStandard ? 15 : 15.5
            titleLineHeight = isMidStandard ? 17.5 : 18.5
            titleLines = 2
            metaFont = 12
            metaLineHeight = isMidStandard ? 14 : 15
            nextFont = 11.5
            nextLineHeight = isMidStandard ? 13.5 : 14
            headerSpacing = 2
            parameterHeight = isMidStandard ? 36 : 40
            parameterCornerRadius = 12
            parameterDigitFont = isMidStandard ? 20 : 21
            parameterUnitFont = 11.5
            countdownDigitFont = isMidStandard ? 32 : 35
            primaryHeight = isMidStandard ? 44 : 46
            primaryVisualHeight = isMidStandard ? 40 : 42
            primaryFont = 14.5
            footerHeight = isMidStandard ? 30 : 32
            footerIconFont = 16
            heartFont = 11.5
            heartIconFont = 10
            sectionSpacing = isMidStandard ? 3 : 4
            footerSpacing = isMidStandard ? 0 : 1
            undoRingSize = isMidStandard ? 64 : 68
            undoRingLineWidth = 4
            undoCountdownFont = 28
            undoButtonHeight = 48
            undoButtonFont = 14
            heroMarkSize = 38
            heroTitleFont = 15
            heroBodyFont = 12.5
        case .large:
            titleFont = 16.5
            titleLineHeight = 19
            titleLines = 2
            metaFont = 12.5
            metaLineHeight = 15
            nextFont = 12
            nextLineHeight = 14
            headerSpacing = 2
            parameterHeight = 42
            parameterCornerRadius = 13
            parameterDigitFont = 23
            parameterUnitFont = 12
            countdownDigitFont = 38
            primaryHeight = 46
            primaryVisualHeight = 42
            primaryFont = 15.5
            footerHeight = 32
            footerIconFont = 17
            heartFont = 12
            heartIconFont = 10.5
            sectionSpacing = 4
            footerSpacing = 2
            undoRingSize = 74
            undoRingLineWidth = 4.5
            undoCountdownFont = 32
            undoButtonHeight = 50
            undoButtonFont = 14.5
            heroMarkSize = 42
            heroTitleFont = 16
            heroBodyFont = 13
        }

        var nextInline = false

        func needed() -> CGFloat {
            let titleBlock = titleLineHeight * CGFloat(titleLines)
            let nextBlock: CGFloat = (showsNext && !nextInline) ? (headerSpacing + nextLineHeight) : 0
            let headerBlock = titleBlock + headerSpacing + metaLineHeight + nextBlock
            return headerBlock + sectionSpacing + parameterHeight + sectionSpacing + primaryHeight + footerSpacing + footerHeight
        }

        // Progressive compression only when usableHeight is unexpectedly constrained
        // (e.g. legacy safe-area containers or split height tests). Normal 40mm–49mm
        // full-bleed screens fit without touching these fallbacks.
        if needed() > usableHeight + 0.5 && sectionSpacing > 2 {
            sectionSpacing = 2
        }
        if needed() > usableHeight + 0.5 && footerSpacing > 0 {
            footerSpacing = 0
        }
        if needed() > usableHeight + 0.5 && titleLines > 1 {
            titleLines = 1
        }
        if needed() > usableHeight + 0.5 && headerSpacing > 1 {
            headerSpacing = 1
        }
        if needed() > usableHeight + 0.5 && parameterHeight > 30 {
            parameterHeight = max(24, parameterHeight - (needed() - usableHeight))
        }
        if needed() > usableHeight + 0.5 && showsNext && !nextInline {
            nextInline = true
            parameterHeight = min(30, max(24, parameterHeight))
        }
        if needed() > usableHeight + 0.5 {
            headerSpacing = 0
            sectionSpacing = 0
            parameterHeight = max(22, min(parameterHeight, usableHeight - titleLineHeight - metaLineHeight - primaryHeight - footerHeight))
        }

        let fits = needed() <= usableHeight + 0.5
        let headerBudget = max(0, usableHeight - primaryHeight - footerHeight - sectionSpacing * 2 - footerSpacing)

        return WatchLayoutMetrics(
            tier: tier,
            screenWidth: screenSize.width,
            screenHeight: screenSize.height,
            topInset: topInset,
            bottomInset: bottomInset,
            horizontalInset: horizontalInset,
            usableHeight: usableHeight,
            titleFont: titleFont,
            titleLineHeight: titleLineHeight,
            titleLines: titleLines,
            metaFont: metaFont,
            metaLineHeight: metaLineHeight,
            nextFont: nextFont,
            nextLineHeight: nextLineHeight,
            nextInline: nextInline,
            headerSpacing: headerSpacing,
            parameterHeight: parameterHeight,
            parameterCornerRadius: parameterCornerRadius,
            parameterDigitFont: parameterDigitFont,
            parameterUnitFont: parameterUnitFont,
            countdownDigitFont: countdownDigitFont,
            primaryHeight: primaryHeight,
            primaryVisualHeight: primaryVisualHeight,
            primaryFont: primaryFont,
            footerHeight: footerHeight,
            footerIconFont: footerIconFont,
            heartFont: heartFont,
            heartIconFont: heartIconFont,
            sectionSpacing: sectionSpacing,
            footerSpacing: footerSpacing,
            undoRingSize: undoRingSize,
            undoRingLineWidth: undoRingLineWidth,
            undoCountdownFont: undoCountdownFont,
            undoButtonHeight: undoButtonHeight,
            undoButtonFont: undoButtonFont,
            heroMarkSize: heroMarkSize,
            heroTitleFont: heroTitleFont,
            heroBodyFont: heroBodyFont,
            fits: fits,
            headerBudget: headerBudget
        )
    }
}

/// Pinned training footer and player slot math across all supported Apple Watch sizes.
struct WatchPlayerLayout {
    static let footerHeight: CGFloat = 30
    static let horizontalInset: CGFloat = 12
    /// Comfortable gap. Shorter watches drop this to zero before anything leaves the screen.
    static let stackSpacing: CGFloat = 2
    static let setLineHeight: CGFloat = 14
    static let nextLineHeight: CGFloat = 14
    static let parameterHeight: CGFloat = 34
    /// Green capsule drawn inside the hit slot. The hit slot is the control's frame.
    static let primaryVisualHeight: CGFloat = 38
    static let primaryHeight: CGFloat = 44
    static let titleLineHeight: CGFloat = 18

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

    /// Point sizes of watches this app runs on, including Series 7–12, SE 2/3, and Ultra 1–4.
    /// `safeTop` and `safeBottom` reflect the default system safe-area insets; the adaptive
    /// full-bleed layout uses `WatchLayoutMetrics` to reclaim the unused navigation-bar and
    /// lower bezel dead space while keeping clock and rounded-corner clearances intact.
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
        let metrics = WatchLayoutMetrics.resolve(on: screen, showsNext: true)
        let width = screen.width - metrics.horizontalInset * 2
        return Footer(
            minY: screen.height - metrics.bottomInset - metrics.footerHeight,
            height: metrics.footerHeight,
            controlWidth: width / 3
        )
    }

    static func footerIsReachable(_ footer: Footer, on screen: Screen) -> Bool {
        let metrics = WatchLayoutMetrics.resolve(on: screen, showsNext: true)
        return footer.height >= 30
            && footer.controlWidth >= 36
            && footer.minY >= metrics.topInset
            && footer.minY + footer.height <= screen.height - metrics.bottomInset + 0.5
    }

    /// One fitted player column. Heights are exact worst-case slots so a long title cannot
    /// push the load digits, CTA, or footer past the bezel-safe bounds.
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
        var primaryVisualHeight: CGFloat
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
        /// Height the view actually occupies. The scroll fallback never exceeds the usable area.
        var arrangedHeight: CGFloat {
            fits ? stackHeight : headerBudget + spacing * 2 + primaryHeight + footerHeight
        }
    }

    /// Bezel- and clock-aware usable content height on a supported watch screen.
    static func contentHeight(on screen: Screen) -> CGFloat {
        WatchLayoutMetrics.resolve(on: screen, showsNext: true).usableHeight
    }

    static func titleLineCount(contentHeight: CGFloat) -> Int {
        column(contentHeight: contentHeight, showsNext: true).titleLines
    }

    /// `showsNext` reserves a line for the following exercise. The last exercise
    /// passes false so that row is not an empty gap.
    static func column(contentHeight: CGFloat, showsNext: Bool) -> Column {
        let tier: WatchSizeTier = contentHeight <= 180 ? .compact : (contentHeight <= 198 ? .standard : .large)
        let syntheticWidth: CGFloat = contentHeight <= 170 ? 162 : (contentHeight <= 180 ? 176 : (contentHeight <= 198 ? 198 : 208))
        let metrics = WatchLayoutMetrics.resolveForUsableArea(
            screenSize: CGSize(width: syntheticWidth, height: contentHeight),
            tier: tier,
            topInset: 0,
            bottomInset: 0,
            horizontalInset: horizontalInset,
            usableHeight: contentHeight,
            showsNext: showsNext
        )
        return makeColumn(from: metrics, showsNext: showsNext)
    }

    static func column(on screen: Screen, showsNext: Bool) -> Column {
        let metrics = WatchLayoutMetrics.resolve(on: screen, showsNext: showsNext)
        return makeColumn(from: metrics, showsNext: showsNext)
    }

    private static func makeColumn(from m: WatchLayoutMetrics, showsNext: Bool) -> Column {
        let stacked = showsNext && !m.nextInline
        let nextHeight = stacked ? m.nextLineHeight : 0
        let titleHeight = m.titleLineHeight * CGFloat(m.titleLines)
        var y = titleHeight
        y += m.headerSpacing
        let setMinY = y
        y += m.metaLineHeight
        let nextMinY: CGFloat
        if stacked {
            y += m.headerSpacing
            nextMinY = y
            y += nextHeight
        } else {
            nextMinY = setMinY
        }
        y += m.sectionSpacing
        let parameterMinY = y
        y += m.parameterHeight
        y += m.sectionSpacing
        let primaryMinY = y
        y += m.primaryHeight
        y += m.footerSpacing
        let footerMinY = y
        y += m.footerHeight
        return Column(
            titleLines: m.titleLines,
            titleHeight: titleHeight,
            titleFont: m.titleFont,
            setMinY: setMinY,
            setHeight: m.metaLineHeight,
            nextInline: showsNext && !stacked,
            nextMinY: nextMinY,
            nextHeight: nextHeight,
            parameterMinY: parameterMinY,
            parameterHeight: m.parameterHeight,
            primaryMinY: primaryMinY,
            primaryHeight: m.primaryHeight,
            primaryVisualHeight: m.primaryVisualHeight,
            footerMinY: footerMinY,
            footerHeight: m.footerHeight,
            spacing: m.sectionSpacing,
            contentHeight: m.usableHeight,
            stackHeight: y,
            fits: m.fits,
            headerBudget: m.headerBudget
        )
    }
}

/// DEBUG watch preview. Production sync never reads these keys.
///
/// - `MASSO_WATCH_PREVIEW`: `exercise` (default), `rest`, `timed`, `undo`, `queue`, `more`, `edit`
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
        state.mode = (scene == "rest" || scene == "undo") ? .rest : .exercise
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
