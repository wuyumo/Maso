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
                    XCTAssertEqual(plan.steps.count, TrainingSessionLength.exerciseLimit(for: minutes), "\(days)x\(minutes) \(plan.name)")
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
