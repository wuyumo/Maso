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
        intent: LocalRoutineRules.Intent = .init(), familiarExerciseIDs: Set<String> = [],
        assessWeeklyVolume: Bool = true
    ) -> [Plan] {
        let week = kinds(forDays: days)
        let cap = intent.maxExercises ?? exerciseCap(settings)
        let focus = focusSections(settings: settings, intent: intent)
        let avoid = intent.avoidSections
        let policy = ExerciseSelectionPolicy.shared
        let settings = LocalRoutineRules.settingsApplyingEquipmentIntent(settings, intent: intent)
        let pinned = Set(settings.favoriteExerciseIds)
        let preferred = pinned.union(familiarExerciseIDs).union(settings.preferredVariantByProgrammingGroup?.values.map { $0 } ?? [])
        let pool = policy.generationCandidates(
            from: Array(exById.values).filter { LocalRoutineRules.isStrengthMain($0) && $0.category.countsAsStrengthWork },
            settings: settings, maxPerProgrammingGroup: Int.max,
            preferredIDs: pinned, familiarIDs: familiarExerciseIDs, preferLengthenedLoading: true)
        let equipment = Set(settings.availableEquipment)
        var built: [Plan] = []
        built.reserveCapacity(plans.count)
        for (index, plan) in plans.enumerated() {
            let kind = week.indices.contains(index) ? week[index] : .fullBody
            let variant = week.prefix(index).filter { $0 == kind }.count
            let ban = bansHeavyDeadlift(index: index, days: days)
            var copy = plan
            let existing = plan.steps.filter { step in
                guard let exercise = exById[step.exerciseId], let muscle = section(of: exercise) else { return false }
                return !avoid.contains(muscle) && !(ban && isHeavyDeadlift(exercise))
                    && policy.equipmentAllows(exercise, selected: equipment, environment: settings.trainingEnvironment)
            }
            var steps = assemble(
                existing: existing, kind: kind, variant: variant, days: days, cap: cap,
                focus: focus, avoid: avoid, banDeadlift: ban, pool: pool, exById: exById,
                settings: settings, token: plan.id, preferred: preferred,
                preserveExisting: plan.preservesExerciseVariants == true || intent.requestsCoverage,
                keepCoverage: intent.requestsCoverage)
            if steps.isEmpty { steps = Array(existing.prefix(cap)) }
            if index > 0, focus.isEmpty, plan.preservesExerciseVariants != true {
                steps = stagger(steps, previous: built[index - 1].steps, pool: pool, exById: exById,
                                settings: settings, banDeadlift: ban, token: plan.id)
            }
            copy.steps = prescribe(steps, settings: settings, exById: exById)
            // Exercise selection is complete. A later presentation projection must keep these variants.
            copy.preservesExerciseVariants = true
            if focus.isEmpty && avoid.isEmpty {
                copy = annotateUnmet(copy, kind: kind, cap: cap, avoid: avoid, pool: pool, exById: exById)
            }
            built.append(copy)
        }
        guard assessWeeklyVolume, settings.trainingGoalKind == .buildMuscle || settings.trainingGoalKind == .loseFat else {
            return built
        }
        return balanceWeeklyVolume(built, settings: settings, intent: intent, focus: focus, exById: exById)
    }

    static func prescribe(
        _ steps: [PlanStep], settings: UserSettings, exById: [String: Exercise], preserveTargets: Bool = false
    ) -> [PlanStep] {
        let goal = settings.trainingGoalKind
        return steps.map { original in
            guard let exercise = exById[original.exerciseId], exercise.category.countsAsStrengthWork,
                  LocalRoutineRules.isStrengthMain(exercise) else { return original }
            var step = original
            step.targetRIR = 1...3
            step.restBetweenSets = goal.routineRestSeconds(compound: exercise.mechanic == .compound)
            if preserveTargets { return step }
            if step.duration == nil, step.setReps?.contains(where: { $0 != nil }) != true {
                let range = goal.loading.routineRepRange(isolation: exercise.mechanic == .isolation)
                step.reps = range.lowerBound
                step.prescribedRepRange = range
                step.markSuggested("reps", value: Double(range.lowerBound), source: .preference)
            }
            let floor = goal.recommendedSetsFloor()
            step.sets = goal == .generalFitness ? min(step.sets, floor) : max(step.sets, floor)
            if goal == .buildMuscle || goal == .loseFat {
                step.sets = min(step.sets, max(5, settings.defaultSetsPerExercise))
            }
            step.markSuggested("sets", value: Double(step.sets), source: .preference)
            return step
        }
    }

    static let weeklyVolumeFloor = 10
    static let weeklyVolumeCeiling = 20

    private static func volumeSection(_ step: PlanStep, exById: [String: Exercise]) -> MuscleGroup? {
        guard step.targetRIR != nil, step.reps != nil || step.duration != nil || step.hasPerSetOverrides else { return nil }
        return exById[step.exerciseId].flatMap(section(of:))
    }

    static func hardSetTotals(_ plans: [Plan], exById: [String: Exercise]) -> [MuscleGroup: Int] {
        var totals = Dictionary(uniqueKeysWithValues: LocalRoutineRules.majorSections.map { ($0, 0) })
        for step in plans.flatMap(\.steps) {
            guard let muscle = volumeSection(step, exById: exById) else { continue }
            totals[muscle, default: 0] += max(0, step.sets)
        }
        return totals
    }

    private static func balanceWeeklyVolume(
        _ plans: [Plan], settings: UserSettings, intent: LocalRoutineRules.Intent,
        focus: Set<MuscleGroup>, exById: [String: Exercise]
    ) -> [Plan] {
        var plans = plans
        let minutes = intent.sessionMinutes ?? settings.trainingSessionMinutes
        let budget = minutes.flatMap { $0 > 0 ? max(0, $0 - 5) * 60 : nil }
        let compoundMajors: Set<MuscleGroup> = [.chest, .back, .legs]
        let priority = compoundMajors.union(focus)
        let targets = LocalRoutineRules.majorSections.filter { !intent.avoidSections.contains($0) }
        let perExerciseLimit = max(5, settings.defaultSetsPerExercise)

        func isCompound(_ step: PlanStep) -> Bool { exById[step.exerciseId]?.mechanic == .compound }
        func canDropAccessory(_ step: PlanStep) -> Bool {
            let muscle = exById[step.exerciseId].flatMap(section(of:))
            return !intent.requestsCoverage && !isCompound(step)
                && muscle.map { !focus.contains($0) } != false
                && !settings.favoriteExerciseIds.contains(step.exerciseId)
                && settings.preferredVariantByProgrammingGroup?.values.contains(step.exerciseId) != true
        }
        func seconds(_ steps: [PlanStep]) -> Int {
            steps.enumerated().reduce(0) { total, item in
                let (index, step) = item
                let work = step.duration ?? max(40, (step.repRange?.upperBound ?? step.reps ?? 0) * 3)
                let transition = index == 0 ? 0 : settings.defaultBetweenExerciseRestSeconds
                return total + step.sets * work + max(0, step.sets - 1) * step.restBetweenSets + transition
            }
        }
        func fits(_ steps: [PlanStep]) -> Bool { budget.map { seconds(steps) <= $0 } ?? true }

        for day in plans.indices {
            var steps = plans[day].steps
            while !fits(steps) {
                if steps.count > 1, let accessory = steps.lastIndex(where: canDropAccessory) {
                    steps.remove(at: accessory)
                } else if let largest = steps.indices.filter({ steps[$0].sets > 1 })
                    .max(by: { steps[$0].sets < steps[$1].sets }) {
                    steps[largest].sets -= 1
                } else { break }
            }
            plans[day].steps = steps
        }

        var totals = hardSetTotals(plans, exById: exById)
        for muscle in targets {
            while totals[muscle, default: 0] > weeklyVolumeCeiling {
                let candidates = plans.indices.flatMap { day in
                    plans[day].steps.indices.compactMap { index -> (day: Int, index: Int, sets: Int)? in
                        let step = plans[day].steps[index]
                        guard volumeSection(step, exById: exById) == muscle,
                              step.sets > 1 || plans[day].steps.count > 1 else { return nil }
                        return (day, index, step.sets)
                    }
                }
                guard let excess = candidates.max(by: { $0.sets < $1.sets }) else { break }
                if excess.sets > 1 {
                    plans[excess.day].steps[excess.index].sets -= 1
                } else {
                    plans[excess.day].steps.remove(at: excess.index)
                }
                totals[muscle, default: 0] -= 1
            }
        }

        // Give the lowest-volume priority muscle the next available set. Only trade
        // an optional accessory when more work for a priority muscle fits in its place.
        var blocked: Set<MuscleGroup> = []
        while let muscle = targets.filter({ totals[$0, default: 0] < weeklyVolumeFloor && !blocked.contains($0) })
            .min(by: { lhs, rhs in
                if focus.contains(lhs) != focus.contains(rhs) { return focus.contains(lhs) }
                if priority.contains(lhs) != priority.contains(rhs) { return priority.contains(lhs) }
                return totals[lhs, default: 0] < totals[rhs, default: 0]
            }) {
            var options: [(day: Int, index: Int, sets: Int, compound: Bool)] = []
            for day in plans.indices {
                for (index, step) in plans[day].steps.enumerated() where step.sets < perExerciseLimit {
                    guard volumeSection(step, exById: exById) == muscle else { continue }
                    options.append((day, index, step.sets, isCompound(step)))
                }
            }
            options.sort { lhs, rhs in
                if lhs.compound != rhs.compound { return lhs.compound }
                if lhs.sets != rhs.sets { return lhs.sets < rhs.sets }
                if lhs.day != rhs.day { return lhs.day < rhs.day }
                return lhs.index < rhs.index
            }
            var added = false
            for option in options {
                var steps = plans[option.day].steps
                steps[option.index].sets += 1
                if fits(steps) {
                    plans[option.day].steps = steps
                    added = true
                    break
                }
            }
            if !added, priority.contains(muscle) {
                for option in options where option.compound || focus.contains(muscle) {
                    var steps = plans[option.day].steps
                    steps[option.index].sets += 1
                    guard let accessory = steps.indices.reversed().first(where: { index in
                        guard let section = volumeSection(steps[index], exById: exById) else { return false }
                        return !priority.contains(section) && canDropAccessory(steps[index])
                    }) else { continue }
                    steps.remove(at: accessory)
                    guard fits(steps) else { continue }
                    plans[option.day].steps = steps
                    added = true
                    break
                }
            }
            if added {
                totals = hardSetTotals(plans, exById: exById)
                blocked.removeAll()
            } else {
                blocked.insert(muscle)
            }
        }
        for day in plans.indices {
            for index in plans[day].steps.indices {
                let sets = plans[day].steps[index].sets
                plans[day].steps[index].markSuggested("sets", value: Double(sets), source: .preference)
            }
        }
        return recordingWeeklyVolume(plans, goal: settings.trainingGoalKind, avoid: intent.avoidSections, exById: exById)
    }

    static func recordingWeeklyVolume(
        _ plans: [Plan], goal: TrainingGoalKind, avoid: Set<MuscleGroup>, exById: [String: Exercise]
    ) -> [Plan] {
        guard goal == .buildMuscle || goal == .loseFat else { return plans }
        let totals = hardSetTotals(plans, exById: exById)
        let unmet = LocalRoutineRules.majorSections.compactMap { muscle -> PlanConstraint? in
            let sets = totals[muscle, default: 0]
            guard !avoid.contains(muscle), sets < weeklyVolumeFloor else { return nil }
            let label = String(format: NSLocalizedString("%@ · %d of %d weekly hard sets", comment: "Unmet weekly volume"),
                               muscle.displayName, sets, weeklyVolumeFloor)
            return .init(kind: .unmet, value: "weekly-volume-\(muscle.rawValue)", label: label)
        }
        return plans.map { plan in
            var copy = plan
            copy.weeklyHardSets = totals
            let labels = (plan.constraints ?? []).filter { !plan.unmetWeeklyVolume.contains($0) } + unmet
            copy.constraints = labels.isEmpty ? nil : labels
            return copy
        }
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
        pool: [Exercise], exById: [String: Exercise], settings: UserSettings, token: String,
        preferred: Set<String>, preserveExisting: Bool, keepCoverage: Bool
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
                let metadata = policy.metadata(for: exercise)
                if !preserveExisting, !focus.contains(slot.section), !settings.favoriteExerciseIds.contains(exercise.id),
                   let variant = pool.first(where: {
                       policy.programmingGroupID(for: $0) == metadata.programmingGroupID
                           && (settings.favoriteExerciseIds.contains($0.id)
                               || settings.preferredVariantByProgrammingGroup?[metadata.programmingGroupID] == $0.id)
                           && matches($0, slot: slot, exactPattern: exact, banDeadlift: banDeadlift)
                   }), variant.id != exercise.id {
                    var replacement = existingHit
                    replacement.exerciseId = variant.id
                    replacement.weight = nil
                    replacement.setWeights = nil
                    replacement.confirmParameter("weight")
                    return replacement
                }
                if !preserveExisting, !focus.contains(slot.section), !preferred.contains(exercise.id),
                   let alternative = pool.first(where: {
                       policy.lengthenedLoadingRank($0) == 2 && policy.lengthenedLoadingRank(exercise) < 2
                           && policy.tier(for: $0) == metadata.tier
                           && policy.metadata(for: $0).role == metadata.role
                           && $0.mechanic == exercise.mechanic && $0.primaryMuscles.first == exercise.primaryMuscles.first
                           && matches($0, slot: slot, exactPattern: true, banDeadlift: banDeadlift)
                           && !used.contains(policy.programmingGroupID(for: $0))
                   }) {
                    return makeStep(alternative, settings: settings, index: chosen.count, token: token)
                }
                return existingHit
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
        if keepCoverage {
            for step in existing where chosen.count < cap {
                guard let exercise = exById[step.exerciseId], !used.contains(policy.programmingGroupID(for: exercise)) else { continue }
                claim(exercise, step: step)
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
