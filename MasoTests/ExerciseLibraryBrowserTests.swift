import XCTest
import UIKit
import WebKit
@testable import Maso

@MainActor
final class ExerciseLibraryBrowserTests: XCTestCase {
    func testConcreteIdentityAndExactSearchSurviveLocalizedNameCollisions() throws {
        let data = DataStore.makeMock()
        let original = try XCTUnwrap(data.exById["bench_press_barbell"])
        var second = try XCTUnwrap(data.exById["incline_bench_press_barbell"])
        second.localizedName = original.localizedName
        let groups = ExerciseGrouping.group([original, second])
        XCTAssertEqual(groups.count, 1, "Flat and incline share one Bench Press family; programming groups stay separate")
        XCTAssertEqual(Set(groups.flatMap { $0.all.map(\.id) }), Set([original.id, second.id]))
        let exact = ExerciseGrouping.exactSearchIDs(in: data.userLibrary, query: "Incline Dumbbell Bench Press")
        XCTAssertTrue(exact.contains("incline_bench_press_dumbbell"))
        let matched = data.userLibrary.filter { $0.matchesSearch(exerciseSearchWords("Incline Dumbbell Bench Press")) }
        let searched = ExerciseGrouping.group(matched, preferredExerciseIDs: exact)
        XCTAssertEqual(searched.first?.canonical.id, "incline_bench_press_dumbbell")
    }

    func testFamilyEntryUsesFamiliarityAndExpansionKeepsEveryCommonVersion() throws {
        let policy = ExerciseSelectionPolicy.shared
        let all = ExerciseLibrary.all
        let flat = all.filter { policy.programmingGroupID(for: $0) == "bench_press.flat" }
        let family = flat.filter { $0.nameParts?.base == "Bench Press" }
        let chestPress = flat.filter { $0.nameParts?.base == "Chest Press" }
        XCTAssertEqual(Set(chestPress.map(\.id)), Set(["bench_press_machine", "chest_supported_dumbbell_press"]))
        let rare = try XCTUnwrap(family.first { policy.tier(for: $0) == .specialist })
        // A specialist may seed the row, but the entry stays the editorial Bench Press.
        // Chest Press shares the flat programming group and stays its own catalog family.
        let group = try XCTUnwrap(ExerciseGrouping.group([rare], fullLibrary: all, previewLibrary: flat).first)
        XCTAssertEqual(group.canonical.id, "bench_press_barbell")
        XCTAssertEqual(group.commonVariants.count, family.filter { $0.id != group.canonical.id && policy.tier(for: $0) != .specialist }.count)
        XCTAssertEqual(group.lessCommonVariants.count, family.filter { policy.tier(for: $0) == .specialist }.count)
        XCTAssertEqual(group.count, family.count)
        XCTAssertEqual(Set(group.all.map(\.id)), Set(family.map(\.id)))
        XCTAssertEqual(ExerciseGrouping.group(flat, previewLibrary: flat).count, 2)
        XCTAssertTrue(Set(group.commonVariants.map(\.id)).isDisjoint(with: group.lessCommonVariants.map(\.id)))
        XCTAssertEqual(group.all.count, Set(group.all.map(\.id)).count)
    }

    func testPullUpAndPushUpBrowseAsFamiliesWithoutChangingProgrammingGroups() throws {
        let ids = ["pull_up", "scapular_pull_up", "push_up", "push_up_knee", "push_up_incline", "scapular_push_up", "handstand_push_up"]
        let exercises = ids.compactMap { id in ExerciseLibrary.all.first { $0.id == id } }
        XCTAssertEqual(exercises.count, ids.count)
        let groups = ExerciseGrouping.group(exercises, previewLibrary: exercises)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(Set(groups.flatMap { $0.all.map(\.id) }), Set(ids))
        let policy = ExerciseSelectionPolicy.shared
        XCTAssertNotEqual(policy.programmingGroupID(for: exercises[2]), policy.programmingGroupID(for: exercises[3]))
    }

    func testBrowseGroupingCoversCatalogByNameAndKeepsConcreteIDs() throws {
        let all = ExerciseLibrary.all
        let groups = ExerciseGrouping.group(all, groupByName: true)
        XCTAssertEqual(Set(groups.flatMap { $0.all.map(\.id) }), Set(all.map(\.id)))
        XCTAssertEqual(groups.flatMap { $0.all.map(\.id) }.count, all.count)
        for group in groups {
            let names = Set(group.all.map { $0.name.split(separator: "(", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "" })
            XCTAssertEqual(names.count, 1)
        }
        let bench = try XCTUnwrap(groups.first { $0.all.contains { $0.id == "bench_press_barbell" } })
        XCTAssertTrue(Set(bench.all.map(\.id)).isSuperset(of: ["incline_bench_press_barbell", "floor_press_dumbbell"]))
        XCTAssertFalse(bench.all.contains { $0.id == "bench_press_machine" })
    }

    func testChestPressAndBenchPressHaveDistinctFamilies() throws {
        let policy = ExerciseSelectionPolicy.shared
        let bench = try XCTUnwrap(ExerciseLibrary.all.first { $0.id == "bench_press_barbell" })
        let chest = try XCTUnwrap(ExerciseLibrary.all.first { $0.id == "cable_chest_press_standing" })
        XCTAssertNotEqual(policy.displayFamilyID(for: bench), policy.displayFamilyID(for: chest))
        XCTAssertNotEqual(policy.programmingGroupID(for: bench), policy.programmingGroupID(for: chest))
        XCTAssertEqual(ExerciseGrouping.group([bench, chest]).count, 2)
    }

    func testFullFamilyMergeKeepsConcreteMembersAndSplitsLoadByEquipment() throws {
        let all = ExerciseLibrary.all
        XCTAssertEqual(all.count, 917)
        let families = Dictionary(grouping: all, by: { ExerciseFamilyIndex.familyID(for: $0) })
        XCTAssertEqual(families.count, 260)
        let browsed = ExerciseGrouping.group(all)
        XCTAssertEqual(browsed.count, 260)
        XCTAssertEqual(Set(browsed.flatMap { $0.all.map(\.id) }), Set(all.map(\.id)))

        func ex(_ id: String) throws -> Exercise {
            try XCTUnwrap(all.first { $0.id == id })
        }
        let flat = try ex("bench_press_barbell")
        let incline = try ex("incline_bench_press_barbell")
        let machineBench = try ex("bench_press_machine")
        XCTAssertEqual(ExerciseFamilyIndex.loadKey(for: flat), ExerciseFamilyIndex.loadKey(for: incline))
        XCTAssertNotEqual(ExerciseFamilyIndex.loadKey(for: flat), ExerciseFamilyIndex.loadKey(for: machineBench))
        XCTAssertNotEqual(ExerciseFamilyIndex.familyID(for: flat), ExerciseFamilyIndex.familyID(for: machineBench))
        XCTAssertEqual(machineBench.nameParts?.base, "Chest Press")

        let pulldown = try ["lat_pulldown", "machine_lat_pulldown", "lat_pulldown_band", "lat_pulldown_close_grip"].map { try ex($0) }
        XCTAssertEqual(Set(pulldown.map { ExerciseFamilyIndex.equipmentKey(for: $0) }), Set(["cable", "machine", "band", "cable_v_bar"]))
        XCTAssertEqual(ExerciseFamilyIndex.loadKey(for: pulldown[0]), ExerciseFamilyIndex.loadKey(for: try ex("lat_pulldown_wide_grip")))
        XCTAssertEqual(ExerciseFamilyIndex.loadKey(for: pulldown[0]), "lat_pulldown|cable")

        let barbellPullover = try ex("barbell_pullover")
        let cablePullover = try ex("cable_pullover")
        XCTAssertEqual(ExerciseFamilyIndex.familyID(for: barbellPullover), ExerciseFamilyIndex.familyID(for: cablePullover))
        XCTAssertNotEqual(barbellPullover.primaryMuscles, cablePullover.primaryMuscles)

        let dumbbellRaise = try ex("lateral_raise_dumbbell")
        let cableRaise = try ex("lateral_raise_cable")
        XCTAssertEqual(dumbbellRaise.unilateral, false)
        XCTAssertEqual(cableRaise.unilateral, true)
        XCTAssertNotEqual(ExerciseFamilyIndex.loadKey(for: dumbbellRaise), ExerciseFamilyIndex.loadKey(for: cableRaise))

        let pushdowns = try ["triceps_pushdown_straight_bar", "triceps_pushdown_rope", "triceps_pushdown_v_bar"].map { try ex($0) }
        XCTAssertEqual(Set(pushdowns.map { ExerciseFamilyIndex.equipmentKey(for: $0) }), Set(["cable", "cable_rope_attachment", "cable_v_bar"]))
        XCTAssertEqual(Set(pushdowns.map { ExerciseFamilyIndex.loadKey(for: $0) }).count, 3)

        let resolved = ExerciseFamilyIndex.resolve(keepingVariationOf: incline, equipmentKey: "dumbbell", in: all)
        XCTAssertEqual(resolved?.id, "incline_bench_press_dumbbell")
        XCTAssertEqual(ExerciseFamilyIndex.familyID(for: flat), "bench_press")
        XCTAssertNil(flat.nameParts?.variation)
        XCTAssertEqual(ExerciseFamilyIndex.equipmentKey(for: flat), "barbell")
    }

    func testInlineVersionsRespectFiltersAndExactSearchWithoutCatalogRefill() throws {
        let policy = ExerciseSelectionPolicy.shared
        let scoped = ExerciseLibrary.all.filter {
            policy.programmingGroupID(for: $0) == "bench_press.flat" && $0.equipment == "dumbbell"
        }
        let groups = ExerciseGrouping.group(scoped, fullLibrary: ExerciseLibrary.all, previewLibrary: scoped)
        let group = try XCTUnwrap(groups.first { $0.all.contains { $0.id == "bench_press_dumbbell" } })
        XCTAssertTrue(group.all.allSatisfy { $0.equipment == "dumbbell" && $0.nameParts?.base == "Bench Press" })
        XCTAssertEqual(group.count, scoped.filter { $0.nameParts?.base == "Bench Press" }.count)
        XCTAssertFalse(group.all.contains { $0.id == "chest_supported_dumbbell_press" })
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(group.canonical.id, "bench_press_dumbbell")
        let rare = try XCTUnwrap(group.lessCommonVariants.first)
        let exact = try XCTUnwrap(ExerciseGrouping.group(scoped, preferredExerciseIDs: [rare.id], previewLibrary: scoped).first { $0.all.contains { $0.id == rare.id } })
        XCTAssertEqual(exact.canonical.id, rare.id)
        XCTAssertFalse(exact.lessCommonVariants.contains { $0.id == rare.id })
    }

    func testManualPictureInPictureRetainsTheSamePlayerUntilInlineReturn() throws {
        let playback = WorkoutYouTubePlayback()
        playback.select(exerciseID: "bench_press_barbell", videoID: "M7lc1UVf-VE")
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 220))
        playback.attachInline(to: container, videoID: "M7lc1UVf-VE")
        let web = try XCTUnwrap(playback.webView)
        web.stopLoading()
        let host = UIView(frame: .zero)
        playback.registerRetentionHost(host)
        // Native presentation callback contract; not a claim of real system PiP.
        playback.presentationChanged(isPictureInPicture: true)
        playback.detachInline(from: container)
        XCTAssertTrue(playback.webView === web)
        XCTAssertTrue(web.superview === host)
        playback.enteredBackground()
        XCTAssertEqual(playback.exerciseID, "bench_press_barbell")
        let reopened = UIView(frame: container.frame)
        playback.attachInline(to: reopened, videoID: "M7lc1UVf-VE")
        XCTAssertTrue(playback.webView === web)
        XCTAssertTrue(web.superview === reopened)
        playback.presentationChanged(isPictureInPicture: false)
        XCTAssertEqual(playback.exerciseID, "bench_press_barbell")
        playback.stop()
        XCTAssertNil(playback.webView)
        XCTAssertNil(playback.exerciseID)
    }

    func testOrdinaryMinimizationAndClosingFloatingPlaybackStopThePlayer() {
        let playback = WorkoutYouTubePlayback()
        playback.select(exerciseID: "bench_press_barbell", videoID: "M7lc1UVf-VE")
        playback.minimize()
        XCTAssertNil(playback.exerciseID)
        playback.select(exerciseID: "bench_press_barbell", videoID: "M7lc1UVf-VE")
        playback.presentationChanged(isPictureInPicture: true)
        playback.minimize()
        playback.presentationChanged(isPictureInPicture: false)
        XCTAssertNil(playback.exerciseID)
        XCTAssertNil(playback.webView)
    }

    func testUnavailableTutorialKeepsItsRetryAndExternalFallback() {
        let playback = WorkoutYouTubePlayback()
        playback.select(exerciseID: "bench_press_barbell", videoID: "M7lc1UVf-VE")
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 220))
        playback.attachInline(to: container, videoID: "M7lc1UVf-VE")
        playback.status = .failed
        playback.detachInline(from: container)
        XCTAssertNil(playback.webView)
        XCTAssertEqual(playback.exerciseID, "bench_press_barbell")
        XCTAssertEqual(playback.status, .failed)
        let previousAttempt = playback.loadID
        playback.retry()
        XCTAssertNotEqual(playback.loadID, previousAttempt)
        XCTAssertEqual(playback.status, .loading)
        playback.stop()
    }

    func testRoutineSaveDefaultSignatureAndExplicitEquipmentSurviveRoundTrip() throws {
        var settings = UserSettings()
        settings.availableEquipment = ["barbell"]
        let data = DataStore(exercises: ExerciseLibrary.all, plans: [], sets: [], settings: settings)
        let step = PlanStep(id: "step", exerciseId: "bench_press_dumbbell", sets: 3, reps: 10, weight: 20)
        var plan = Plan(id: "source", name: "Intent round trip", steps: [step], createdAt: Date(), updatedAt: Date())
        let copied = try XCTUnwrap(data.savePlanReturningCopy(plan))
        XCTAssertEqual(copied.steps.first?.exerciseId, "bench_press_barbell")
        XCTAssertTrue(data.isPlanSaved(plan))
        XCTAssertEqual(data.savePlanReturningCopy(plan)?.id, copied.id)
        data.unsavePlan(matching: plan)
        XCTAssertTrue(data.plans.isEmpty)
        plan.constraints = [.init(kind: .equipment, value: "dumbbell", label: "Dumbbells only")]
        let constrained = try XCTUnwrap(data.savePlanReturningCopy(plan))
        XCTAssertEqual(constrained.steps.first?.exerciseId, "bench_press_dumbbell")
        XCTAssertEqual(constrained.constraints, plan.constraints)
        XCTAssertEqual(data.routinePlanDefaults(constrained).steps.first?.exerciseId, "bench_press_dumbbell")
        XCTAssertTrue(data.isPlanSaved(plan))
        data.unsavePlan(matching: plan)
        XCTAssertTrue(data.plans.isEmpty)
    }

    func testEnglishPressNamesOrCuesRemainDistinguishable() throws {
        let previousLanguage = LanguageManager.shared.selectedLanguage
        LanguageManager.shared.selectedLanguage = .en
        defer { LanguageManager.shared.selectedLanguage = previousLanguage }
        let strict = try XCTUnwrap(ExerciseLibrary.byId["military_press"])
        let ordinary = try XCTUnwrap(ExerciseLibrary.byId["overhead_press_barbell"])
        // Names can already distinguish variants; a separate cue is optional without a collision.
        let strictCue = ExerciseGrouping.disambiguationText(for: strict, among: ExerciseLibrary.all)
        let ordinaryCue = ExerciseGrouping.disambiguationText(for: ordinary, among: ExerciseLibrary.all)
        let strictVisibleText = [strict.displayName, strictCue].compactMap { $0 }.joined(separator: " ")
        let ordinaryVisibleText = [ordinary.displayName, ordinaryCue].compactMap { $0 }.joined(separator: " ")
        XCTAssertNotEqual(strictVisibleText, ordinaryVisibleText)
        XCTAssertNotEqual(strict.id, ordinary.id)
    }
}
