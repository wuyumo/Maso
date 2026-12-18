import Foundation

// MARK: - ExerciseGrouping
// Browsing families come from the reviewed catalog. Concrete exercise IDs remain
// independent for selection, media, history and PRs. Display names never deduplicate.

/// 一组"同基础动作"的 exercise 集合.
/// canonical: 这个 group 推荐默认的那一项. 永远非 nil — 即使没有跟 base 同名的 exercise (e.g.
/// 整组都带括号 / 没有"裸基础名"那一项), 也会拿 group 里第一个当 canonical.
struct ExerciseGroup: Hashable, Identifiable {
    let baseName: String  // "Bench Press"
    let canonical: Exercise
    let variants: [Exercise]  // 不含 canonical

    /// Stable family identity survives filtering, pinning and language changes.
    var familyID: String? = nil
    var id: String { familyID ?? (baseName + "|" + canonical.id) }

    /// 全部 exercise: canonical + variants. 顺序: canonical 第一.
    var all: [Exercise] { [canonical] + variants }

    /// 这个组有多少个 exercise (含 canonical).
    var totalVersionCount: Int? = nil
    var count: Int { totalVersionCount ?? (1 + variants.count) }

    /// Reviewed familiarity is a browsing proxy, not measured user probability.
    /// Keep every common version; specialists require an explicit inline expansion.
    var commonVariants: [Exercise] {
        variants.filter { ExerciseSelectionPolicy.shared.tier(for: $0) != .specialist }
    }
    var lessCommonVariants: [Exercise] {
        variants.filter { ExerciseSelectionPolicy.shared.tier(for: $0) == .specialist }
    }

    /// 是不是单 exercise 组 (没变种). UI 用这个决定要不要显 disclosure.
    var isSingleton: Bool { count <= 1 }

    /// 组入口标题 — 只显示"主动作"名 (#nameParts: "Squat" / "Face Pull"), 不带器械/变体.
    /// zh 本地化: 组里存在"纯 base 成员"(无 variation 无 equipment) → 用它的 displayName (跟随语言);
    /// 没有纯成员 → 用 canonical.displayName (仍跟随语言). 不再回退英文 baseName —
    /// zh UI 搜索时组内常无纯成员, 回退会让组标题突然变英文 (搜"上斜"出一排 "Bench Press").
    var entryTitle: String {
        if let base = canonical.nameParts?.localizedBase {
            return Self.withoutParenthetical(base[LanguageManager.currentLanguageCode] ?? base["en"] ?? baseName)
        }
        // #refold: 组入口显示"无括号主动作"名.
        if let pure = all.first(where: { $0.nameParts != nil && $0.nameParts?.variation == nil && $0.nameParts?.equipment == nil }) {
            return Self.withoutParenthetical(pure.displayName)
        }
        return Self.withoutParenthetical(canonical.displayName)
    }

    private static func withoutParenthetical(_ name: String) -> String {
        let prefix = name.prefix { $0 != "(" && $0 != "（" }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? name : prefix
    }

    /// 这个 exercise 是不是"动作差异变种" (Variation), 区别于"器械差异变种" (Equipment).
    /// #nameParts 优先: variation 字段非空 → Variation; 否则 (仅 equipment 差异) → Equipment.
    /// 无 nameParts (自创动作) 回退老启发式:
    ///   1. 名字带执行方式前缀 → 动作差异; 2. 跟 canonical 同器械 → 动作差异; 否则器械差异.
    func isModifierVariant(_ exercise: Exercise) -> Bool {
        if let parts = exercise.nameParts {
            return parts.variation != nil
        }
        if ExerciseGrouping.extractedModifier(of: exercise) != nil { return true }
        return ExerciseGrouping.sameEquipment(exercise, canonical)
    }

    /// 返回这个 exercise 的执行方式修饰标签, e.g. "Seated" / "Single-Arm" / "Close-Grip".
    /// 纯器械变种返回 nil.
    func modifierLabel(for exercise: Exercise) -> String? {
        if let parts = exercise.nameParts { return parts.variation }
        return ExerciseGrouping.extractedModifier(of: exercise)
    }

    /// 动作差异变种的"区别"短标签 — #nameParts.variation 优先; 回退老启发式.
    /// e.g. "Hip Abduction (Machine, Single-Leg)" → "Single-Leg"; "Seated Lateral Raise" → "Seated".
    func variationLabel(for exercise: Exercise) -> String {
        if let v = exercise.nameParts?.variation { return v }
        if let m = ExerciseGrouping.extractedModifier(of: exercise) { return m }
        if let detail = ExerciseGrouping.parenDetail(of: exercise) { return detail }
        // 家族归并的变种 (e.g. "Diamond Push-Up" 归到 "Push-Up") — 去掉跟 base 相同的尾巴, 只留区分前缀.
        let dn = exercise.displayName
        if dn.count > baseName.count, dn.lowercased().hasSuffix(baseName.lowercased()) {
            let prefix = String(dn.dropLast(baseName.count)).trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty { return prefix }
        }
        return dn
    }

    /// 展开时归到 "Variation"(动作) section 的变种 — 执行方式差异 (Seated / Single-Leg / 括号内动作细节 …).
    var movementVariants: [Exercise] { variants.filter { isModifierVariant($0) } }

    /// 展开时归到 "Equipment"(器械) section 的变种 — 器械差异 (Dumbbell / Machine / Swiss Ball …).
    var equipmentVariants: [Exercise] { variants.filter { !isModifierVariant($0) } }
}

enum ExerciseGrouping {
    /// 从 exercise.name 提取"基础名": 第一个 "(" 之前的部分.
    /// "Bench Press" → "Bench Press"
    /// "Bench Press (Machine)" → "Bench Press"
    /// "Bench Press (Dumbbell, Decline)" → "Bench Press"
    /// "Speed Bench Press" → "Speed Bench Press" (无括号 → 整名当 base)
    static func baseName(of exercise: Exercise) -> String {
        // 0. 动作家族归并 — 名字以家族基础动作结尾的, 直接归进去 (少数独立技能除外).
        //    用户要求几乎所有 push-up 花式 (Diamond / Pike / Archer / Clap …) 都归到 Push-Up.
        if let fam = familyBase(of: exercise) { return fam }
        let n = exercise.name
        // 1. 截到第一个 "(" 前 — 括号里的器械/grip 变种归到同 base (现有逻辑).
        let beforeParen: String
        if let paren = n.firstIndex(of: "(") {
            beforeParen = String(n[..<paren]).trimmingCharacters(in: .whitespaces)
        } else {
            beforeParen = n.trimmingCharacters(in: .whitespaces)
        }
        // 2. 先删器械词 ("Dumbbell Bench Press" → "Bench Press"; "Landmine Front Raise" → "Front Raise").
        let noEquip = stripEquipmentWords(beforeParen)
        // 3. 再删运动修饰词 ("Seated Lateral Raise" → "Lateral Raise";
        //    "Incline/Decline Bench Press" → "Bench Press"; "Dive Bomber Push-Up" → "Push-Up").
        //    仍保留 Romanian/Sumo 等真正独立的动作 (见 movementModifierTokens 的注释).
        return stripMovementModifiers(noEquip)
    }

    /// 动作家族归并 — 名字 (去括号) 以家族基础动作结尾 → 归到该基础动作, 少数"其实是另一个动作"的除外.
    /// 这样不用给 Diamond / Pike / Archer / Clap … 每个加 token (那些 token 会误伤 Archer *Pull-Up* 等),
    /// 直接按"以 Push-Up 结尾"判定, 干净且不串到 pull-up / row.
    /// 排除: Handstand (竖向推, 不同动作) / Pseudo Planche (planche 技能) / Soleus (其实是小腿动作, 误名).
    private static let pushupFamilyExclusions: Set<String> = [
        "handstand push-up", "handstand pushup", "handstand push up",
        "pseudo planche push-up", "pseudo planche pushup", "pseudo planche push up",
        "soleus push-up", "soleus pushup", "soleus push up",
    ]
    static func familyBase(of exercise: Exercise) -> String? {
        let n = exercise.name
        let before = (n.firstIndex(of: "(").map { String(n[..<$0]) } ?? n)
            .trimmingCharacters(in: .whitespaces)
        let lower = before.lowercased()
        let isPushup = lower.hasSuffix("push-up") || lower.hasSuffix("pushup") || lower.hasSuffix("push up")
        if isPushup && !pushupFamilyExclusions.contains(lower) { return "Push-Up" }
        return nil
    }

    /// 名字里的器械词 — 整词、大小写不敏感地删掉. 多词词条放前面 (正则 alternation 从左到右,
    /// 所以 "with bands" 必须排在 "bands" 前面才不会被单独的 "bands" 抢先匹配掉).
    private static let equipmentNameTokens: [String] = [
        // accommodating resistance / 负重道具 — 当成器械变体收折到基础动作:
        //   "Bench Press with Bands/Chains" → Bench Press; "Med Ball Push-Up" → Push-Up.
        "with bands", "with band", "with chains", "with chain",
        "medicine ball", "med ball", "med-ball",
        "smith machine", "resistance band", "ez curl bar", "ez-bar", "ez bar",
        "trap bar", "leverage machine", "body only",
        "dumbbells", "dumbbell", "barbells", "barbell", "kettlebells", "kettlebell",
        "cables", "cable", "machine", "smith", "bands", "band", "bodyweight",
        "landmine", "sled", "weighted", "plate",
    ]

    private static let equipmentRegex: NSRegularExpression = {
        let pat = "\\b(?:" + equipmentNameTokens.joined(separator: "|") + ")\\b"
        return try! NSRegularExpression(pattern: pat, options: [.caseInsensitive])
    }()

    /// 删器械词 + 收敛空白. 大小写不敏感匹配但保留其余词的原始大小写 (在原串上替换).
    /// 全被删空 (动作名本身就叫 "Dumbbell" 之类) → 回退原串, 不强行归并出空 base.
    private static func stripEquipmentWords(_ s: String) -> String {
        let range = NSRange(s.startIndex..., in: s)
        var out = equipmentRegex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: " ")
        out = out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                 .trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? s : out
    }

    // MARK: - Movement modifier (执行方式) stripping

    /// "执行方式"修饰词 — 改的是怎么做(站/坐/单侧/握法/节奏/范围)而不是换了个动作.
    /// 判定规则 (跟用户对齐): 动作名 = "<修饰词> <某个真实基础动作>" 且修饰词只是"怎么做"
    ///   → 收折到基础动作 (e.g. "Feet-Elevated Bench Dip" → Bench Dip, "Dead-Stop Barbell Row" → Row).
    /// 用户最新口径 (2026-06): Incline / Decline (角度) 也算同一动作的变体 → 收折
    ///   ("Incline/Decline Bench Press" → Bench Press; "Incline/Decline Chest Fly" → Chest Fly).
    /// 仍然排除以下"独立动作" —— 它们是不同动作, 不是同一动作的执行变体, 不该被合并:
    ///   - 限定 ROM / 轨迹 / 模态的不同动作: Floor / Behind-the-Neck / Speed / Romanian / Sumo
    ///   - 独立的下肢花式: Pistol / Sissy / Hack / Zercher / Bulgarian / Cossack / Split / Curtsy …
    ///   - 独立的自重技巧: Diamond / Pike / Handstand / Archer / Commando / Typewriter …
    ///     (Dive Bomber / Med Ball 这两类用户要求收进 Push-Up; 其余自重花式暂留, 待用户确认是否一起收.)
    static let movementModifierTokens: [String] = [
        // 角度 (用户要求收折: Incline/Decline 视作同一动作的角度变体)
        "incline", "decline",
        // 动作模式 (执行花式 — 当前只收用户点名的两类自重 push-up)
        "dive bomber", "dive-bomber",
        // 方向/角度
        "low-to-high", "high-to-low",
        // 锚点高度 (#variant 拆解): High Face Pull / Low Row / Mid Cable Row 折进基础动作.
        // 注: "High Pull" (奥举衍生) 会被剥成 "Pull" 独立成组 — 它已在 Rare 库, 无碰撞.
        "high", "low", "mid",
        // 单侧 / 双侧
        "single-arm", "one-arm", "single arm", "one arm",
        "single-leg", "one-leg", "single leg", "one leg",
        "one-side", "one side", "unilateral", "alternating",
        "two-arm", "two arm", "two-handed", "two handed",
        // 体位 / 支撑 (注意: 不含 floor — Floor Press 是独立动作)
        "seated", "standing", "lying", "prone", "supine",
        "kneeling", "half-kneeling", "half kneeling",
        "chest-supported", "chest supported", "feet-elevated", "feet elevated",
        // 握法
        "wide-grip", "close-grip", "neutral-grip", "reverse-grip",
        "wide grip", "close grip", "neutral grip", "reverse grip",
        "overhand", "underhand", "pronated", "supinated",
        "hammer-grip", "hammer grip", "crush-grip", "crush grip",
        "snatch-grip", "snatch grip", "iso-lateral", "iso lateral",
        // 节奏 / 强度技巧 (同一动作的执行变体)
        "paused", "tempo", "eccentric", "iso-hold", "iso hold",
        "21s", "drop-set", "drop set", "drag",
        // 范围 / 起停
        "deficit", "dead-stop", "dead stop",
        // 路径 / 倾身 (常见于侧平举 / 弯举的执行变体)
        "cross-body", "cross body", "behind-the-back", "behind the back",
        "behind-the-head", "behind the head", "lean-in", "lean in", "leaning", "egyptian",
    ]

    static let movementModifierRegex: NSRegularExpression = {
        // 多词词条放前 (regex alternation 左优先)
        let sorted = movementModifierTokens.sorted { $0.count > $1.count }
        let pat = "(?i)\\b(?:" + sorted.joined(separator: "|") + ")\\b"
        return try! NSRegularExpression(pattern: pat, options: [.caseInsensitive])
    }()

    /// 删运动修饰词 + 收敛空白. 只收敛空格, 不动连字符 (Multi-Joint 等专名保持原样).
    private static func stripMovementModifiers(_ s: String) -> String {
        let range = NSRange(s.startIndex..., in: s)
        var out = movementModifierRegex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: " ")
        out = out.replacingOccurrences(of: " +", with: " ", options: .regularExpression)
                 .trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? s : out
    }

    /// 从 exercise name 提取执行方式修饰标签 (在同 group 内区分变种用).
    ///
    /// 例:
    ///   "Seated Lateral Raise (Dumbbell)"  →  "Seated"
    ///   "Single-Arm Cable Row"             →  "Single-Arm"
    ///   "Close-Grip Bench Press (Smith)"   →  "Close-Grip"
    ///   "Lateral Raise (Dumbbell)"         →  nil  (没有修饰词)
    static func extractedModifier(of exercise: Exercise) -> String? {
        let n = exercise.name
        // 截掉括号部分
        let beforeParen: String
        if let paren = n.firstIndex(of: "(") {
            beforeParen = String(n[..<paren]).trimmingCharacters(in: .whitespaces)
        } else {
            beforeParen = n.trimmingCharacters(in: .whitespaces)
        }
        // 删器械词
        let noEquip = stripEquipmentWords(beforeParen)
        // 删修饰词得到 base
        let baseOnly = stripMovementModifiers(noEquip).trimmingCharacters(in: .whitespaces)
        guard !baseOnly.isEmpty, noEquip.trimmingCharacters(in: .whitespaces) != baseOnly else { return nil }
        // 从 noEquip 中去掉 base 字符串, 剩下的就是修饰词部分
        let noEquipTrimmed = noEquip.trimmingCharacters(in: .whitespaces)
        if let r = noEquipTrimmed.range(of: baseOnly, options: [.caseInsensitive]) {
            var mod = String(noEquipTrimmed[..<r.lowerBound])
                    + String(noEquipTrimmed[r.upperBound...])
            // 只收敛空格, 保留连字符 (Single-Arm 不能变 Single Arm)
            mod = mod.replacingOccurrences(of: " +", with: " ", options: .regularExpression)
                     .trimmingCharacters(in: .whitespaces)
            return mod.isEmpty ? nil : mod
        }
        return nil
    }

    // MARK: - 器械比较 + 括号内容提取 (Variation / Equipment 分段用)

    /// equipment 归一: nil / 空 / "none" 都视作 "other", 大小写不敏感.
    static func normalizedEquipment(_ equipment: String?) -> String {
        let s = (equipment ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        return (s.isEmpty || s == "none") ? "other" : s
    }

    /// 两个动作是否用同一器械 — 判定变种是"动作差异"还是"器械差异"的核心.
    static func sameEquipment(_ a: Exercise, _ b: Exercise) -> Bool {
        normalizedEquipment(a.equipment) == normalizedEquipment(b.equipment)
    }

    /// 取名字第一个 "(" 到最后一个 ")" 之间的内容 (去首尾空白). 无括号 → nil.
    static func parenContent(_ name: String) -> String? {
        guard let o = name.firstIndex(of: "("), let c = name.lastIndex(of: ")"),
              name.index(after: o) < c else { return nil }
        return String(name[name.index(after: o)..<c]).trimmingCharacters(in: .whitespaces)
    }

    /// 括号内容去掉器械词 (Machine / Cable / Smith …) + 清理逗号空白 — 得到"执行方式"短标签.
    /// "Machine, Single-Leg" → "Single-Leg"; "Double Waves" → "Double Waves" (无器械词原样保留).
    static func parenDetail(of exercise: Exercise) -> String? {
        guard let p = parenContent(exercise.name) else { return nil }
        var s = stripEquipmentWords(p)              // 删器械词 (全删空会回退原串)
        s = s.replacingOccurrences(of: " +", with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        return s.isEmpty ? p : s
    }

    /// 器械前缀删除后的基础名 (不删运动修饰词) — 用于判断"某动作是否有无修饰词的同名变种".
    private static func equipmentOnlyBase(of exercise: Exercise) -> String {
        let n = exercise.name
        let beforeParen: String
        if let paren = n.firstIndex(of: "(") {
            beforeParen = String(n[..<paren]).trimmingCharacters(in: .whitespaces)
        } else {
            beforeParen = n.trimmingCharacters(in: .whitespaces)
        }
        return stripEquipmentWords(beforeParen)
    }

    /// 泛运动家族词 (#5) — 单词本身只是个"动作大类", 不是具体动作. 这类词被剥到只剩它自己时,
    /// 说明区分这些动作的恰恰是器械/体位 (Barbell Row ≠ Cable Row ≠ T-Bar Row), 不能全归一坨.
    /// 命中后改用"保留器械、只折叠体位/握法修饰"的 key, 让它们按器械分组.
    /// (Bench Press / Lateral Raise / Leg Press 等是双词具体动作, 不会命中, 行为不变.)
    private static let genericFamilyWords: Set<String> = [
        "row", "rows", "curl", "curls", "raise", "raises",
        "fly", "flye", "flyes", "flies", "press", "extension", "extensions",
        "pulldown", "pulldowns", "pushdown", "pushdowns", "pressdown", "pressdowns",
        "crossover", "crossovers", "shrug", "shrugs", "pullover", "pullovers",
        "kickback", "kickbacks", "pull", "push", "thruster", "thrusters",
    ]

    /// name 去掉第一个 "(" 之后的部分 (= 去括号的前缀).
    private static func beforeParen(_ name: String) -> String {
        if let p = name.firstIndex(of: "(") {
            return String(name[..<p]).trimmingCharacters(in: .whitespaces)
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// Only input families enter the main list. The supplied preview library is
    /// already filtered by query/equipment/muscle. Never refill from an unfiltered
    /// catalog when expanding. Explicit exact-search matches may lead a group;
    /// otherwise reviewed familiarity chooses its representative, independent of pins.
    static func group(_ exercises: [Exercise], preferredExerciseIDs: [String] = [],
                      fullLibrary: [Exercise] = [], previewLibrary: [Exercise] = [],
                      groupByName: Bool = false) -> [ExerciseGroup] {
        let policy = ExerciseSelectionPolicy.shared
        let preferred = Dictionary(preferredExerciseIDs.enumerated().map { ($0.element, $0.offset) },
                                   uniquingKeysWith: min)
        // Browsing folds these movement families together while preserving their
        // separate programming groups for training and load selection.
        func browsingKey(_ exercise: Exercise) -> String {
            if groupByName {
                let raw = exercise.name.split(separator: "(", maxSplits: 1).first.map(String.init) ?? exercise.name
                return "name." + raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            // Catalog rows are one per nameParts.base. Programming groups stay separate
            // for plan generation; this key is browsing and the parameter pickers only.
            if let base = exercise.nameParts?.base, !base.isEmpty {
                return "family." + ExerciseFamilyIndex.slug(base)
            }
            let raw = exercise.name.split(separator: "(", maxSplits: 1).first.map(String.init) ?? exercise.name
            return "family." + ExerciseFamilyIndex.slug(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let previewBuckets = Dictionary(grouping: previewLibrary, by: browsingKey)
        var orderedKeys: [String] = []
        var buckets: [String: [Exercise]] = [:]
        var seenIDs = Set<String>()
        for exercise in exercises where seenIDs.insert(exercise.id).inserted {
            let key = browsingKey(exercise)
            if buckets[key] == nil { orderedKeys.append(key) }
            buckets[key, default: []].append(exercise)
        }
        return orderedKeys.compactMap { key in
            guard let items = buckets[key], !items.isEmpty else { return nil }
            let ranked = policy.sorted(items + (previewBuckets[key] ?? [])).sorted { lhs, rhs in
                let l = preferred[lhs.id] ?? Int.max, r = preferred[rhs.id] ?? Int.max
                return l < r
            }
            guard let canonical = ranked.first else { return nil }
            // Translated names never merge distinct IDs. Count only the scoped
            // members actually available below this entry, including folded ones.
            return ExerciseGroup(baseName: canonical.nameParts?.base ?? baseName(of: canonical),
                                 canonical: canonical,
                                 variants: ranked.filter { $0.id != canonical.id }, familyID: key,
                                 totalVersionCount: fullLibrary.isEmpty ? nil : ranked.count)
        }
    }

    /// Use the complete catalog when a filtered family opens all its versions. A
    /// localized name can collide even when the two concrete IDs have different form.
    static func disambiguationText(for exercise: Exercise, among exercises: [Exercise]) -> String? {
        let collisions = exercises.filter { $0.id != exercise.id && $0.displayName == exercise.displayName }
        guard !collisions.isEmpty else { return nil }
        if exercise.name != exercise.displayName,
           collisions.allSatisfy({ $0.name != exercise.name }) {
            return exercise.name
        }
        // Some original English names also collide (for example strict military
        // stance vs ordinary overhead press). Their existing localized form cues
        // distinguish the movement without exposing database IDs to the user.
        return exercise.simplifiedInstructions.first { cue in
            !cue.isEmpty && collisions.allSatisfy { !$0.simplifiedInstructions.contains(cue) }
        }
    }

    /// In-workout switcher rows. The default version is first inside this one list,
    /// never a separate section. The current exercise is included once even when it
    /// is also the default, and candidates removed by a filter stay removed.
    static func variantMenuRows(defaultVersion: Exercise, candidates: [Exercise], current: Exercise) -> [Exercise] {
        var seen = Set<String>()
        return ([defaultVersion] + candidates + [current]).filter { seen.insert($0.id).inserted }
    }

    /// Same-area switcher rows. Chest heads stay separate because upper and lower
    /// chest are different emphasis, but this catalog splits one rectus target into
    /// upper and lower abs, which hid every crunch, including the machine, from a leg raise.
    static func sameAreaPrimaryTargets(_ muscles: [MuscleGroup]) -> Set<MuscleGroup> {
        var targets = Set(muscles.filter { $0 != .fullBody })
        let rectus: Set<MuscleGroup> = [.abs, .upperAbs, .lowerAbs]
        if !targets.isDisjoint(with: rectus) { targets.formUnion(rectus) }
        return targets
    }

    static func sameAreaAlternatives(for current: Exercise, in library: [Exercise], excluding shown: Set<String> = []) -> [Exercise] {
        let targets = sameAreaPrimaryTargets(current.primaryMuscles)
        guard !targets.isEmpty else { return [] }
        return library.filter { item in
            !shown.contains(item.id) && !targets.isDisjoint(with: item.primaryMuscles)
        }
    }

    /// Exact names/aliases lead a family while broad terms keep its usual representative.
    /// Word-order tolerance accepts "Dumbbell Bench Press" for "Bench Press (Dumbbell)".
    static func exactSearchIDs(in exercises: [Exercise], query: String) -> [String] {
        let words = exerciseSearchWords(query)
        guard !words.isEmpty else { return [] }
        let normalized = words.joined()
        let wordSet = words.sorted()
        return exercises.filter { exercise in
            ([exercise.name, exercise.displayName] + (exercise.aliases ?? [])).contains { name in
                let candidate = exerciseSearchWords(name)
                return candidate.joined() == normalized || (words.count > 1 && candidate.sorted() == wordSet)
            }
        }.map(\.id)
    }

    // MARK: - VariantInfo — variant 词 → "与原动作对比"说明 (#variant 拆解)

    /// 已收录对比说明的 variant token (小写). 详情页用: 动作名拆解出 variant 前缀后,
    /// 逐词查表拼出"这个变体相比原动作强化了什么"的说明. 文案走本地化 key "variant.<token>".
    static let variantInfoTokens: Set<String> = [
        "high","low","mid","incline","decline","seated","standing","lying","kneeling","prone","supine",
        "single-arm","single-leg","alternating","wide-grip","close-grip","neutral-grip","reverse-grip",
        "underhand","overhand","paused","deficit","weighted","assisted","sumo","romanian","bulgarian",
        "goblet","front","overhead","walking","reverse","lateral","tuck","floor","chest-supported",
        "bent-over","dead-stop","split","hammer",
    ]

    /// 把 variant 标签 ("Seated Single-Arm") 拆词查表, 拼接成对比说明. 没命中任何词 → "".
    static func variantComparison(forLabel label: String) -> String {
        let tokens = label.lowercased().split(separator: " ").map(String.init)
        let parts = tokens.compactMap { t -> String? in
            guard variantInfoTokens.contains(t) else { return nil }
            return NSLocalizedString("variant.\(t)", comment: "variant vs base comparison")
        }
        return parts.joined(separator: " ")
    }

    /// orphan group 选 canonical 用的优先级 (越小越优先). 偏好"自由重量 / 自重 / 复合"作为默认,
    /// 把 band / machine / 专项器械往后排. 同 rank 再按 name 字母序保证确定性 (不依赖 JSON 顺序).
    private static func canonicalRank(_ ex: Exercise) -> Int {
        let eq = ex.equipment ?? ""
        let base: Int
        switch eq {
        case "body_only":            base = 0
        case "barbell":              base = 1
        case "dumbbell":             base = 2
        case "cable":                base = 3
        case "machine", "smith_machine": base = 4
        case "kettlebell":           base = 5
        case "band", "resistance_band": base = 8   // band 往后 — 不该当默认
        default:                     base = 6
        }
        // compound 比 isolation 略优先 (基础动作通常是复合)
        let mech = ex.mechanic == .compound ? 0 : 1
        return base * 2 + mech
    }
}

/// One catalog row per `nameParts.base`. Concrete exercises stay the media, muscle and camera source.
/// Load history is family + equipment, so a variation change keeps the curve and a different implement does not.
enum ExerciseFamilyIndex {
    struct EquipmentOption: Identifiable, Hashable {
        var id: String { key }
        let key: String
        let label: String
        let isDefault: Bool
        /// Nil when this implement has no concrete member. The current exercise stays for media.
        let sampleID: String?
    }

    static func slug(_ text: String) -> String {
        var out = ""
        var gap = false
        for scalar in text.lowercased().unicodeScalars {
            if scalar == "'" || scalar == "’" { continue }
            if CharacterSet.alphanumerics.contains(scalar) {
                if gap, !out.isEmpty { out.append("_") }
                gap = false
                out.unicodeScalars.append(scalar)
            } else {
                gap = true
            }
        }
        return out.isEmpty ? "body_only" : out
    }

    static func familyID(for exercise: Exercise) -> String {
        if let base = exercise.nameParts?.base, !base.isEmpty { return slug(base) }
        return slug(ExerciseGrouping.baseName(of: exercise))
    }

    /// Attachment-aware. "Cable / Rope Attachment" and "Cable / V-Bar" stay distinct from plain Cable.
    static func equipmentKey(for exercise: Exercise) -> String {
        let label = exercise.nameParts?.equipment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return label.isEmpty ? "body_only" : slug(label)
    }

    static func loadKey(for exercise: Exercise, override: String? = nil) -> String {
        let equipment = (override?.isEmpty == false) ? slug(override!) : equipmentKey(for: exercise)
        return familyID(for: exercise) + "|" + equipment
    }

    static func recordMatches(_ record: SetRecord, exercise: Exercise, override: String?, library: [String: Exercise]) -> Bool {
        let target = loadKey(for: exercise, override: override)
        if let recorded = library[record.exerciseId] {
            return loadKey(for: recorded, override: record.equipmentOverride) == target
        }
        return record.exerciseId == exercise.id && record.equipmentOverride == override
    }

    static func members(of exercise: Exercise, in library: [Exercise]) -> [Exercise] {
        let id = familyID(for: exercise)
        let found = library.filter { familyID(for: $0) == id }
        return found.isEmpty ? [exercise] : found
    }

    static func canonical(in members: [Exercise]) -> Exercise? {
        ExerciseSelectionPolicy.shared.sorted(members).first
    }

    static func resolve(keepingVariationOf current: Exercise, equipmentKey key: String, in library: [Exercise]) -> Exercise? {
        let family = members(of: current, in: library).filter { equipmentKey(for: $0) == key }
        guard !family.isEmpty else { return nil }
        let variation = current.nameParts?.variation
        if let match = family.first(where: { $0.nameParts?.variation == variation }) { return match }
        if let plain = family.first(where: { $0.nameParts?.variation == nil }) { return plain }
        return ExerciseSelectionPolicy.shared.sorted(family).first
    }

    /// One row per movement variation. Prefer the current implement so the header switch does not change equipment.
    static func variationChoices(for exercise: Exercise, in library: [Exercise]) -> [Exercise] {
        let equip = equipmentKey(for: exercise)
        let grouped = Dictionary(grouping: members(of: exercise, in: library)) { $0.nameParts?.variation ?? "" }
        return grouped.keys.sorted { lhs, rhs in
            if lhs.isEmpty != rhs.isEmpty { return lhs.isEmpty }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }.compactMap { key in
            let items = grouped[key] ?? []
            return items.first { equipmentKey(for: $0) == equip }
                ?? ExerciseSelectionPolicy.shared.sorted(items).first
        }
    }

    static func equipmentOptions(for exercise: Exercise, in library: [Exercise]) -> (supported: [EquipmentOption], other: [EquipmentOption]) {
        let family = members(of: exercise, in: library)
        let defaultKey = canonical(in: family).map { equipmentKey(for: $0) }
        var supported: [EquipmentOption] = []
        var seen = Set<String>()
        for member in ExerciseSelectionPolicy.shared.sorted(family) {
            let key = equipmentKey(for: member)
            guard seen.insert(key).inserted else { continue }
            supported.append(.init(key: key, label: localizedEquipmentLabel(member), isDefault: key == defaultKey, sampleID: member.id))
        }
        if let index = supported.firstIndex(where: \.isDefault), index != 0 {
            supported.insert(supported.remove(at: index), at: 0)
        }
        let taken = Set(supported.map { coarse($0.key) })
        let other = otherCandidates.compactMap { raw -> EquipmentOption? in
            let key = slug(raw)
            guard !taken.contains(coarse(key)) else { return nil }
            return .init(key: key, label: Exercise.equipmentDisplayName(for: raw), isDefault: false, sampleID: nil)
        }
        return (supported, other)
    }

    static func localizedEquipmentLabel(_ exercise: Exercise) -> String {
        let raw = exercise.nameParts?.equipment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty { return Exercise.equipmentDisplayName(for: "body_only") }
        let parts = raw.split(separator: "/", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2 {
            let tail = slug(parts[1]).replacingOccurrences(of: "_attachment", with: "")
            return Exercise.equipmentDisplayName(for: slug(parts[0])) + " / " + Exercise.equipmentDisplayName(for: tail)
        }
        return Exercise.equipmentDisplayName(for: slug(raw))
    }

    static func variationLabel(_ exercise: Exercise) -> String {
        guard let variation = exercise.nameParts?.variation, !variation.isEmpty else {
            return NSLocalizedString("Default", comment: "Exercise variation matching the family's plain version")
        }
        let name = exercise.displayName
        let code = LanguageManager.currentLanguageCode
        let base = exercise.nameParts?.localizedBase?[code] ?? exercise.nameParts?.localizedBase?["en"] ?? ""
        if !base.isEmpty, let range = name.range(of: base) {
            let rest = name.replacingCharacters(in: range, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ()（）·,，"))
            if !rest.isEmpty { return rest }
        }
        return variation
    }

    static func valueLabel(for exercise: Exercise, override: String?, in library: [Exercise]) -> String {
        if let override, !override.isEmpty { return Exercise.equipmentDisplayName(for: override) }
        let label = localizedEquipmentLabel(exercise)
        let canon = canonical(in: members(of: exercise, in: library))
        if let canon, equipmentKey(for: canon) == equipmentKey(for: exercise) {
            return String(format: NSLocalizedString("Default (%@)", comment: "Unchanged equipment, with the implement name"), label)
        }
        return label
    }

    static func cardTitle(for exercise: Exercise) -> String {
        guard let parts = exercise.nameParts else { return PlayerExerciseTitleParts(exercise.displayName).title }
        let code = LanguageManager.currentLanguageCode
        let raw = parts.localizedBase?[code] ?? parts.localizedBase?["en"] ?? parts.base
        let prefix = raw.prefix { $0 != "(" && $0 != "（" }.trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? raw : prefix
    }

    static func cardSubtitle(for exercise: Exercise, override: String?, in library: [Exercise]) -> String? {
        guard exercise.nameParts != nil else { return PlayerExerciseTitleParts(exercise.displayName).subtitle }
        var parts: [String] = []
        if exercise.nameParts?.variation?.isEmpty == false { parts.append(variationLabel(exercise)) }
        parts.append(valueLabel(for: exercise, override: override, in: library))
        return parts.joined(separator: " · ")
    }

    private static let otherCandidates = [
        "barbell", "dumbbell", "kettlebell", "cable", "machine", "smith_machine",
        "ez_curl_bar", "trap_bar", "resistance_band", "pull_up_bar", "rings", "trx",
        "medicine_ball", "body_only", "other",
    ]

    private static func coarse(_ key: String) -> String {
        switch key {
        case "band", "resistance_band": return "band"
        case "ez_bar", "ez_curl_bar": return "ez_bar"
        case "rings", "gymnastic_rings": return "rings"
        case "body_only", "bodyweight": return "body_only"
        default: return key
        }
    }
}

// MARK: - 中英混排显示名排序

/// 动作显示名排序 — 解决中英混排"字母序观感"问题:
/// zh 环境下有中文名的动作排前面 (按拼音), 没翻译的英文名排后面 (按字母),
/// 两种文字不再按拼音/字母交叉穿插. 纯英文环境所有名字同一桶, 行为不变.
enum ExerciseNameSort {
    static func precedes(_ a: String, _ b: String) -> Bool {
        let ha = containsHan(a), hb = containsHan(b)
        if ha != hb { return ha }   // 中文名在前
        return a.localizedStandardCompare(b) == .orderedAscending
    }

    /// 任意位置含汉字 ⇒ 中文名. 不能只看首字符 — 库里有 33 个数字/拉丁开头的真中文名
    /// ("T杠划船" "21次弯举" "45度背伸" "TRX划船"…), 按首字符判会被错丢进英文桶垫底.
    /// isIdeographic 覆盖 CJK 统一表意全集 (基本区 + 扩展 + 兼容区).
    private static func containsHan(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.properties.isIdeographic }
    }
}
