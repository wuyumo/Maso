import Foundation

/// Deterministic muscle coverage for newly generated plans.
/// User focus, avoid, and other selection preferences outrank these defaults.
/// Saved plans never enter this path.
enum TrainingPlanRules {
    enum DayKind: String, Equatable {
        case fullBody, upper, lower, push, pull, legs
    }

    static func kinds(forDays days: Int) -> [DayKind] {
        switch min(7, max(1, days)) {
        case 1...3: return Array(repeating: .fullBody, count: max(1, min(3, days)))
        case 4: return [.upper, .lower, .upper, .lower]
        case 5: return [.upper, .lower, .pull, .push, .legs]
        case 6: return [.push, .pull, .legs, .push, .pull, .legs]
        default: return [.upper, .lower, .push, .pull, .legs, .upper, .lower]
        }
    }

    /// Session length wins when it is set. "No target" keeps the exercises-per-plan stepper.
    static func exerciseCap(_ settings: UserSettings) -> Int {
        if let minutes = settings.trainingSessionMinutes, minutes > 0 {
            return max(1, min(8, TrainingSessionLength.exerciseLimit(for: minutes)))
        }
        return max(1, min(8, settings.exercisesPerSession))
    }

    static func prioritySections(days: Int, index: Int) -> [MuscleGroup] {
        let kinds = kinds(forDays: days)
        let kind = kinds.indices.contains(index) ? kinds[index] : .fullBody
        switch kind {
        case .fullBody: return [.chest, .back, .legs, .shoulders, .arms, .core]
        case .upper: return [.chest, .back, .shoulders, .arms]
        case .lower, .legs: return [.legs, .core]
        case .push: return [.chest, .shoulders, .arms]
        case .pull: return [.back, .shoulders, .arms]
        }
    }

    static func promptParagraph(days: Int) -> String {
        let count = min(7, max(1, days))
        let shape: String
        switch count {
        case 1...3:
            shape = "Every routine is full-body. The first three exercises cover a chest compound, a back compound (vertical or horizontal pull), and a legs compound. Then fill shoulders, then arms, then core. A 1-2 day plan with 8 exercises may add one extra major-muscle movement. Do not add that extra major on a 3-day plan or on a 6-7 day plan."
        case 4:
            shape = "Order the routines Upper, Lower, Upper, Lower for Monday, Tuesday, Thursday, Saturday. The lower day after an upper day starts with a squat-pattern lift and must not include a heavy conventional deadlift."
        case 5:
            shape = "Order the routines Upper, Lower, Pull, Push, Legs for Monday, Tuesday, Thursday, Friday, Saturday. Do not use Upper, Lower, Legs, Push, Pull."
        case 6:
            shape = "Order the routines Push, Pull, Legs, Push, Pull, Legs. Never train the same major on consecutive routines. Keep one compound per major muscle; do not add a second chest, back, or legs compound the way a 2-day plan does."
        default:
            shape = "Order the routines Upper, Lower, Push, Pull, Legs, Upper, Lower. A stable 2-3 day gap is impossible; only avoid the same major on consecutive routines, and do not add a second major-muscle compound."
        }
        return """
        - DEFAULT WEEKLY STRUCTURE (\(count) training days): \(shape) If two consecutive routines train chest, back, or legs, emphasize a different pattern (flat vs incline press, vertical vs horizontal pull, squat vs hinge). If the next routine is legs, that pull day must not include a heavy deadlift. A chosen focus muscle, an avoided muscle, or another explicit exercise preference outranks this default: keep the override, and use only leftover slots for the default coverage. When the exercise limit is 3, a full-body routine still keeps chest, back, and legs.
        """
    }

    static func hasOverride(settings: UserSettings, intent: LocalRoutineRules.Intent = .init()) -> Bool {
        let focus = focusSections(settings: settings, intent: intent)
        return !focus.isEmpty || !intent.avoidSections.isEmpty
    }

    static func bansHeavyDeadlift(index: Int, days: Int) -> Bool {
        let week = kinds(forDays: days)
        guard week.indices.contains(index) else { return false }
        let previous = index > 0 ? week[index - 1] : nil
        let next = index + 1 < week.count ? week[index + 1] : nil
        if week[index] == .lower, previous == .upper { return true }
        if week[index] == .pull, next == .legs || next == .lower { return true }
        return false
    }

    static func isHeavyDeadlift(_ exercise: Exercise) -> Bool {
        let group = ExerciseSelectionPolicy.shared.programmingGroupID(for: exercise)
        return group.hasPrefix("deadlift.") && !group.contains("romanian")
    }

    static func section(of exercise: Exercise) -> MuscleGroup? {
        LocalRoutineRules.strengthSection(of: exercise)
    }

    /// Emphasis pattern used for adjacent-day stagger. Calves stay off the squat/hinge axis.
    static func pattern(of exercise: Exercise) -> String {
        let meta = ExerciseSelectionPolicy.shared.metadata(for: exercise)
        guard let section = section(of: exercise) else { return meta.role }
        switch section {
        case .chest:
            let group = meta.programmingGroupID
            if exercise.id.contains("incline") || group.contains("incline") { return "incline" }
            if exercise.id.contains("decline") || group.contains("decline") { return "decline" }
            return "flat"
        case .back:
            if meta.role == "vertical_pull" || meta.pattern == "pull_vertical" { return "vertical" }
            if meta.role == "horizontal_pull" || meta.pattern == "pull_horizontal" { return "horizontal" }
            return meta.role
        case .legs:
            if meta.role == "plantar_flexion" || exercise.id.contains("calf") { return "calf" }
            if meta.role == "hip_hinge" || meta.pattern == "hinge" { return "hinge" }
            if meta.pattern == "lunge" { return "lunge" }
            if meta.role == "knee_dominant" || meta.pattern == "squat" { return "squat" }
            return meta.role
        case .shoulders:
            return meta.role == "rear_deltoid" ? "rear" : meta.role
        default:
            return meta.role
        }
    }

    static func matches(_ plan: Plan, kind: DayKind, exById: [String: Exercise]) -> Bool {
        let exercises = plan.steps.compactMap { exById[$0.exerciseId] }
        func has(_ section: MuscleGroup, compound: Bool = false, pattern: String? = nil) -> Bool {
            exercises.contains { exercise in
                self.section(of: exercise) == section
                    && (!compound || exercise.mechanic == .compound)
                    && (pattern == nil || self.pattern(of: exercise) == pattern)
            }
        }
        switch kind {
        case .fullBody:
            guard exercises.count >= 3 else { return true }
            return has(.chest, compound: true) && has(.back, compound: true) && has(.legs, compound: true)
        case .upper:
            return has(.chest, compound: true) && has(.back, compound: true) && !has(.legs, compound: true)
        case .lower, .legs:
            return has(.legs, compound: true, pattern: "squat") && has(.legs, compound: true, pattern: "hinge")
                && !has(.chest, compound: true) && !has(.back, compound: true)
        case .push:
            return has(.chest, compound: true) && !has(.back, compound: true) && !has(.legs, compound: true)
        case .pull:
            return has(.back, compound: true) && !has(.chest, compound: true) && !has(.legs, compound: true)
        }
    }

    /// Feedback for one model retry. Nil when the pool cannot physically satisfy the shape.
    static func issues(plans: [Plan], days: Int, cap: Int, exById: [String: Exercise], pool: [Exercise]) -> String? {
        let week = kinds(forDays: days)
        guard plans.count == week.count else { return nil }
        var lines: [String] = []
        for (index, plan) in plans.enumerated() {
            let kind = week[index]
            let minimum = kind == .fullBody ? 3 : (kind == .push || kind == .pull ? 1 : 2)
            if cap >= minimum, !matches(plan, kind: kind, exById: exById), poolCanSatisfy(kind, pool: pool) {
                lines.append("Routine \(index + 1) does not match \(label(kind)).")
            }
            if bansHeavyDeadlift(index: index, days: days),
               plan.steps.contains(where: { exById[$0.exerciseId].map(isHeavyDeadlift) == true }) {
                lines.append("Routine \(index + 1) must not include a heavy deadlift.")
            }
            if days >= 6 {
                if compoundCount(plan, section: .chest, pattern: nil, exById: exById) > 1 {
                    lines.append("Routine \(index + 1) has a second chest compound. Keep one.")
                }
                if compoundCount(plan, section: .back, pattern: nil, exById: exById) > 1 {
                    lines.append("Routine \(index + 1) has a second back compound. Keep one.")
                }
            }
        }
        if days <= 3 || days >= 4 {
            for index in plans.indices.dropFirst() {
                for section in [MuscleGroup.chest, .back, .legs] {
                    guard let previous = emphasis(plans[index - 1], section: section, exById: exById),
                          let current = emphasis(plans[index], section: section, exById: exById),
                          previous == current,
                          poolHasAlternate(section: section, pattern: current, pool: pool) else { continue }
                    lines.append("Routines \(index) and \(index + 1) repeat the same \(section.rawValue) pattern. Use a different one.")
                }
            }
        }
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: " ") + " Required order: " + week.map(label).joined(separator: ", ") + "."
    }

    /// Keep required majors when a duration note shortens a plan that has no focus or avoid override.
    static func frontLoad(_ steps: [PlanStep], cap: Int, kind: DayKind, days: Int, exById: [String: Exercise]) -> [PlanStep] {
        guard cap > 0 else { return [] }
        var remaining = steps
        var picked: [PlanStep] = []
        var used = Set<String>()
        let policy = ExerciseSelectionPolicy.shared
        for slot in slots(kind: kind, variant: 0, days: days, cap: cap) {
            if picked.count >= cap { break }
            guard let index = remaining.firstIndex(where: { step in
                guard let exercise = exById[step.exerciseId] else { return false }
                return matches(exercise, slot: slot, exactPattern: false, banDeadlift: false)
                    && !used.contains(policy.programmingGroupID(for: exercise))
            }) else { continue }
            let step = remaining.remove(at: index)
            if let exercise = exById[step.exerciseId] { used.insert(policy.programmingGroupID(for: exercise)) }
            picked.append(step)
        }
        for step in remaining where picked.count < cap { picked.append(step) }
        return Array(picked.prefix(cap))
    }

    static func apply(
        _ plans: [Plan], days: Int, settings: UserSettings, exById: [String: Exercise],
        intent: LocalRoutineRules.Intent = .init(), familiarExerciseIDs: Set<String> = []
    ) -> [Plan] {
        let week = kinds(forDays: days)
        let cap = intent.maxExercises ?? exerciseCap(settings)
        let focus = focusSections(settings: settings, intent: intent)
        let avoid = intent.avoidSections
        let policy = ExerciseSelectionPolicy.shared
        let pool = policy.generationCandidates(
            from: Array(exById.values).filter { LocalRoutineRules.isStrengthMain($0) && $0.category.countsAsStrengthWork },
            settings: settings, maxPerProgrammingGroup: Int.max,
            preferredIDs: Set(settings.favoriteExerciseIds), familiarIDs: familiarExerciseIDs)
        var built: [Plan] = []
        built.reserveCapacity(plans.count)
        for (index, plan) in plans.enumerated() {
            let kind = week.indices.contains(index) ? week[index] : .fullBody
            let variant = week.prefix(index).filter { $0 == kind }.count
            let ban = bansHeavyDeadlift(index: index, days: days)
            var copy = plan
            var steps = assemble(
                existing: plan.steps, kind: kind, variant: variant, days: days, cap: cap,
                focus: focus, avoid: avoid, banDeadlift: ban, pool: pool, exById: exById,
                settings: settings, token: plan.id)
            if index > 0, focus.isEmpty {
                steps = stagger(steps, previous: built[index - 1].steps, pool: pool, exById: exById,
                                settings: settings, banDeadlift: ban, token: plan.id)
            }
            copy.steps = steps
            if focus.isEmpty && avoid.isEmpty {
                copy = annotateUnmet(copy, kind: kind, cap: cap, avoid: avoid, pool: pool, exById: exById)
            }
            built.append(copy)
        }
        return built
    }

    // MARK: - private

    private struct Slot {
        var section: MuscleGroup
        var compound: Bool
        var pattern: String?
    }

    private static func focusSections(settings: UserSettings, intent: LocalRoutineRules.Intent) -> Set<MuscleGroup> {
        var focus = Set(settings.wantStrengthen.map { $0.section ?? $0 })
        focus.formUnion(intent.focusSections)
        focus.subtract(intent.avoidSections)
        return focus
    }

    private static func slots(kind: DayKind, variant: Int, days: Int, cap: Int) -> [Slot] {
        let chest = ["flat", "incline", "decline"][variant % 3]
        let back = variant % 2 == 0 ? "vertical" : "horizontal"
        let legs = variant % 2 == 0 ? "squat" : "hinge"
        switch kind {
        case .fullBody:
            var list = [
                Slot(section: .chest, compound: true, pattern: chest),
                Slot(section: .back, compound: true, pattern: back),
                Slot(section: .legs, compound: true, pattern: legs),
                Slot(section: .shoulders, compound: false, pattern: nil),
                Slot(section: .arms, compound: false, pattern: nil),
                Slot(section: .core, compound: false, pattern: nil),
            ]
            if days <= 2, cap >= 8 {
                list.append(variant % 2 == 0
                    ? Slot(section: .back, compound: true, pattern: "horizontal")
                    : Slot(section: .chest, compound: true, pattern: chest == "incline" ? "flat" : "incline"))
            }
            return list
        case .upper:
            return [
                Slot(section: .chest, compound: true, pattern: chest),
                Slot(section: .back, compound: true, pattern: back),
                Slot(section: .shoulders, compound: false, pattern: nil),
                Slot(section: .arms, compound: false, pattern: nil),
            ]
        case .lower, .legs:
            return [
                Slot(section: .legs, compound: true, pattern: "squat"),
                Slot(section: .legs, compound: true, pattern: "hinge"),
                Slot(section: .legs, compound: false, pattern: "calf"),
                Slot(section: .core, compound: false, pattern: nil),
            ]
        case .push:
            return [
                Slot(section: .chest, compound: true, pattern: chest),
                Slot(section: .shoulders, compound: false, pattern: nil),
                Slot(section: .arms, compound: false, pattern: nil),
            ]
        case .pull:
            return [
                Slot(section: .back, compound: true, pattern: back),
                Slot(section: .shoulders, compound: false, pattern: "rear"),
                Slot(section: .arms, compound: false, pattern: nil),
            ]
        }
    }

    private static func accessories(kind: DayKind) -> [Slot] {
        switch kind {
        case .fullBody, .upper, .push:
            return [
                Slot(section: .shoulders, compound: false, pattern: nil),
                Slot(section: .arms, compound: false, pattern: nil),
                Slot(section: .core, compound: false, pattern: nil),
            ]
        case .lower, .legs:
            return [
                Slot(section: .legs, compound: false, pattern: "calf"),
                Slot(section: .core, compound: false, pattern: nil),
            ]
        case .pull:
            return [
                Slot(section: .shoulders, compound: false, pattern: "rear"),
                Slot(section: .arms, compound: false, pattern: nil),
            ]
        }
    }

    private static func assemble(
        existing: [PlanStep], kind: DayKind, variant: Int, days: Int, cap: Int,
        focus: Set<MuscleGroup>, avoid: Set<MuscleGroup>, banDeadlift: Bool,
        pool: [Exercise], exById: [String: Exercise], settings: UserSettings, token: String
    ) -> [PlanStep] {
        let policy = ExerciseSelectionPolicy.shared
        var used = Set<String>()
        var chosen: [PlanStep] = []
        func claim(_ exercise: Exercise, step: PlanStep) {
            used.insert(policy.programmingGroupID(for: exercise))
            chosen.append(step)
        }
        func pick(_ slot: Slot, exact: Bool) -> PlanStep? {
            let existingHit = existing.first { step in
                guard let exercise = exById[step.exerciseId] else { return false }
                return matches(exercise, slot: slot, exactPattern: exact, banDeadlift: banDeadlift)
                    && !avoid.contains(slot.section)
                    && !used.contains(policy.programmingGroupID(for: exercise))
            }
            if let existingHit, let exercise = exById[existingHit.exerciseId] {
                return existingHit.exerciseId == exercise.id ? existingHit : nil
            }
            if let exercise = pool.first(where: { exercise in
                matches(exercise, slot: slot, exactPattern: exact, banDeadlift: banDeadlift)
                    && !avoid.contains(slot.section)
                    && !used.contains(policy.programmingGroupID(for: exercise))
            }) {
                return makeStep(exercise, settings: settings, index: chosen.count, token: token)
            }
            return nil
        }
        func take(_ slot: Slot) -> PlanStep? { pick(slot, exact: true) ?? pick(slot, exact: false) }
        if !focus.isEmpty {
            for section in focus.sorted(by: { $0.rawValue < $1.rawValue }) where chosen.count < cap {
                let slot = Slot(section: section, compound: false, pattern: nil)
                if let step = take(slot), let exercise = exById[step.exerciseId] { claim(exercise, step: step) }
            }
        }
        for slot in slots(kind: kind, variant: variant, days: days, cap: cap) where chosen.count < cap {
            if avoid.contains(slot.section) { continue }
            if let step = take(slot), let exercise = exById[step.exerciseId] { claim(exercise, step: step) }
        }
        var spins = 0
        while chosen.count < cap && spins < 8 {
            let before = chosen.count
            for slot in accessories(kind: kind) where chosen.count < cap {
                if avoid.contains(slot.section) { continue }
                if let step = take(slot), let exercise = exById[step.exerciseId] { claim(exercise, step: step) }
            }
            if chosen.count == before { break }
            spins += 1
        }
        return Array(chosen.prefix(cap))
    }

    private static func matches(_ exercise: Exercise, slot: Slot, exactPattern: Bool, banDeadlift: Bool) -> Bool {
        guard LocalRoutineRules.isStrengthMain(exercise), exercise.category.countsAsStrengthWork else { return false }
        guard section(of: exercise) == slot.section else { return false }
        if banDeadlift && isHeavyDeadlift(exercise) { return false }
        if slot.section == .back && slot.compound {
            let pull = pattern(of: exercise)
            guard pull == "vertical" || pull == "horizontal" else { return false }
        }
        if slot.compound && exercise.mechanic != .compound { return false }
        if exactPattern, let wanted = slot.pattern, pattern(of: exercise) != wanted { return false }
        if slot.pattern == "calf" && pattern(of: exercise) != "calf" { return false }
        if slot.pattern == "rear" && exactPattern && pattern(of: exercise) != "rear" { return false }
        return true
    }

    private static func stagger(
        _ steps: [PlanStep], previous: [PlanStep], pool: [Exercise], exById: [String: Exercise],
        settings: UserSettings, banDeadlift: Bool, token: String
    ) -> [PlanStep] {
        var steps = steps
        let policy = ExerciseSelectionPolicy.shared
        var used = Set(steps.compactMap { exById[$0.exerciseId].map { policy.programmingGroupID(for: $0) } })
        for section in [MuscleGroup.chest, .back, .legs] {
            guard let previousPattern = emphasis(previous, section: section, exById: exById),
                  let index = steps.firstIndex(where: { step in
                      guard let exercise = exById[step.exerciseId] else { return false }
                      return self.section(of: exercise) == section && exercise.mechanic == .compound
                          && pattern(of: exercise) == previousPattern
                  }),
                  let replacement = pool.first(where: { exercise in
                      self.section(of: exercise) == section && exercise.mechanic == .compound
                          && pattern(of: exercise) != previousPattern
                          && !(banDeadlift && isHeavyDeadlift(exercise))
                          && !used.contains(policy.programmingGroupID(for: exercise))
                          && LocalRoutineRules.isStrengthMain(exercise)
                  }) else { continue }
            if let previousExercise = exById[steps[index].exerciseId] {
                used.remove(policy.programmingGroupID(for: previousExercise))
            }
            used.insert(policy.programmingGroupID(for: replacement))
            steps[index] = makeStep(replacement, settings: settings, index: index, token: token)
        }
        return steps
    }

    private static func emphasis(_ plan: Plan, section: MuscleGroup, exById: [String: Exercise]) -> String? {
        emphasis(plan.steps, section: section, exById: exById)
    }

    private static func emphasis(_ steps: [PlanStep], section: MuscleGroup, exById: [String: Exercise]) -> String? {
        for step in steps {
            guard let exercise = exById[step.exerciseId], self.section(of: exercise) == section,
                  exercise.mechanic == .compound else { continue }
            return pattern(of: exercise)
        }
        return nil
    }

    private static func annotateUnmet(
        _ plan: Plan, kind: DayKind, cap: Int, avoid: Set<MuscleGroup>, pool: [Exercise], exById: [String: Exercise]
    ) -> Plan {
        let required: [MuscleGroup]
        switch kind {
        case .fullBody: required = cap >= 3 ? [.chest, .back, .legs] : []
        case .upper: required = cap >= 2 ? [.chest, .back] : []
        case .lower, .legs: required = cap >= 1 ? [.legs] : []
        case .push: required = [.chest]
        case .pull: required = [.back]
        }
        let present = Set(plan.steps.compactMap { exById[$0.exerciseId].flatMap(section(of:)) })
        let missing = required.filter { section in
            !present.contains(section) && !avoid.contains(section)
                && !pool.contains { self.section(of: $0) == section && $0.mechanic == .compound }
        }
        guard !missing.isEmpty else { return plan }
        var copy = plan
        var labels = copy.constraints ?? []
        let unmet = PlanConstraint(kind: .unmet, value: "coverage",
            label: NSLocalizedString("Major-muscle coverage is not met", comment: "plan constraint — coverage could not be completed"))
        if !labels.contains(where: { $0.id == unmet.id }) { labels.append(unmet) }
        copy.constraints = labels
        return copy
    }

    private static func makeStep(_ exercise: Exercise, settings: UserSettings, index: Int, token: String) -> PlanStep {
        let isolation = exercise.mechanic == .isolation
        let reps = isolation ? settings.trainingGoal.defaultRepsForIsolation() : settings.trainingGoal.defaultRepsForCompound()
        return PlanStep(
            id: "rule-\(token)-\(exercise.id)-\(index)", exerciseId: exercise.id,
            sets: max(1, settings.defaultSetsPerExercise), reps: reps, weight: nil,
            restBetweenSets: settings.trainingGoalKind.recommendedRestSeconds(), rest: 0)
    }

    private static func compoundCount(_ plan: Plan, section: MuscleGroup, pattern: String?, exById: [String: Exercise]) -> Int {
        plan.steps.filter { step in
            guard let exercise = exById[step.exerciseId], self.section(of: exercise) == section,
                  exercise.mechanic == .compound else { return false }
            return pattern == nil || self.pattern(of: exercise) == pattern
        }.count
    }

    private static func poolCanSatisfy(_ kind: DayKind, pool: [Exercise]) -> Bool {
        func has(_ section: MuscleGroup, pattern: String? = nil) -> Bool {
            pool.contains { exercise in
                self.section(of: exercise) == section && exercise.mechanic == .compound
                    && (pattern == nil || self.pattern(of: exercise) == pattern)
            }
        }
        switch kind {
        case .fullBody: return has(.chest) && has(.back) && has(.legs)
        case .upper: return has(.chest) && has(.back)
        case .lower, .legs: return has(.legs, pattern: "squat") && has(.legs, pattern: "hinge")
        case .push: return has(.chest)
        case .pull: return has(.back, pattern: "vertical") || has(.back, pattern: "horizontal")
        }
    }

    private static func poolHasAlternate(section: MuscleGroup, pattern: String, pool: [Exercise]) -> Bool {
        pool.contains { exercise in
            self.section(of: exercise) == section && exercise.mechanic == .compound && self.pattern(of: exercise) != pattern
        }
    }

    private static func label(_ kind: DayKind) -> String {
        switch kind {
        case .fullBody: return "full-body"
        case .upper: return "upper"
        case .lower: return "lower"
        case .push: return "push"
        case .pull: return "pull"
        case .legs: return "legs"
        }
    }
}
