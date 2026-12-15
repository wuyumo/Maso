import XCTest
@testable import Maso

@MainActor
final class TrainingPlanRulesTests: XCTestCase {
    private let library = ExerciseLibrary.byId

    private func plans(days: Int, minutes: Int, focus: [MuscleGroup] = []) -> [Plan] {
        var settings = UserSettings()
        settings.weeklyTrainingDays = days
        settings.trainingSessionMinutes = minutes
        settings.exercisesPerSession = TrainingSessionLength.exerciseLimit(for: minutes)
        settings.wantStrengthen = focus
        return DataStore.tunedRecommendedPlans(forDays: days, settings: settings, exById: library, sets: [], now: Date())
    }

    private func exercise(_ step: PlanStep) -> Exercise? { library[step.exerciseId] }

    private func emphasis(_ plan: Plan, _ section: MuscleGroup) -> String? {
        for step in plan.steps {
            guard let exercise = exercise(step), exercise.mechanic == .compound,
                  TrainingPlanRules.section(of: exercise) == section else { continue }
            return TrainingPlanRules.pattern(of: exercise)
        }
        return nil
    }

    private func compoundMajors(_ plan: Plan) -> Set<MuscleGroup> {
        Set(plan.steps.compactMap { step -> MuscleGroup? in
            guard let exercise = exercise(step), exercise.mechanic == .compound,
                  let section = TrainingPlanRules.section(of: exercise),
                  section == .chest || section == .back || section == .legs else { return nil }
            return section
        })
    }

    func testFullBodySessionsKeepChestBackAndLegsFirst() {
        for days in 1...3 {
            for minutes in [30, 45, 60, 90] {
                let generated = plans(days: days, minutes: minutes)
                XCTAssertEqual(generated.count, days, "\(days)x\(minutes)")
                for plan in generated {
                    XCTAssertLessThanOrEqual(plan.steps.count, TrainingSessionLength.exerciseLimit(for: minutes), "\(days)x\(minutes) \(plan.name)")
                    let covered = Set(plan.steps.prefix(3).compactMap { exercise($0).flatMap(TrainingPlanRules.section(of:)) })
                    XCTAssertTrue(covered.isSuperset(of: [.chest, .back, .legs]), "\(days)x\(minutes) \(plan.steps.prefix(3).map(\.exerciseId))")
                }
            }
        }
        for plan in plans(days: 2, minutes: 90) {
            let sections = Set(plan.steps.compactMap { exercise($0).flatMap(TrainingPlanRules.section(of:)) })
            XCTAssertTrue(sections.contains(.shoulders) || sections.contains(.arms) || sections.contains(.core))
        }
    }

    func testAdjacentFullBodyDaysUseDifferentPatterns() {
        for days in [2, 3] {
            let generated = plans(days: days, minutes: 60)
            for index in generated.indices.dropFirst() {
                for section in [MuscleGroup.chest, .back, .legs] {
                    let previous = emphasis(generated[index - 1], section)
                    let current = emphasis(generated[index], section)
                    XCTAssertNotNil(previous)
                    XCTAssertNotNil(current)
                    XCTAssertNotEqual(previous, current, "\(days) days \(section.rawValue) \(previous ?? "")")
                }
            }
        }
    }

    func testFiveDayOrderAndWeekdays() {
        XCTAssertEqual(TrainingPlanRules.kinds(forDays: 5), [.upper, .lower, .pull, .push, .legs])
        XCTAssertEqual(TrainingWeekSchedule.automatic(days: 5), [1, 2, 4, 5, 6])
        let generated = plans(days: 5, minutes: 60)
        XCTAssertEqual(generated.count, 5)
        for (plan, kind) in zip(generated, TrainingPlanRules.kinds(forDays: 5)) {
            XCTAssertTrue(TrainingPlanRules.matches(plan, kind: kind, exById: library), "\(plan.name) \(plan.steps.map(\.exerciseId))")
        }
    }

    func testNoHeavyDeadliftOnLowerAfterUpperOrPullBeforeLegs() {
        XCTAssertEqual(TrainingWeekSchedule.automatic(days: 4), [1, 2, 4, 6])
        for days in [4, 6, 7] {
            let generated = plans(days: days, minutes: 60)
            let kinds = TrainingPlanRules.kinds(forDays: days)
            for (index, plan) in generated.enumerated() where TrainingPlanRules.bansHeavyDeadlift(index: index, days: days) {
                XCTAssertFalse(plan.steps.contains { exercise($0).map(TrainingPlanRules.isHeavyDeadlift) == true },
                               "\(days) \(kinds[index].rawValue)")
            }
            if days == 4 {
                for (index, kind) in kinds.enumerated() where kind == .lower {
                    let first = exercise(generated[index].steps[0])
                    XCTAssertEqual(first.map(TrainingPlanRules.pattern(of:)), "squat")
                }
            }
        }
    }

    func testSixAndSevenDayPlansDoNotStackASecondMajor() {
        for days in [6, 7] {
            let generated = plans(days: days, minutes: 90)
            XCTAssertEqual(generated.count, days)
            for (index, plan) in generated.enumerated() {
                XCTAssertEqual(plan.steps.count, 8, plan.name)
                let compounds = plan.steps.compactMap(exercise).filter { $0.mechanic == .compound }
                XCTAssertLessThanOrEqual(compounds.filter { TrainingPlanRules.section(of: $0) == .chest }.count, 1, plan.name)
                XCTAssertLessThanOrEqual(compounds.filter { TrainingPlanRules.section(of: $0) == .back }.count, 1, plan.name)
                XCTAssertLessThanOrEqual(compounds.filter { TrainingPlanRules.section(of: $0) == .legs && TrainingPlanRules.pattern(of: $0) == "squat" }.count, 1, plan.name)
                XCTAssertLessThanOrEqual(compounds.filter { TrainingPlanRules.section(of: $0) == .legs && TrainingPlanRules.pattern(of: $0) == "hinge" }.count, 1, plan.name)
                if index > 0 {
                    XCTAssertTrue(compoundMajors(generated[index - 1]).isDisjoint(with: compoundMajors(plan)), "\(days) day \(index)")
                }
            }
        }
    }

    func testFocusOutranksDefaultMajorOrder() {
        let generated = plans(days: 3, minutes: 30, focus: [.biceps])
        for plan in generated {
            let first = try! XCTUnwrap(exercise(plan.steps[0]))
            XCTAssertEqual(TrainingPlanRules.section(of: first), .arms)
        }
    }

    func testWeeklyVolumeGrowsCompoundWorkAndMarksAnyShortfall() throws {
        let roomy = plans(days: 2, minutes: 90)
        let totals = TrainingPlanRules.hardSetTotals(roomy, exById: library)
        for major in [MuscleGroup.chest, .back, .legs] {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(totals[major]), 10)
        }
        XCTAssertTrue(roomy.allSatisfy { $0.weeklyHardSets == totals })
        XCTAssertTrue(roomy.flatMap(\.steps).contains { $0.sets > 3 && exercise($0)?.mechanic == .compound })
        XCTAssertTrue(TrainingPlanRules.hardSetTotals(plans(days: 7, minutes: 90), exById: library).values.allSatisfy { $0 <= 20 })

        let tight = plans(days: 2, minutes: 30)
        let tightTotals = TrainingPlanRules.hardSetTotals(tight, exById: library)
        XCTAssertLessThan(try XCTUnwrap(tightTotals[.chest]), 10)
        for plan in tight {
            XCTAssertEqual(plan.weeklyHardSets, tightTotals)
            XCTAssertTrue(plan.unmetWeeklyVolume.contains { $0.value == "weekly-volume-chest" })
            XCTAssertEqual(compoundMajors(plan), [.chest, .back, .legs])
        }
    }

    func testShortWeekTradesAnAccessoryForMoreCompoundSets() {
        let short = plans(days: 2, minutes: 45)
        XCTAssertTrue(short.contains { $0.steps.count < 4 })
        XCTAssertTrue(short.flatMap(\.steps).contains { $0.sets > 3 && exercise($0)?.mechanic == .compound })
        XCTAssertTrue(short.allSatisfy { compoundMajors($0) == [.chest, .back, .legs] })
    }

    func testAIWeekHonorsEquipmentAndAvoidThenRecordsActualSets() throws {
        var settings = UserSettings()
        settings.weeklyTrainingDays = 2
        settings.trainingGoalKind = .loseFat
        let old = Plan(id: "saved", name: "Saved", steps: [
            .init(id: "saved-press", exerciseId: "bench_press_barbell", sets: 2, reps: 5, weight: 60, restBetweenSets: 80),
        ], createdAt: Date(), updatedAt: Date())
        let data = DataStore(exercises: ExerciseLibrary.all, plans: [old], sets: [], settings: settings)
        var intent = LocalRoutineRules.Intent()
        intent.equipment = ["dumbbell"]
        intent.avoidSections = [.legs]
        intent.focusSections = [.chest]
        let drafts = (0..<2).map { index in
            Plan(id: "ai-draft-\(index)", name: "Draft", steps: [
                .init(id: "press", exerciseId: "bench_press_dumbbell", sets: 3, reps: 8, weight: 20),
                .init(id: "stretch", exerciseId: "chest_stretch_doorway", sets: 10, duration: 30),
            ], createdAt: Date(), updatedAt: Date(), source: .ai)
        }
        let result = data.finalizeGeneratedWeek(drafts, intent: intent)
        let totals = TrainingPlanRules.hardSetTotals(result, exById: library)
        XCTAssertEqual(data.plans, [old])
        XCTAssertEqual(totals[.legs], 0)
        XCTAssertFalse(result.flatMap(\.unmetWeeklyVolume).contains { $0.value == "weekly-volume-legs" })
        XCTAssertTrue(result.allSatisfy { $0.weeklyHardSets == totals })
        for plan in result {
            XCTAssertEqual(plan.steps.first?.exerciseId, "bench_press_dumbbell")
            XCTAssertEqual(plan.steps.first?.weight, 20)
            XCTAssertEqual(plan.steps.first?.repRange, 8...12)
            XCTAssertFalse(plan.steps.contains { $0.exerciseId == "chest_stretch_doorway" })
            XCTAssertTrue(plan.steps.compactMap(exercise).allSatisfy {
                ExerciseSelectionPolicy.shared.equipmentAllows($0, selected: ["dumbbell"])
            })
        }
    }

    func testWorkingSetPrescriptionsSurviveCodingAndDrivePlayerRest() throws {
        let liftIDs = ["squat_barbell", "deadlift", "bicep_curl_dumbbell"]
        let steps = liftIDs.map { PlanStep(id: $0, exerciseId: $0, sets: 3, reps: 8) }
        for (goal, rest) in [(TrainingGoalKind.buildMuscle, [150, 150, 90]), (.loseFat, [150, 150, 60]), (.getStronger, [180, 180, 180])] {
            var settings = UserSettings(); settings.trainingGoalKind = goal
            let prescribed = TrainingPlanRules.prescribe(steps, settings: settings, exById: library)
            XCTAssertEqual(prescribed.map(\.restBetweenSets), rest)
            XCTAssertTrue(prescribed.allSatisfy { $0.targetRIR == 1...3 })
            XCTAssertEqual(prescribed.first?.repRange, goal == .getStronger ? 3...6 : 8...12)
            let plan = Plan(id: "working-set-rest", name: "Working sets", steps: prescribed, createdAt: Date(), updatedAt: Date())
            let decoded = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(plan))
            XCTAssertEqual(decoded, plan)
            let segments = expandPlan(decoded, exById: library, defaultRest: 45, defaultBetweenExerciseRest: 0)
            XCTAssertEqual(segments.compactMap { if case .rest(let seconds) = $0.kind { return seconds }; return nil },
                           rest.flatMap { [$0, $0] })
        }
        let legacy = try JSONDecoder().decode(PlanStep.self, from: Data(#"{"id":"legacy","exerciseId":"squat_barbell","sets":3,"reps":8,"restBetweenSets":90,"rest":0}"#.utf8))
        XCTAssertNil(legacy.targetRIR)
        XCTAssertNil(legacy.repRange)
        let stretch = PlanStep(id: "stretch", exerciseId: "chest_stretch_doorway", sets: 20, duration: 30, targetRIR: 1...3)
        let plan = Plan(id: "stretch", name: "Stretch", steps: [stretch], createdAt: Date(), updatedAt: Date())
        XCTAssertEqual(TrainingPlanRules.hardSetTotals([plan], exById: library)[.chest], 0)
    }

    func testLengthenedLoadingPreferenceYieldsToEquipmentAndPins() throws {
        let regular = try XCTUnwrap(library["bicep_curl_dumbbell"])
        let incline = try XCTUnwrap(library["incline_curl"])
        let policy = ExerciseSelectionPolicy.shared
        XCTAssertEqual(policy.generationCandidates(from: [regular, incline], preferLengthenedLoading: true).first?.id, incline.id)
        var settings = UserSettings(); settings.favoriteExerciseIds = [regular.id]
        XCTAssertEqual(policy.generationCandidates(from: [regular, incline], settings: settings, preferLengthenedLoading: true).first?.id, regular.id)
        settings.availableEquipment = ["bodyweight"]; settings.trainingEnvironment = .bodyweight
        XCTAssertTrue(policy.generationCandidates(from: [regular, incline], settings: settings, preferLengthenedLoading: true).isEmpty)
    }

    func testMissingBackIsRetriedThenRepairedLocally() async throws {
        let service = AIWorkoutService.shared
        let ids = ["bench_press_barbell", "squat_barbell", "bicep_curl_dumbbell", "pull_up"]
        let pool = try ids.map { try XCTUnwrap(library[$0]) }
        func routine(_ names: [String]) -> String {
            let steps = names.map { ["exercise_id": $0, "sets": 3, "reps": 8] as [String: Any] }
            let data = try! JSONSerialization.data(withJSONObject: ["name": "Stub", "steps": steps])
            return String(data: data, encoding: .utf8)!
        }
        let missingBack = "{\"routines\":[\(routine(["bench_press_barbell", "squat_barbell", "bicep_curl_dumbbell"])),\(routine(["bench_press_barbell", "squat_barbell", "bicep_curl_dumbbell"]))]}"
        var attempts = 0
        let returned = try await service.requestValidatedPlans(candidates: pool, expectedCount: 2, maxExercises: 3, trainingDays: 2) { _ in
            attempts += 1
            return missingBack
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(returned.count, 2)
        var settings = UserSettings()
        settings.weeklyTrainingDays = 2
        settings.trainingSessionMinutes = 30
        let repaired = TrainingPlanRules.apply(returned, days: 2, settings: settings, exById: library)
        for plan in repaired {
            let covered = Set(plan.steps.compactMap { exercise($0).flatMap(TrainingPlanRules.section(of:)) })
            XCTAssertTrue(covered.isSuperset(of: [.chest, .back, .legs]), plan.steps.map(\.exerciseId).joined(separator: ", "))
        }
    }

    func testWeeklyPromptStatesTheFiveDayOrderAndFullBodyMajors() {
        let service = AIWorkoutService.shared
        var five = UserSettings()
        five.weeklyTrainingDays = 5
        let fivePayload = DataStore(exercises: [], plans: [], sets: [], settings: five).buildAIPayload()
        let weekly = service.routineContractProbe(payload: fivePayload, count: 5, maxExercises: 4)
        XCTAssertTrue(weekly.contains("Upper, Lower, Pull, Push, Legs"))
        XCTAssertTrue(weekly.contains("Do not use Upper, Lower, Legs, Push, Pull"))
        var two = UserSettings()
        two.weeklyTrainingDays = 2
        let today = service.buildPrompt(payload: DataStore(exercises: [], plans: [], sets: [], settings: two).buildAIPayload(), library: [library["bench_press_barbell"]!])
        XCTAssertTrue(today.contains("chest compound"))
        XCTAssertTrue(today.contains("back compound"))
        XCTAssertTrue(today.contains("legs compound"))
    }
}
