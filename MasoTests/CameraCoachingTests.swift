import AVFoundation
import XCTest
@testable import Maso

final class CameraCoachingTests: XCTestCase {
    @discardableResult
    private func evaluateCue(
        movement: CoachingMovement,
        facing: CoachingCameraFacing,
        frame: CoachingPoseFrame,
        now: Date,
        languageCode: String
    ) -> FormCue? {
        var engine = FormCueEngine()
        return engine.evaluate(movement: movement, facing: facing, frame: frame, now: now, languageCode: languageCode)
    }

    func testRecordingStateRequiresStartConfirmationAndRejectsLateOrRepeatedStarts() {
        var state = CoachingRecordingState.idle
        XCTAssertFalse(state.confirmStart())
        XCTAssertTrue(state.requestStart())
        XCTAssertEqual(state, .starting)
        XCTAssertFalse(state.requestStart())
        XCTAssertTrue(state.beginFinishing())
        XCTAssertFalse(state.confirmStart())
        XCTAssertFalse(state.requestStart())

        state = .idle
        XCTAssertTrue(state.requestStart())
        XCTAssertTrue(state.confirmStart())
        XCTAssertEqual(state, .recording)
        XCTAssertFalse(state.confirmStart())
        XCTAssertTrue(state.beginFinishing())
        XCTAssertFalse(state.beginFinishing())
    }

    @MainActor
    func testPreviewCountsWithoutCollectingFootageOrCreatingFiles() {
        let camera = CoachingCameraController()
        let footage = CoachingWorkoutFootage()
        let directory = CoachingRecordingStore.documentsDirectory
            .appendingPathComponent(CoachingRecordingStore.directoryName)
        let before = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        let now = Date(timeIntervalSinceReferenceDate: 100)
        var counter = CoachingRepCounter()
        for (index, frame) in [pressLockout(), pressDip(), pressLockout()].enumerated() {
            let rep = counter.observe(movement: .press, frame: frame, now: now.addingTimeInterval(Double(index) * 0.5))
            footage.appendSample(CoachingCaptureSample(time: Double(index), personCount: 1, signal: rep.signal,
                repCount: rep.count, motion: 0.2, movement: .press, personBox: nil))
            footage.note(kind: .exercise, title: "Press", setNumber: 1)
        }
        // Even a start attempt before authorization and session readiness must leave storage untouched.
        footage.startRecordingFromUser(camera: camera)
        XCTAssertEqual(counter.count, 1)
        XCTAssertEqual(camera.recordingState, .idle)
        XCTAssertFalse(footage.didRecord)
        XCTAssertTrue(footage.samples.isEmpty)
        XCTAssertTrue(footage.timeline.isEmpty)
        XCTAssertTrue(footage.fragments.isEmpty)
        XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: directory.path), before)
    }

    func testCameraCoachingIsOffUntilTheUserTurnsItOnAndSurvivesRelaunch() throws {
        let fresh = UserSettings()
        XCTAssertFalse(fresh.isCameraCoachingEnabled)
        XCTAssertNotEqual(fresh.cameraRecordingTipShown, true)
        XCTAssertFalse(CameraCoachingPolicy.showsCameraStage(
            enabled: fresh.isCameraCoachingEnabled, authorization: .authorized, exerciseInProgress: true))

        var enabled = fresh
        enabled.cameraCoachingEnabled = true
        let decoded = try JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(enabled))
        XCTAssertTrue(decoded.isCameraCoachingEnabled)
        XCTAssertTrue(CameraCoachingPolicy.showsCameraStage(
            enabled: decoded.isCameraCoachingEnabled, authorization: .authorized, exerciseInProgress: true))

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(UserSettings())) as? [String: Any])
        object.removeValue(forKey: "cameraCoachingEnabled")
        object.removeValue(forKey: "cameraRecordingTipShown")
        let legacy = try JSONDecoder().decode(UserSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(legacy.isCameraCoachingEnabled)
        XCTAssertNotEqual(legacy.cameraRecordingTipShown, true)
        XCTAssertFalse(CameraCoachingPolicy.showsCameraStage(
            enabled: legacy.isCameraCoachingEnabled, authorization: .authorized, exerciseInProgress: true))
    }

    func testDeniedOrMissingCameraDoesNotReplaceTheSession() {
        XCTAssertFalse(CameraCoachingPolicy.showsCameraStage(enabled: true, authorization: .denied, exerciseInProgress: true))
        XCTAssertFalse(CameraCoachingPolicy.showsCameraStage(enabled: true, authorization: .authorized, exerciseInProgress: false))
        XCTAssertFalse(CameraCoachingPolicy.showsCameraStage(enabled: true, authorization: .unknown, exerciseInProgress: true))
        XCTAssertTrue(CameraCoachingPolicy.showsCameraFallback(enabled: true, authorization: .denied, unavailable: false))
        XCTAssertTrue(CameraCoachingPolicy.showsCameraFallback(enabled: true, authorization: .authorized, unavailable: true))
        XCTAssertFalse(CameraCoachingPolicy.showsCameraFallback(enabled: false, authorization: .denied, unavailable: true))
    }

    func testStartCueMatchesKnownLiftsAndFallsBackForTheRest() {
        let squat = CoachingCueCatalog.startCue(exerciseId: "belt_squat", name: "Belt Squat", languageCode: "en")
        XCTAssertEqual(squat.movement, .squat)
        XCTAssertFalse(squat.isFallback)
        XCTAssertTrue(squat.detail.localizedCaseInsensitiveContains("toes"))

        let squatZH = CoachingCueCatalog.startCue(exerciseId: "belt_squat", name: "Belt Squat", languageCode: "zh-Hans")
        XCTAssertTrue(squatZH.detail.contains("脚尖"))

        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "walking_lunge", name: "Walking Lunge"), .lunge)
        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "bulgarian_split_squat", name: "Bulgarian Split Squat"), .lunge)
        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "bench_press_barbell", name: "Bench Press (Barbell)"), .press)
        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "bicep_curl_dumbbell", name: "Bicep Curl (Dumbbell)"), .curl)
        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "rdl_barbell", name: "Romanian Deadlift"), .hinge)
        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "good_morning", name: "Good Morning"), .hinge)
        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "barbell_row", name: "Barbell Row"), .row)
        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "leg_press_narrow", name: "Leg Press Narrow"), .squat)
        XCTAssertEqual(CoachingCueCatalog.movement(exerciseId: "back_squat", name: "Back Squat", pattern: .pushHorizontal), .squat)

        let unknown = CoachingCueCatalog.startCue(exerciseId: "plank", name: "Plank", languageCode: "en")
        XCTAssertEqual(unknown.movement, .other)
        XCTAssertTrue(unknown.isFallback)
        XCTAssertFalse(unknown.detail.isEmpty)
        let hinge = CoachingCueCatalog.startCue(exerciseId: "rdl_barbell", name: "Romanian Deadlift", languageCode: "en")
        XCTAssertTrue(hinge.detail.localizedCaseInsensitiveContains("rear camera"))
    }

    func testLiveCorrectionRequiresSustainedWorkingFramesAndRespectsCooldown() {
        var engine = FormCueEngine()
        func cue(_ t: Double, _ signal: CoachingRestSignal = .working) -> FormCue? {
            engine.evaluateLive(movement: .squat, facing: .front, frame: squatCave(),
                                signal: signal, now: Date(timeIntervalSinceReferenceDate: t), languageCode: "zh")
        }
        XCTAssertNil(cue(0))
        XCTAssertNil(cue(0.12))
        XCTAssertNil(cue(0.24, .lost))
        XCTAssertNil(cue(0.36))
        XCTAssertNil(cue(0.48, .lockout))
        XCTAssertNil(cue(0.6))
        XCTAssertNil(cue(0.72))
        XCTAssertEqual(cue(0.84)?.id, "knee-track")
        XCTAssertNil(cue(0.96))
        XCTAssertNil(cue(10))
    }

    func testLowStartPressAndSeatedCountTakePriorityOverCorrection() {
        var counter = CoachingRepCounter()
        var coach = CoachingVoiceCoach()
        let now = Date(timeIntervalSinceReferenceDate: 30)
        _ = counter.observe(movement: .press, frame: pressDip(), now: now)
        let up = counter.observe(movement: .press, frame: pressLockout(), now: now.addingTimeInterval(0.4))
        XCTAssertEqual(up.phase, .ascending)
        XCTAssertEqual(up.count, 0)
        let down = counter.observe(movement: .press, frame: pressDip(), now: now.addingTimeInterval(1))
        XCTAssertEqual(down.count, 1)
        XCTAssertEqual(coach.utterance(previousCount: 0, count: down.count, phase: down.phase,
            movement: .press, signal: .seated, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: false, resting: false, languageCode: "en", now: now), "one")
        XCTAssertFalse(coach.canSpeakCorrection(at: now.addingTimeInterval(0.5)))
        XCTAssertTrue(coach.canSpeakCorrection(at: now.addingTimeInterval(2)))
    }

    func testSquatDoesNotCountAbruptTrackingJumps() {
        var counter = CoachingRepCounter()
        for (index, y) in [0.86, 0.1, 0.12, 0.11, 0.13, 0.12, 0.85].enumerated() {
            let frame = CoachingPoseFrame(personCount: 1, joints: [.leftHip: point(0.5, y), .leftKnee: point(0.4, 0.32)])
            _ = counter.observe(movement: .squat, frame: frame,
                                now: Date(timeIntervalSinceReferenceDate: Double(index) * 0.12))
        }
        XCTAssertEqual(counter.count, 0)
    }

    func testFormCueFiresForAClearSquatAndStaysQuietWhenThePictureIsBad() {
        var engine = FormCueEngine()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cave = engine.evaluate(movement: .squat, facing: .front, frame: squatCave(), now: now, languageCode: "en")
        XCTAssertEqual(cave?.id, "knee-track")
        XCTAssertEqual(cave?.title, "Knees")
        XCTAssertEqual(
            engine.evaluate(movement: .squat, facing: .front, frame: squatCave(), now: now.addingTimeInterval(1), languageCode: "zh-Hans")?.id,
            nil,
            "The same tip stays quiet inside the throttle window")
        XCTAssertEqual(
            engine.evaluate(movement: .squat, facing: .front, frame: squatCave(), now: now.addingTimeInterval(8.1), languageCode: "zh-Hans")?.title,
            "膝盖方向")

        var fresh = FormCueEngine()
        XCTAssertNil(fresh.evaluate(movement: .squat, facing: .front, frame: squatCave(kneeConfidence: 0.4), now: now, languageCode: "en"))
        XCTAssertEqual(fresh.evaluate(movement: .squat, facing: .front, frame: squatCave(), now: now, languageCode: "en")?.id, "knee-track",
                       "A blurry frame must not consume the throttle")

        XCTAssertNil(fresh.evaluate(movement: .squat, facing: .front, frame: squatCave(personCount: 2), now: now.addingTimeInterval(20), languageCode: "en"))
        XCTAssertNil(fresh.evaluate(movement: .squat, facing: .front, frame: squatCave(ankleY: 0.02), now: now.addingTimeInterval(20), languageCode: "en"))
        XCTAssertNil(fresh.evaluate(movement: .squat, facing: .front, frame: squatCave(personCount: 0), now: now.addingTimeInterval(20), languageCode: "en"))
        XCTAssertNil(evaluateCue(movement: .squat, facing: .front, frame: squatStanding(), now: now, languageCode: "en"))
        XCTAssertNil(evaluateCue(movement: .squat, facing: .rear, frame: squatGood(), now: now, languageCode: "en"))
    }

    func testLungePressAndCurlCuesAndNoLiveCorrectionForHingeOrRow() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(evaluateCue(movement: .lunge, facing: .front, frame: lungeCave(), now: now, languageCode: "en")?.id, "front-knee-track")
        XCTAssertNil(evaluateCue(movement: .lunge, facing: .front, frame: squatCave(), now: now, languageCode: "en"),
                     "Two similarly bent knees are not a lunge")
        XCTAssertEqual(evaluateCue(movement: .press, facing: .front, frame: pressFlare(), now: now, languageCode: "en")?.id, "elbows-in")
        XCTAssertEqual(evaluateCue(movement: .press, facing: .rear, frame: pressUneven(), now: now, languageCode: "en")?.id, "press-level")
        XCTAssertEqual(evaluateCue(movement: .curl, facing: .front, frame: curlFlare(), now: now, languageCode: "en")?.id, "curl-elbows")
        XCTAssertNil(evaluateCue(movement: .hinge, facing: .front, frame: squatCave(), now: now, languageCode: "en"))
        XCTAssertNil(evaluateCue(movement: .hinge, facing: .rear, frame: squatCave(), now: now, languageCode: "en"))
        XCTAssertNil(evaluateCue(movement: .row, facing: .front, frame: pressFlare(), now: now, languageCode: "en"))
        XCTAssertNil(evaluateCue(movement: .row, facing: .rear, frame: pressFlare(), now: now, languageCode: "en"))
        XCTAssertNil(evaluateCue(movement: .other, facing: .front, frame: squatCave(), now: now, languageCode: "en"))
    }

    func testSmallPeopleAreCroppedOnceAndLargePeopleStayFullFrame() {
        let small = CGRect(x: 0.40, y: 0.35, width: 0.16, height: 0.22)
        let moved = CGRect(x: 0.42, y: 0.55, width: 0.16, height: 0.22)
        let crop = CoachingExportFraming.crop(boxes: [small, moved])
        XCTAssertLessThan(crop.height, 1)
        XCTAssertLessThan(crop.width, 1)
        XCTAssertGreaterThanOrEqual(crop.width, 1 / CoachingExportFraming.maxZoom - 0.001)
        XCTAssertTrue(crop.contains(CGPoint(x: small.midX, y: small.midY)))
        XCTAssertTrue(crop.contains(CGPoint(x: moved.midX, y: moved.midY)))
        XCTAssertLessThanOrEqual(crop.maxX, 1)
        XCTAssertGreaterThanOrEqual(crop.minX, 0)
        let large = CGRect(x: 0.2, y: 0.15, width: 0.5, height: 0.62)
        XCTAssertEqual(CoachingExportFraming.crop(boxes: [large]), CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(CoachingExportFraming.crop(boxes: []), CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(CoachingExportFraming.smallHeight, 0.45)
        XCTAssertEqual(CoachingExportFraming.padding, 0.12)
        XCTAssertNil(CoachingExportFraming.personBox(joints: [:], personCount: 2))
    }

    func testCountedRepsAreSpokenAndRestartEachSet() {
        let heard = CoachingRepAnnouncer.announcement(
            previousCount: 0, count: 1, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: true, languageCode: "en")
        XCTAssertEqual(heard, "one")
        XCTAssertEqual(CoachingRepAnnouncer.announcement(
            previousCount: 1, count: 2, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: true, languageCode: "en"), "two")
        XCTAssertEqual(CoachingRepAnnouncer.announcement(
            previousCount: 3, count: 4, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: true, languageCode: "en"), "four")
        XCTAssertEqual(CoachingRepAnnouncer.announcement(
            previousCount: 0, count: 1, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: true, languageCode: "en"), "one")
        XCTAssertEqual(CoachingRepAnnouncer.spokenCount(1, languageCode: "zh-Hans"), "一")
        XCTAssertEqual(CoachingRepAnnouncer.spokenCount(2, languageCode: "zh-Hans"), "二")
        XCTAssertEqual(CoachingRepAnnouncer.spokenCount(3, languageCode: "zh-Hans"), "三")
        XCTAssertEqual(CoachingRepAnnouncer.spokenCount(4, languageCode: "zh-Hans"), "四")
        XCTAssertEqual(CoachingRepAnnouncer.announcement(
            previousCount: 0, count: 1, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: true, languageCode: "zh-Hans"), "一")
    }

    func testMidRepCuesFollowThePhaseAndLeaveTheCountAlone() {
        var coach = CoachingVoiceCoach()
        let start = Date(timeIntervalSince1970: 9_000)
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .press, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start), "lower slowly")
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .press, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(0.25)))
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .ascending, movement: .press, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: start.addingTimeInterval(0.8)))
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .ascending, movement: .press, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(1)))
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 1, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(1.4)), "one")
        XCTAssertNil(coach.utterance(
            previousCount: 1, count: 1, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(2)))
        XCTAssertEqual(coach.utterance(
            previousCount: 1, count: 1, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(1.4 + CoachingVoiceCoach.countClearance)), "nice")
        XCTAssertNil(coach.utterance(
            previousCount: 1, count: 1, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(1.4 + CoachingVoiceCoach.countClearance + 1)))
        XCTAssertNil(coach.utterance(
            previousCount: 1, count: 1, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(1.4 + CoachingVoiceCoach.countClearance + CoachingVoiceCoach.encouragementGap)),
            "Same count must never repeat 'nice' when no new rep was completed")
        XCTAssertEqual(coach.utterance(
            previousCount: 1, count: 2, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(1.4 + CoachingVoiceCoach.countClearance + CoachingVoiceCoach.encouragementGap + 1)), "two")
        XCTAssertEqual(coach.utterance(
            previousCount: 2, count: 2, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(1.4 + CoachingVoiceCoach.countClearance + CoachingVoiceCoach.encouragementGap + 1 + CoachingVoiceCoach.countClearance)), "keep going")
        XCTAssertNil(coach.utterance(
            previousCount: 2, count: 2, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: start.addingTimeInterval(1.4 + CoachingVoiceCoach.countClearance + CoachingVoiceCoach.encouragementGap * 2 + 1 + CoachingVoiceCoach.countClearance)))

        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .squat, phase: .descending, languageCode: "en"), "sit down slowly")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .squat, phase: .descending, languageCode: "zh-Hans"), "缓慢下降")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .squat, phase: .ascending, languageCode: "en"), "stand up")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .squat, phase: .ascending, languageCode: "zh-Hans"), "站起来")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .lunge, phase: .descending, languageCode: "zh-Hans"), "缓慢下蹲")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .lunge, phase: .ascending, languageCode: "en"), "stand up")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .curl, phase: .descending, languageCode: "zh-Hans"), "向上弯")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .curl, phase: .ascending, languageCode: "en"), "lower slowly")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .hinge, phase: .descending, languageCode: "zh-Hans"), "髋后坐")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .hinge, phase: .ascending, languageCode: "en"), "stand tall")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .press, phase: .descending, languageCode: "zh-Hans"), "缓慢下降")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .press, phase: .ascending, languageCode: "zh-Hans"), "往上推")
        XCTAssertNil(CoachingVoiceCoach.phaseCue(movement: .press, phase: .lockout, languageCode: "en"))
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .row, phase: .descending, languageCode: "en"), "pull back")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .row, phase: .ascending, languageCode: "zh-Hans"), "缓慢放开")
        XCTAssertEqual(CoachingVoiceCoach.phaseCue(movement: .curl, phase: .descending, languageCode: "zh-Hans"), "向上弯")
        XCTAssertNil(CoachingVoiceCoach.phaseCue(movement: .other, phase: .ascending, languageCode: "zh-Hans"))
        for movement in [CoachingMovement.squat, .lunge, .press, .curl, .hinge] {
            for phase in [CoachingRepPhase.descending, .ascending, .lockout] {
                let line = CoachingVoiceCoach.phaseCue(movement: movement, phase: phase, languageCode: "en") ?? ""
                XCTAssertFalse(line.localizedCaseInsensitiveContains("get ready"))
                XCTAssertFalse(line.localizedCaseInsensitiveContains("set started"))
            }
        }
    }

    func testCoachSpeaksWithoutHeadphonesAndStaysSparse() {
        XCTAssertTrue(CoachingCoachSpeech.allowsSpeech(muted: false))
        XCTAssertFalse(CoachingCoachSpeech.allowsSpeech(muted: true))
        let voices = [
            CoachingInstalledVoice(identifier: "zh-compact", name: "Tingting", language: "zh-CN", quality: 0),
            CoachingInstalledVoice(identifier: "zh-premium", name: "Tingting Premium", language: "zh-CN", quality: 2),
            CoachingInstalledVoice(identifier: "en-compact", name: "Samantha", language: "en-US", quality: 0)
        ]
        XCTAssertEqual(CoachingCoachSpeech.defaultVoice(languageCode: "zh-Hans", installed: voices), "zh-premium")
        XCTAssertEqual(CoachingCoachSpeech.resolved(stored: "missing", languageCode: "en", installed: voices), "en-compact")
        XCTAssertEqual(CoachingCoachSpeech.rateFactor, 0.85)

        var coach = CoachingVoiceCoach()
        let start = Date(timeIntervalSince1970: 9_200)
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .press, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "zh-Hans", now: start), "缓慢下降")
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .press, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "zh-Hans", now: start.addingTimeInterval(1)))
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 0, phase: .lockout, movement: .press, signal: .lost,
            cameraOn: true, repRecognized: false, hasExternalAudioRoute: false, resting: false,
            languageCode: "zh-Hans", now: start.addingTimeInterval(2)), "回到画面里")
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .lockout, movement: .press, signal: .lost,
            cameraOn: true, repRecognized: false, hasExternalAudioRoute: false, resting: false,
            languageCode: "zh-Hans", now: start.addingTimeInterval(3)))
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .press, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: true,
            languageCode: "en", now: start))
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: start))
    }

    func testAssistSpeechStaysQuietUntilWorkIsUnderway() {
        var coach = CoachingVoiceCoach()
        let now = Date(timeIntervalSince1970: 9_100)
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .lockout, movement: .squat, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: now))
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .squat, signal: .working,
            cameraOn: false, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: now))
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .squat, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "zh-Hans", now: now), "缓慢下降")
        XCTAssertFalse(CoachingSpeechPolicy.decision(hasExternalAudioRoute: false).speak)
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .squat, signal: .lost,
            cameraOn: true, repRecognized: false, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: now), "back in frame")
        XCTAssertNil(coach.utterance(
            previousCount: 1, count: 1, phase: .lockout, movement: .squat, signal: .seated,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: false,
            languageCode: "en", now: now))
        XCTAssertNil(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .press, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: true, resting: true,
            languageCode: "en", now: now))
        XCTAssertEqual(CoachingVoiceCoach.encouragement(count: 1, languageCode: "zh-Hans"), "很好")
        XCTAssertEqual(CoachingVoiceCoach.encouragement(count: 2, languageCode: "en"), "keep going")
        XCTAssertEqual(CoachingVoiceCoach.encouragementGap, 12)
        XCTAssertEqual(CoachingVoiceCoach.countClearance, 4)
    }

    func testVoiceCoachNeverRepeatsNiceOnStaleCountOrRepeatedPersonLoss() {
        var coach = CoachingVoiceCoach()
        let start = Date(timeIntervalSince1970: 9_600)
        // Rep 1 counted.
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 1, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: start), "one")
        // Encouragement fires once after countClearance.
        XCTAssertEqual(coach.utterance(
            previousCount: 1, count: 1, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: start.addingTimeInterval(CoachingVoiceCoach.countClearance)), "nice")
        // Staying in lockout with unchanged count==1 for 60s never repeats "nice".
        for extra in [12.0, 24.0, 40.0, 60.0] {
            XCTAssertNil(coach.utterance(
                previousCount: 1, count: 1, phase: .lockout, movement: .press, signal: .lockout,
                cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
                languageCode: "en", now: start.addingTimeInterval(CoachingVoiceCoach.countClearance + extra)))
        }
        // Repeated person loss >= 0.6s + re-lock via cancelPendingRepPreservingCount must NEVER re-speak "nice".
        var freshAfterLoss = CoachingVoiceCoach()
        XCTAssertEqual(freshAfterLoss.utterance(
            previousCount: 0, count: 1, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: start), "one")
        for cycle in 1...5 {
            let t = start.addingTimeInterval(Double(cycle) * 2.0)
            freshAfterLoss.cancelPendingRepPreservingCount(currentCount: 1)
            XCTAssertNil(freshAfterLoss.utterance(
                previousCount: 1, count: 1, phase: .lockout, movement: .press, signal: .lockout,
                cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
                languageCode: "en", now: t.addingTimeInterval(0.12)),
                "Re-locking after person loss must not immediately blast 'nice'")
            XCTAssertNil(freshAfterLoss.utterance(
                previousCount: 1, count: 1, phase: .lockout, movement: .press, signal: .lockout,
                cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
                languageCode: "en", now: t.addingTimeInterval(20.0)))
        }
        // Once a genuine rep 2 is completed, counting and fresh encouragement resume normally.
        let rep2Time = start.addingTimeInterval(35.0)
        XCTAssertEqual(freshAfterLoss.utterance(
            previousCount: 1, count: 2, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: rep2Time), "two")
        XCTAssertEqual(freshAfterLoss.utterance(
            previousCount: 2, count: 2, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: rep2Time.addingTimeInterval(CoachingVoiceCoach.countClearance)), "keep going")
        XCTAssertNil(freshAfterLoss.utterance(
            previousCount: 2, count: 2, phase: .lockout, movement: .press, signal: .lockout,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: rep2Time.addingTimeInterval(CoachingVoiceCoach.countClearance + CoachingVoiceCoach.encouragementGap)))
    }

    func testPersonLockReleasesAndRelocksAfterShiftBeyondDistanceThreshold() {
        func bodyAt(centerX: Double, wristY: Double) -> [CoachingJoint: CoachingJointPoint] {
            [
                .leftShoulder: point(centerX - 0.08, 0.72),
                .rightShoulder: point(centerX + 0.08, 0.72),
                .leftHip: point(centerX - 0.06, 0.48),
                .rightHip: point(centerX + 0.06, 0.48),
                .leftElbow: point(centerX - 0.08, 0.52),
                .rightElbow: point(centerX + 0.08, 0.52),
                .leftWrist: point(centerX - 0.08, wristY),
                .rightWrist: point(centerX + 0.08, wristY)
            ]
        }
        var lock = CoachingPersonLock()
        let start = Date(timeIntervalSince1970: 9_700)
        let initial = lock.update(bodies: [bodyAt(centerX: 0.25, wristY: 0.34)], now: start)
        XCTAssertEqual(initial.personCount, 1)
        XCTAssertFalse(initial.held)

        // User shifts horizontally by 0.40 (> 0.22 match distance) and stays in frame.
        let shifted = bodyAt(centerX: 0.65, wristY: 0.34)
        let holding = lock.update(bodies: [shifted], now: start.addingTimeInterval(0.12))
        XCTAssertTrue(holding.held)
        XCTAssertEqual(holding.personCount, 1)

        // After releaseAfter, lock releases old coordinates cleanly instead of deadlocking at personCount == 0 forever.
        let released = lock.update(bodies: [shifted], now: start.addingTimeInterval(0.12 + CoachingPersonLock.releaseAfter))
        XCTAssertEqual(released.personCount, 0)
        XCTAssertTrue(released.joints.isEmpty)

        // Next frame re-locks onto the shifted user and allows full rep counting.
        let relocked = lock.update(bodies: [shifted], now: start.addingTimeInterval(0.24 + CoachingPersonLock.releaseAfter))
        XCTAssertEqual(relocked.personCount, 1)
        XCTAssertFalse(relocked.held)
        XCTAssertEqual(relocked.joints[.leftShoulder]?.x ?? 0, 0.57, accuracy: 0.001)

        var counter = CoachingRepCounter()
        var t = 0.24 + CoachingPersonLock.releaseAfter
        for wristY in [0.34, 0.52, 0.68, 0.50, 0.34] {
            let locked = lock.update(bodies: [bodyAt(centerX: 0.65, wristY: wristY)], now: start.addingTimeInterval(t))
            XCTAssertEqual(locked.personCount, 1)
            XCTAssertFalse(locked.held)
            _ = counter.observe(movement: .curl, frame: CoachingPoseFrame(personCount: locked.personCount, joints: locked.joints),
                                now: start.addingTimeInterval(t))
            t += 0.2
        }
        XCTAssertEqual(counter.count, 1)
    }

    func testStaleFalseFirstRepLockReleasesAndPressCountsFromNinetyDegreeRack() {
        let start = Date(timeIntervalSince1970: 9_800)

        // 1. Accidental Rep 1 on wristSpreadX in .other must not permanently deadlock wristToShoulderY.
        var other = CoachingRepCounter()
        var t = 0.0
        for spread in [0.10, 0.22, 0.24, 0.10] {
            let frame = CoachingPoseFrame(personCount: 1, joints: [
                .leftShoulder: point(0.42, 0.72), .rightShoulder: point(0.58, 0.72),
                .leftWrist: point(0.50 - spread, 0.40), .rightWrist: point(0.50 + spread, 0.40)
            ])
            _ = other.observe(movement: .other, frame: frame, now: start.addingTimeInterval(t))
            t += 0.25
        }
        XCTAssertEqual(other.count, 1)

        // Wait past the unconfirmed idle lock window (2.5s), then perform 2 real lateral raises (wristToShoulderY).
        t += 2.6
        for _ in 0..<2 {
            for wristY in [0.40, 0.56, 0.72, 0.55, 0.40] {
                let frame = CoachingPoseFrame(personCount: 1, joints: [
                    .leftShoulder: point(0.42, 0.72), .rightShoulder: point(0.58, 0.72),
                    .leftWrist: point(0.40, wristY), .rightWrist: point(0.60, wristY)
                ])
                _ = other.observe(movement: .other, frame: frame, now: start.addingTimeInterval(t))
                t += 0.2
            }
        }
        XCTAssertEqual(other.count, 3)

        // 2. Press starting from a normal ~90° rack position (base ≈ 0.50) and returning ~85% counts cleanly.
        func pressAt(elbowAngleDegrees deg: Double) -> CoachingPoseFrame {
            // Shoulder at (0.40, 0.60), elbow at (0.28, 0.60) -> upper arm vector to shoulder is (+0.12, 0).
            // Place wrist 0.12 away from elbow at `deg` counter-clockwise from (+1, 0).
            let rad = deg * .pi / 180.0
            let wx = 0.28 + 0.12 * cos(rad)
            let wy = 0.60 + 0.12 * sin(rad)
            return CoachingPoseFrame(personCount: 1, joints: [
                .leftShoulder: point(0.40, 0.60),
                .leftElbow: point(0.28, 0.60),
                .leftWrist: point(wx, wy)
            ])
        }
        var press = CoachingRepCounter()
        var pt = 0.0
        for _ in 0..<3 {
            // Start at 90° rack, press up to 155°, return to 98° (~88% return, previously blocked by 96% & 63°..144° anchor).
            for deg in [90.0, 120.0, 155.0, 125.0, 98.0] {
                _ = press.observe(movement: .press, frame: pressAt(elbowAngleDegrees: deg), now: start.addingTimeInterval(pt))
                pt += 0.2
            }
        }
        XCTAssertEqual(press.count, 3)
    }

    func testRepSpeechStaysQuietWhenCameraIsOffOrNothingIsRecognized() {
        XCTAssertNil(CoachingRepAnnouncer.announcement(
            previousCount: 0, count: 1, cameraOn: false, repRecognized: true,
            hasExternalAudioRoute: true, languageCode: "en"))
        XCTAssertNil(CoachingRepAnnouncer.announcement(
            previousCount: 0, count: 1, cameraOn: true, repRecognized: false,
            hasExternalAudioRoute: true, languageCode: "en"))
        XCTAssertNil(CoachingRepAnnouncer.announcement(
            previousCount: 2, count: 2, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: true, languageCode: "en"))
        XCTAssertEqual(CoachingRepAnnouncer.announcement(
            previousCount: 0, count: 1, cameraOn: true, repRecognized: true,
            hasExternalAudioRoute: false, languageCode: "zh-Hans"), "一")
    }

    func testFormTextShowsAndDoesNotTakeTheSpeaker() {
        let speaker = CoachingSpeechPolicy.decision(hasExternalAudioRoute: false)
        XCTAssertTrue(speaker.showText)
        XCTAssertFalse(speaker.speak)
        let headphones = CoachingSpeechPolicy.decision(hasExternalAudioRoute: true)
        XCTAssertTrue(headphones.showText)
        XCTAssertFalse(headphones.speak)
        XCTAssertTrue(CoachingCoachSpeech.allowsSpeech(muted: false))
        XCTAssertFalse(CoachingCoachSpeech.allowsSpeech(muted: true))

        XCTAssertTrue(CoachingAudioRoute.hasExternalOutput(ports: [.headphones]))
        XCTAssertTrue(CoachingAudioRoute.hasExternalOutput(ports: [.bluetoothA2DP, .builtInSpeaker]))
        XCTAssertTrue(CoachingAudioRoute.hasExternalOutput(ports: [.bluetoothHFP]))
        XCTAssertTrue(CoachingAudioRoute.hasExternalOutput(ports: [.bluetoothLE]))
        XCTAssertTrue(CoachingAudioRoute.hasExternalOutput(ports: [.airPlay]))
        XCTAssertTrue(CoachingAudioRoute.hasExternalOutput(ports: [.carAudio]))
        XCTAssertFalse(CoachingAudioRoute.hasExternalOutput(ports: [.builtInSpeaker]))
        XCTAssertFalse(CoachingAudioRoute.hasExternalOutput(ports: [.builtInReceiver]))
        XCTAssertFalse(CoachingAudioRoute.hasExternalOutput(ports: []))
    }

    func testRecordingPathStaysWithTheSetAndRejectsPathsOutsideTheFolder() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let relative = CoachingRecordingStore.relativePath(setKey: "step 1/../secret")
        XCTAssertFalse(relative.contains(".."))
        XCTAssertTrue(relative.hasPrefix("CameraCoaching/"))
        let url = try CoachingRecordingStore.prepareFile(relativePath: relative, in: base)
        try Data("video".utf8).write(to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(CoachingRecordingStore.fileURL(relativePath: "CameraCoaching/../../secret.mov", in: base))
        XCTAssertNil(CoachingRecordingStore.fileURL(relativePath: "/tmp/secret.mov", in: base))
        CoachingRecordingStore.delete(relativePath: relative, in: base)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        var record = SetRecord(id: "set-1", exerciseId: "belt_squat", exerciseName: "Belt Squat", category: .strength, reps: 8, performedAt: Date())
        XCTAssertNil(record.coachingVideoRelativePath)
        record.coachingVideoRelativePath = relative
        let restored = try JSONDecoder().decode(SetRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(restored.coachingVideoRelativePath, relative)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        object.removeValue(forKey: "coachingVideoRelativePath")
        let legacy = try JSONDecoder().decode(SetRecord.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(legacy.coachingVideoRelativePath)

        var ledger = CoachingClipLedger()
        ledger.arm(stepID: "step", setNumber: 2, relativePath: relative)
        XCTAssertNil(ledger.consume(stepID: "step", setNumber: 1))
        ledger.arm(stepID: "step", setNumber: 2, relativePath: relative)
        XCTAssertEqual(ledger.consume(stepID: "step", setNumber: 2), relative)
        XCTAssertNil(ledger.relativePath)
    }

    func testPoseProjectorKeepsTheBodyCenteredAndCanMirrorTheFrontCamera() {
        let view = CGSize(width: 390, height: 844)
        let center = CoachingPoseProjector.viewPoint(normalizedX: 0.5, normalizedY: 0.5, buffer: view, view: view, mirrored: false)
        XCTAssertEqual(center.x, 195, accuracy: 0.01)
        XCTAssertEqual(center.y, 422, accuracy: 0.01)
        let mirrored = CoachingPoseProjector.viewPoint(normalizedX: 0, normalizedY: 0, buffer: view, view: view, mirrored: true)
        XCTAssertEqual(mirrored.x, 390, accuracy: 0.01)
        XCTAssertEqual(mirrored.y, 844, accuracy: 0.01)
        let filled = CoachingPoseProjector.viewPoint(
            normalizedX: 0.5, normalizedY: 0.5,
            buffer: CGSize(width: 1920, height: 1080), view: view, mirrored: true)
        XCTAssertEqual(filled.x, 195, accuracy: 0.5)
        XCTAssertEqual(filled.y, 422, accuracy: 0.5)
    }

    func testTimelapseScalingShortensDurationByTheChosenSpeed() {
        XCTAssertEqual(CoachingTimelapseExporter.scaledSeconds(8, speed: 2), 4)
        XCTAssertEqual(CoachingTimelapseExporter.scaledSeconds(8, speed: 8), 1)
        let quartiles = CoachingRecordingWatermark.quartiles(duration: 8)
        XCTAssertEqual(quartiles.map(\.start), [0, 2, 4, 6])
        XCTAssertEqual(quartiles.map(\.end), [2, 4, 6, 8])
        XCTAssertEqual(quartiles.map(\.corner), [.topLeft, .bottomRight, .bottomLeft, .topRight])
        XCTAssertEqual(CoachingRecordingWatermark.markPointSize, 32)
        XCTAssertEqual(CoachingRecordingWatermark.markColorName, "MasoColor.accent")
        XCTAssertEqual(CoachingRecordingWatermark.name, "MASSO")
        XCTAssertEqual(CoachingRecordingWatermark.namePointSize, 13)
        XCTAssertEqual(CoachingRecordingWatermark.nameWeight, "heavy")
        XCTAssertEqual(CoachingRecordingWatermark.nameTracking, 2)
        XCTAssertEqual(CoachingRecordingWatermark.nameColorName, "MasoColor.text")
        XCTAssertEqual(CoachingRecordingWatermark.spacing, 10)
        XCTAssertFalse(CoachingRecordingWatermark.includesSlogan)
        let landscape = CGSize(width: 1920, height: 1080)
        XCTAssertEqual(CoachingRecordingWatermark.markSide(videoSize: landscape), 1080 * 0.08)
        XCTAssertEqual(CoachingRecordingWatermark.margin(videoSize: landscape), 1080 * 0.04)
        XCTAssertEqual(CoachingRecordingWatermark.uniformScale(videoSize: landscape), (1080 * 0.08) / 32)
        XCTAssertTrue(CoachingRecordingWatermark.appliesAfterTimelapseExport)
        XCTAssertTrue(CoachingRecordingWatermark.appliesToOriginalSpeed)
        XCTAssertFalse(CoachingRecordingWatermark.appliesDuringLivePreview)
        let upright = CoachingRecordingWatermark.uprightVideo(naturalSize: landscape, preferredTransform: .identity)
        XCTAssertEqual(upright.renderSize, landscape)
        let placed = CGRect(origin: .zero, size: landscape).applying(upright.transform)
        XCTAssertEqual(placed.minX, 0, accuracy: 0.01)
        XCTAssertEqual(placed.minY, 0, accuracy: 0.01)
    }

    func testSquatAndPressCyclesCountOnlyAfterDepthAndAReturn() {
        var counter = CoachingRepCounter()
        let start = Date(timeIntervalSince1970: 5_000)
        XCTAssertEqual(counter.observe(movement: .squat, frame: squatStanding(), now: start).count, 0)
        XCTAssertEqual(counter.observe(movement: .squat, frame: squatDepth(), now: start.addingTimeInterval(0.25)).count, 0)
        XCTAssertEqual(counter.observe(movement: .squat, frame: squatStanding(), now: start.addingTimeInterval(0.8)).count, 1)

        counter.reset()
        XCTAssertEqual(counter.observe(movement: .press, frame: pressLockout(), now: start).count, 0)
        XCTAssertEqual(counter.observe(movement: .press, frame: pressDip(), now: start.addingTimeInterval(0.2)).count, 0)
        XCTAssertEqual(counter.observe(movement: .press, frame: pressLockout(), now: start.addingTimeInterval(0.7)).count, 1)

        counter.reset()
        counter.observe(movement: .squat, frame: squatStanding(), now: start)
        counter.observe(movement: .squat, frame: squatDepth(), now: start.addingTimeInterval(0.05))
        XCTAssertEqual(counter.observe(movement: .squat, frame: squatStanding(), now: start.addingTimeInterval(0.2)).count, 0,
                       "A twitch shorter than the minimum cycle is not a rep")
    }

    func testSquatBounceNearDepthDoesNotStartAnotherRep() {
        var counter = CoachingRepCounter()
        for (index, y) in [0.70, 0.55, 0.40, 0.46, 0.41, 0.53, 0.68].enumerated() {
            let frame = CoachingPoseFrame(personCount: 1, joints: [.leftHip: point(0.4, y), .leftKnee: point(0.4, 0.32)])
            let result = counter.observe(movement: .squat, frame: frame,
                                         now: Date(timeIntervalSinceReferenceDate: Double(index) * 0.25))
            XCTAssertEqual(result.count, index == 6 ? 1 : 0)
        }
    }

    func testHingeReturnDoesNotStartAReverseRepOnTheHips() {
        var counter = CoachingRepCounter()
        func sample(_ time: Double, _ shoulder: Double?, _ hip: Double) -> Int {
            var joints: [CoachingJoint: CoachingJointPoint] = [.leftHip: point(0.4, hip), .leftKnee: point(0.4, 0.32)]
            if let shoulder { joints[.leftShoulder] = point(0.4, shoulder) }
            let frame = CoachingPoseFrame(personCount: 1, joints: joints)
            return counter.observe(movement: .hinge, frame: frame,
                                   now: Date(timeIntervalSinceReferenceDate: time)).count
        }
        XCTAssertEqual(sample(0, 0.8, 0.5), 0)
        XCTAssertEqual(sample(0.3, 0.6, 0.45), 0)
        XCTAssertEqual(sample(0.9, 0.75, 0.46), 1)
        XCTAssertEqual(sample(1.0, 0.76, 0.46), 1)
        XCTAssertEqual(sample(1.3, 0.82, 0.54), 1)
        XCTAssertEqual(sample(1.9, 0.62, 0.45), 1)
        XCTAssertEqual(sample(2.5, 0.81, 0.53), 2)
        // A cropped shoulder must not prevent subsequent hip and knee tracking.
        XCTAssertEqual(sample(3, nil, 0.53), 2)
        XCTAssertEqual(sample(3.4, nil, 0.40), 2)
        XCTAssertEqual(sample(4, nil, 0.53), 3)
    }

    func testRepCountingStaysQuietWhenTheBodyIsNotReadable() {
        var counter = CoachingRepCounter()
        let now = Date(timeIntervalSince1970: 6_000)
        counter.observe(movement: .squat, frame: squatStanding(), now: now)
        counter.observe(movement: .squat, frame: squatDepth(personCount: 2), now: now.addingTimeInterval(0.3))
        XCTAssertEqual(counter.observe(movement: .squat, frame: squatStanding(), now: now.addingTimeInterval(0.9)).count, 0)
        counter.observe(movement: .curl, frame: curlStraight(), now: now)
        counter.observe(movement: .curl, frame: curlFlexed(elbowConfidence: 0.2), now: now.addingTimeInterval(0.3))
        XCTAssertEqual(counter.observe(movement: .curl, frame: curlStraight(), now: now.addingTimeInterval(0.9)).count, 0)
        XCTAssertEqual(counter.observe(movement: .row, frame: squatDepth(), now: now.addingTimeInterval(1.2)).count, 0)
    }

    func testAutoCompleteWaitsForRestAndKeepsTheCountedReps() {
        let start = Date(timeIntervalSince1970: 7_000)
        var idle = CoachingAutoCompletePolicy()
        XCTAssertFalse(idle.evaluate(count: 0, signal: .lockout, now: start.addingTimeInterval(10), enabled: true).shouldComplete)

        var atTarget = CoachingAutoCompletePolicy()
        let instant = atTarget.evaluate(count: 8, signal: .lockout, now: start, enabled: true)
        XCTAssertFalse(instant.shouldComplete, "Reaching the planned reps is not a rest")
        XCTAssertEqual(instant.reps, 8)

        var seven = CoachingAutoCompletePolicy()
        XCTAssertFalse(seven.evaluate(count: 7, signal: .lockout, now: start, enabled: true).shouldComplete)
        let shortSet = seven.evaluate(count: 7, signal: .lockout, now: start.addingTimeInterval(6), enabled: true)
        XCTAssertTrue(shortSet.shouldComplete)
        XCTAssertEqual(shortSet.reps, 7)
        XCTAssertNotEqual(shortSet.reps, 8)

        var ten = CoachingAutoCompletePolicy()
        XCTAssertFalse(ten.evaluate(count: 10, signal: .lockout, now: start, enabled: true).shouldComplete)
        let extra = ten.evaluate(count: 10, signal: .lockout, now: start.addingTimeInterval(6), enabled: true)
        XCTAssertTrue(extra.shouldComplete)
        XCTAssertEqual(extra.reps, 10)

        var lost = CoachingAutoCompletePolicy()
        XCTAssertFalse(lost.evaluate(count: 4, signal: .lost, now: start, enabled: true).shouldComplete)
        let gone = lost.evaluate(count: 4, signal: .lost, now: start.addingTimeInterval(2), enabled: true)
        XCTAssertTrue(gone.shouldComplete)
        XCTAssertEqual(gone.reps, 4)

        var timed = CoachingAutoCompletePolicy()
        XCTAssertFalse(timed.evaluate(count: 5, signal: .lockout, now: start.addingTimeInterval(30), enabled: false).shouldComplete)
        XCTAssertFalse(timed.evaluate(count: 5, signal: .lost, now: start.addingTimeInterval(30), enabled: false).shouldComplete)
    }

    func testPausedSquatBottomIsNotTreatedAsSittingDown() {
        var counter = CoachingRepCounter()
        var policy = CoachingAutoCompletePolicy()
        let start = Date(timeIntervalSince1970: 8_000)
        counter.observe(movement: .squat, frame: squatStanding(), now: start)
        counter.observe(movement: .squat, frame: squatDepth(), now: start.addingTimeInterval(0.4))
        XCTAssertEqual(counter.observe(movement: .squat, frame: squatStanding(), now: start.addingTimeInterval(0.9)).count, 1)

        let bottom = counter.observe(movement: .squat, frame: squatDepth(), now: start.addingTimeInterval(1.2))
        XCTAssertEqual(bottom.signal, .working)
        XCTAssertFalse(policy.evaluate(count: bottom.count, signal: bottom.signal, now: start.addingTimeInterval(1.2), enabled: true).shouldComplete)
        let held = counter.observe(movement: .squat, frame: squatDepth(), now: start.addingTimeInterval(3.5))
        XCTAssertEqual(held.signal, .working)
        XCTAssertFalse(policy.evaluate(count: held.count, signal: held.signal, now: start.addingTimeInterval(3.5), enabled: true).shouldComplete)
    }

    private func point(_ x: Double, _ y: Double, _ confidence: Double = 0.92) -> CoachingJointPoint {
        CoachingJointPoint(x: x, y: y, confidence: confidence)
    }

    private func squatCave(personCount: Int = 1, kneeConfidence: Double = 0.92, ankleY: Double = 0.10) -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: personCount, joints: [
            .leftShoulder: point(0.40, 0.78), .rightShoulder: point(0.60, 0.78),
            .leftHip: point(0.47, 0.55), .rightHip: point(0.53, 0.55),
            .leftKnee: point(0.44, 0.28, kneeConfidence), .rightKnee: point(0.56, 0.28),
            .leftAnkle: point(0.28, ankleY), .rightAnkle: point(0.72, ankleY),
        ])
    }

    private func squatGood() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.40, 0.78), .rightShoulder: point(0.60, 0.78),
            .leftHip: point(0.46, 0.55), .rightHip: point(0.54, 0.55),
            .leftKnee: point(0.32, 0.28), .rightKnee: point(0.68, 0.28),
            .leftAnkle: point(0.30, 0.10), .rightAnkle: point(0.70, 0.10),
        ])
    }

    private func squatStanding() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.40, 0.86), .rightShoulder: point(0.60, 0.86),
            .leftHip: point(0.42, 0.72), .rightHip: point(0.58, 0.72),
            .leftKnee: point(0.40, 0.40), .rightKnee: point(0.60, 0.40),
            .leftAnkle: point(0.39, 0.08), .rightAnkle: point(0.61, 0.08),
        ])
    }

    private func squatDepth(personCount: Int = 1, kneeConfidence: Double = 0.92) -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: personCount, joints: [
            .leftShoulder: point(0.40, 0.72), .rightShoulder: point(0.60, 0.72),
            .leftHip: point(0.46, 0.40), .rightHip: point(0.54, 0.40),
            .leftKnee: point(0.30, 0.36, kneeConfidence), .rightKnee: point(0.70, 0.36),
            .leftAnkle: point(0.42, 0.12), .rightAnkle: point(0.58, 0.12),
        ])
    }

    private func pressLockout() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.40, 0.55), .rightShoulder: point(0.60, 0.55),
            .leftElbow: point(0.38, 0.72), .rightElbow: point(0.62, 0.72),
            .leftWrist: point(0.37, 0.90), .rightWrist: point(0.63, 0.90),
        ])
    }

    private func pressDip() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.42, 0.58), .rightShoulder: point(0.58, 0.58),
            .leftElbow: point(0.22, 0.48), .rightElbow: point(0.78, 0.48),
            .leftWrist: point(0.40, 0.70), .rightWrist: point(0.60, 0.70),
        ])
    }

    private func curlStraight() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.42, 0.72), .rightShoulder: point(0.58, 0.72),
            .leftElbow: point(0.40, 0.48), .rightElbow: point(0.60, 0.48),
            .leftWrist: point(0.39, 0.22), .rightWrist: point(0.61, 0.22),
        ])
    }

    private func curlFlexed(elbowConfidence: Double = 0.92) -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.42, 0.70), .rightShoulder: point(0.58, 0.70),
            .leftElbow: point(0.28, 0.48, elbowConfidence), .rightElbow: point(0.72, 0.48, elbowConfidence),
            .leftWrist: point(0.40, 0.66), .rightWrist: point(0.60, 0.66),
        ])
    }

    private func lungeCave() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.42, 0.80), .rightShoulder: point(0.58, 0.80),
            .leftHip: point(0.47, 0.55), .rightHip: point(0.54, 0.58),
            .leftKnee: point(0.44, 0.28), .rightKnee: point(0.62, 0.32),
            .leftAnkle: point(0.28, 0.10), .rightAnkle: point(0.70, 0.10),
        ])
    }

    private func pressFlare() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.42, 0.55), .rightShoulder: point(0.58, 0.55),
            .leftElbow: point(0.22, 0.62), .rightElbow: point(0.78, 0.62),
            .leftWrist: point(0.34, 0.84), .rightWrist: point(0.66, 0.84),
        ])
    }

    private func pressUneven() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.40, 0.55), .rightShoulder: point(0.60, 0.55),
            .leftElbow: point(0.36, 0.68), .rightElbow: point(0.64, 0.62),
            .leftWrist: point(0.35, 0.82), .rightWrist: point(0.65, 0.64),
        ])
    }

    private func curlFlare() -> CoachingPoseFrame {
        CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.42, 0.70), .rightShoulder: point(0.58, 0.70),
            .leftElbow: point(0.22, 0.52), .rightElbow: point(0.78, 0.52),
            .leftWrist: point(0.36, 0.50), .rightWrist: point(0.64, 0.50),
        ])
    }

    func testCameraOnLayoutUsesHalfScreenCardAndCompactParameters() {
        XCTAssertTrue(CameraSessionLayout.usesHalfScreenCard(cameraStageOn: true))
        XCTAssertTrue(CameraSessionLayout.hidesPlaybackFooter(cameraStageOn: true))
        XCTAssertFalse(CameraSessionLayout.playlistFillsCard(cameraStageOn: true, playlistExpanded: true))
        XCTAssertTrue(CameraSessionLayout.cameraPlaylistUsesNativeSheet)
        XCTAssertTrue(CameraSessionLayout.cameraCardShowsDemoImage)
        XCTAssertTrue(CameraSessionLayout.cameraCardShowsSheetHandle)
        XCTAssertFalse(CameraSessionLayout.topBarHasLegacyAssistantBox)
        XCTAssertEqual(CameraSessionLayout.topBarLeadingRole, "close")
        XCTAssertEqual(CameraSessionLayout.topBarTrailingRoles, ["record", "flip"])
        XCTAssertFalse(CameraSessionLayout.usesHalfScreenCard(cameraStageOn: false))
        XCTAssertFalse(CameraSessionLayout.hidesPlaybackFooter(cameraStageOn: false))
        XCTAssertFalse(CameraSessionLayout.playlistFillsCard(cameraStageOn: false, playlistExpanded: true))
        XCTAssertEqual(CameraSessionLayout.cardSide(containerWidth: 402), 386)
        XCTAssertEqual(CameraSessionLayout.cardHeight(containerWidth: 402), 386)
        XCTAssertEqual(CameraSessionLayout.videoSide(cardSide: 386), 386)
        XCTAssertEqual(CameraSessionLayout.displayCornerRadius, 62)
        XCTAssertEqual(CameraSessionLayout.cornerRadius, 54)
        XCTAssertEqual(CameraSessionLayout.cornerRadius, CameraSessionLayout.displayCornerRadius - CameraSessionLayout.horizontalInset)
        XCTAssertFalse(CameraSessionLayout.cameraDemoAllowsHitTesting)
        XCTAssertFalse(CameraSessionLayout.cameraPreviewAllowsHitTesting)
        XCTAssertFalse(CameraSessionLayout.dismissGestureCoversCard(cameraStageOn: true))
        XCTAssertTrue(CameraSessionLayout.dismissGestureCoversCard(cameraStageOn: false))
        XCTAssertEqual(CameraSessionLayout.restCountdownAvailable(cardSide: 386).width, 386)
        XCTAssertEqual(CameraSessionLayout.restCountdownAvailable(cardSide: 386).height, CGFloat(386) * 0.28)
        XCTAssertEqual(
            CameraSessionParameterSummary.text(setNumber: 2, totalSets: 4, reps: 8, weight: "60 kg", duration: nil, languageCode: "en"),
            "60 kg, 8 reps, 4 sets")
        XCTAssertEqual(CameraSessionLayout.horizontalInset, 8)
        XCTAssertEqual(CameraSessionLayout.bottomInset, CameraSessionLayout.horizontalInset)
        XCTAssertEqual(CameraSessionLayout.bottomInset, 8)
        XCTAssertEqual(CameraSessionLayout.demoPlacement(cameraStageOn: true), .squareAtBottom)
        XCTAssertEqual(CameraSessionLayout.demoPlacement(cameraStageOn: false), .none)
        XCTAssertTrue(CameraSessionLayout.keepsCameraOffLayout(cameraStageOn: false))
        XCTAssertFalse(CameraSessionLayout.keepsCameraOffLayout(cameraStageOn: true))
        XCTAssertEqual(CameraSessionLayout.compactPrimarySide, 56)
        XCTAssertEqual(
            CameraSessionParameterSummary.text(setNumber: 1, totalSets: 3, reps: 8, weight: "60 kg", duration: nil, languageCode: "zh-Hans"),
            "60 kg、8 个 reps、3 个 sets")
        XCTAssertTrue(CameraSessionLayout.cameraRestUsesExerciseParameterChip)
        XCTAssertTrue(CameraSessionLayout.poseDrawsAboveCameraCard)
        XCTAssertTrue(CoachingCameraZoom.recordingUsesDeviceZoom)
        XCTAssertEqual(CoachingCameraZoom.clamped(0.2, deviceMaximum: 10), 1)
        XCTAssertEqual(CoachingCameraZoom.clamped(8, deviceMaximum: 10), 5)
        XCTAssertEqual(CoachingCameraZoom.clamped(3, deviceMaximum: 2), 2)
        XCTAssertEqual(CoachingCameraZoom.clamped(2.5, deviceMaximum: 10), 2.5)
        XCTAssertEqual(CoachingCameraZoom.clamped(.nan, deviceMaximum: 10), 1)
        let portrait = CoachingPoseProjector.viewPoint(
            normalizedX: 0.5, normalizedY: 0.5,
            buffer: CGSize(width: 720, height: 1280), view: CGSize(width: 390, height: 844), mirrored: false)
        XCTAssertEqual(portrait.x, 195, accuracy: 1)
        XCTAssertEqual(portrait.y, 422, accuracy: 1)
        XCTAssertEqual(
            CameraSessionParameterSummary.text(setNumber: 2, totalSets: 4, reps: nil, weight: nil, duration: "45", languageCode: "en"),
            "45s, 4 sets")
        XCTAssertEqual(
            PrescribedParameters.text(weight: "38/40 kg", work: PrescribedParameters.repsPhrase("12/10", languageCode: "en"), sets: 3, languageCode: "en"),
            "38/40 kg, 12/10 reps, 3 sets")
        XCTAssertEqual(
            PrescribedParameters.text(weight: "38/40 kg", work: PrescribedParameters.repsPhrase("12/10", languageCode: "zh-Hans"), sets: 3, languageCode: "zh-Hans"),
            "38/40 kg、12/10 个 reps、3 个 sets")
        XCTAssertEqual(
            PrescribedParameters.text(weight: nil, work: "8 reps", sets: nil, languageCode: "en"),
            "8 reps")
        let previousUnit = WeightUnitProvider.current
        WeightUnitProvider.current = .kg
        defer { WeightUnitProvider.current = previousUnit }
        var varied = PlanStep(id: "varied", exerciseId: "squat", sets: 2, reps: 12, weight: 38)
        varied.setReps = [12, 10]
        varied.setWeights = [38, 40]
        XCTAssertEqual(prescribedStepLine(varied, languageCode: "en"), "38/40 kg, 12/10 reps, 2 sets")
        let timed = PlanStep(id: "plank", exerciseId: "plank", sets: 4, duration: 45)
        XCTAssertEqual(prescribedStepLine(timed, languageCode: "zh-Hans"), "45s、4 个 sets")
        let record = SetRecord(id: "set", exerciseId: "squat", exerciseName: "Squat", category: .strength,
                               weight: 60, reps: 8, duration: nil, performedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let payload = WorkoutShareLink.qrPayload(records: [record], workoutName: "Legs")
        XCTAssertTrue(WorkoutShareLink.carriesPlan(payload))
        XCTAssertTrue(payload.contains("#ps="))
        XCTAssertEqual(WorkoutShareLink.callToAction(carriesPlan: true, languageCode: "zh-Hans"), "扫描获取同一训练计划 →")
        XCTAssertEqual(WorkoutShareLink.callToAction(carriesPlan: true, languageCode: "en"), "Scan for the same routine →")
        XCTAssertEqual(WorkoutShareLink.callToAction(carriesPlan: false, languageCode: "zh-Hans"), "扫描下载 Masso →")
        XCTAssertEqual(WorkoutShareLink.callToAction(carriesPlan: false, languageCode: "en"), "Scan to download Masso →")
        XCTAssertFalse(WorkoutShareLink.callToAction(carriesPlan: false, languageCode: "en").contains("same routine"))
        XCTAssertEqual(WorkoutShareLink.exerciseNames(["Squat", "Row", "Squat"]), ["Squat", "Row"])
    }

    func testCameraStageStaysUpDuringRestAndDropsWhenTheSessionEnds() {
        XCTAssertTrue(CameraCoachingPolicy.showsCameraStage(
            enabled: true, authorization: .authorized, exerciseInProgress: false, resting: true))
        XCTAssertTrue(CameraSessionLayout.showsRestCard(cameraStageOn: true, segmentIsRest: true))
        XCTAssertFalse(CameraCoachingPolicy.showsCameraStage(
            enabled: true, authorization: .authorized, exerciseInProgress: false, resting: true, sessionCompleted: true))
        XCTAssertFalse(CameraCoachingPolicy.showsCameraStage(
            enabled: true, authorization: .authorized, exerciseInProgress: true, resting: false, inlineVideo: true))
        XCTAssertFalse(CameraCoachingPolicy.showsCameraStage(
            enabled: false, authorization: .authorized, exerciseInProgress: false, resting: true))
        XCTAssertFalse(CameraSessionLayout.showsLiveRepBadge(isExercise: false, countsReps: true, countdown: false, timed: false))
        XCTAssertFalse(CameraSessionLayout.showsLiveRepBadge(isExercise: true, countsReps: true, countdown: true, timed: false))
        XCTAssertTrue(CameraSessionLayout.showsLiveRepBadge(isExercise: true, countsReps: true, countdown: false, timed: false))
        XCTAssertEqual(CameraSessionLayout.demoChromeOrder, ["exerciseHeading", "parameters", "heartRate"])
        XCTAssertFalse(CameraSessionLayout.demoChromeUsesBottomGradient)
        XCTAssertFalse(CameraSessionLayout.cameraDemoFillsWidth)
        XCTAssertFalse(CameraSessionLayout.cameraDemoUsesFit)
        let wideGIF = CGSize(width: 480, height: 270)
        let tallVideo = CGSize(width: 1080, height: 1920)
        let fill = !CameraSessionLayout.cameraDemoUsesFit
        XCTAssertTrue(WorkoutMediaCrop.coversSquare(media: wideGIF, side: 386, fill: fill))
        XCTAssertTrue(WorkoutMediaCrop.coversSquare(media: tallVideo, side: 386, fill: fill))
        XCTAssertFalse(WorkoutMediaCrop.coversSquare(media: wideGIF, side: 386, fill: false))
        XCTAssertFalse(WorkoutMediaCrop.coversSquare(media: tallVideo, side: 386, fill: false))
        XCTAssertTrue(CameraSessionLayout.playlistCanDismiss(cameraStageOn: true, playlistExpanded: true))
        XCTAssertEqual(CameraSessionLayout.flipButtonSide, CameraSessionLayout.recordCircleSide)
        XCTAssertEqual(CameraSessionLayout.flipButtonSide, 44)
        XCTAssertTrue(CameraSessionLayout.keepsCameraOffLayout(cameraStageOn: false))
    }

    func testCameraCardCanMinimizeWithoutChangingTheCameraOffPlayer() {
        XCTAssertTrue(CameraSessionLayout.showsExpandedCard(cameraStageOn: true, minimized: false))
        XCTAssertFalse(CameraSessionLayout.showsMinimizedBar(cameraStageOn: true, minimized: false))
        XCTAssertTrue(CameraSessionLayout.showsMinimizedBar(cameraStageOn: true, minimized: true))
        XCTAssertFalse(CameraSessionLayout.showsExpandedCard(cameraStageOn: true, minimized: true))
        XCTAssertEqual(CameraSessionLayout.minimizedBarHeight, TrainingMiniBar.barHeight)
        XCTAssertEqual(TrainingMiniBar.barHeight, 56)
        XCTAssertTrue(CameraSessionLayout.collapsedBarUsesTrainingMiniBar)
        XCTAssertEqual(CameraSessionLayout.minimizedBarHorizontalInset, 32)
        XCTAssertEqual(CameraSessionLayout.minimizedBarBottomInset, 16)
        XCTAssertEqual(CameraSessionLayout.bottomInset, 8)
        XCTAssertEqual(CameraSessionLayout.bottomInset, CameraSessionLayout.horizontalInset)
        XCTAssertTrue(CameraSessionLayout.expandedCardContentAlignsToBottom)
        XCTAssertEqual(CameraSessionLayout.horizontalInset, 8)
        XCTAssertEqual(CameraSessionLayout.minimizedBarMaxWidth(containerWidth: 402), 338)
        XCTAssertEqual(CameraSessionLayout.cardHeight(containerWidth: 402), CameraSessionLayout.cardSide(containerWidth: 402))
        XCTAssertFalse(CameraSessionLayout.showsMinimizedBar(cameraStageOn: false, minimized: true))
        XCTAssertFalse(CameraSessionLayout.showsExpandedCard(cameraStageOn: false, minimized: false))
        XCTAssertFalse(CameraSessionLayout.showsExpandedCard(cameraStageOn: false, minimized: true))
        XCTAssertTrue(CameraSessionLayout.keepsCameraOffLayout(cameraStageOn: false))
    }

    func testCameraChromeStaysUpWhenCaptureBlipsDuringExpand() {
        XCTAssertTrue(CameraSessionLayout.showsCameraChrome(
            policyAllowsStage: true, sessionRunning: false, unavailable: false, alreadyShowing: true))
        XCTAssertTrue(CameraSessionLayout.showsCameraChrome(
            policyAllowsStage: true, sessionRunning: true, unavailable: false, alreadyShowing: false))
        XCTAssertFalse(CameraSessionLayout.showsCameraChrome(
            policyAllowsStage: true, sessionRunning: false, unavailable: false, alreadyShowing: false))
        XCTAssertFalse(CameraSessionLayout.showsCameraChrome(
            policyAllowsStage: false, sessionRunning: false, unavailable: false, alreadyShowing: true))
        XCTAssertFalse(CameraSessionLayout.showsCameraChrome(
            policyAllowsStage: true, sessionRunning: true, unavailable: true, alreadyShowing: true))
        XCTAssertTrue(CameraSessionLayout.keepsCameraOffLayout(cameraStageOn: false))
    }

    func testDownSwipeLeavesPlaylistAndYouTubeBeforeTheTrainingCard() {
        XCTAssertEqual(
            CameraSessionLayout.pullDownResult(
                cameraStageOn: true, playlistExpanded: true, youTubeActive: false, downwardTravel: 120),
            .trainingCard)
        XCTAssertEqual(
            CameraSessionLayout.pullDownResult(
                cameraStageOn: true, playlistExpanded: false, youTubeActive: true, downwardTravel: 120),
            .trainingCard)
        XCTAssertEqual(
            CameraSessionLayout.handleDragResult(
                downwardTravel: 64, horizontalTravel: 8, playlistExpanded: true, youTubeActive: false),
            .trainingCard)
        XCTAssertEqual(
            CameraSessionLayout.handleDragResult(
                downwardTravel: 64, horizontalTravel: 8, playlistExpanded: false, youTubeActive: true),
            .trainingCard)
        XCTAssertFalse(CameraSessionLayout.playlistFillsCard(cameraStageOn: true, playlistExpanded: true))
        XCTAssertTrue(CameraSessionLayout.cameraPlaylistUsesNativeSheet)
        XCTAssertFalse(CameraSessionLayout.cardHostsYouTube)
        XCTAssertEqual(
            CameraSessionLayout.pullDownResult(
                cameraStageOn: true, playlistExpanded: false, youTubeActive: false, downwardTravel: 120),
            .dismissPlayer)
        XCTAssertEqual(
            CameraSessionLayout.pullDownResult(
                cameraStageOn: false, playlistExpanded: false, youTubeActive: false, downwardTravel: 120),
            .dismissPlayer)
        XCTAssertEqual(
            CameraSessionLayout.pullDownResult(
                cameraStageOn: true, playlistExpanded: true, youTubeActive: true, downwardTravel: 40),
            .unchanged)
    }

    func testCameraTopBarHUDShiftsLeftWithoutOverlapWhileRecording() {
        XCTAssertGreaterThanOrEqual(CameraSessionLayout.topBarMinimumGap, 8)
        XCTAssertEqual(CameraSessionLayout.topBarMinimumGap, 10)

        let leadingWidth = CameraSessionLayout.flipButtonSide // 44pt
        let flipWidth = CameraSessionLayout.flipButtonSide    // 44pt
        let idleTrailingWidth = CameraSessionLayout.recordCircleSide + 6 + flipWidth // 94pt
        // Expanded red recording capsule ("59:59" / "12:34") + 6pt gap + 44pt flip button
        let recordingCapsuleWidth: CGFloat = 88
        let recordingTrailingWidth = recordingCapsuleWidth + 6 + flipWidth // 138pt

        // Screen widths: iPhone 17 Pro (402pt), standard (390pt), compact (375pt), minus 32pt outer horizontal padding.
        for screenWidth in [CGFloat(402), CGFloat(390), CGFloat(375)] {
            let barWidth = screenWidth - 32
            let hudWidth: CGFloat = 132 // worst-case "59:59 · 12/15"

            let idle = CameraSessionLayout.topBarHUDPlacement(
                containerWidth: barWidth,
                leadingWidth: leadingWidth,
                hudIdealWidth: hudWidth,
                trailingWidth: idleTrailingWidth,
                isRecording: false
            )
            let idleRecordMinX = barWidth - idleTrailingWidth
            XCTAssertLessThanOrEqual(leadingWidth + 8, idle.minX, "Idle left gap failed at \(screenWidth)pt")
            XCTAssertLessThanOrEqual(idle.maxX + 8, idleRecordMinX, "Idle right gap failed at \(screenWidth)pt")
            if screenWidth >= 390 {
                // Standard & Pro screens keep idle HUD centered on the bar's geometric midline.
                XCTAssertEqual(idle.midX, barWidth / 2, accuracy: 0.5, "Idle HUD should stay centered at \(screenWidth)pt")
            }

            let recording = CameraSessionLayout.topBarHUDPlacement(
                containerWidth: barWidth,
                leadingWidth: leadingWidth,
                hudIdealWidth: hudWidth,
                trailingWidth: recordingTrailingWidth,
                isRecording: true
            )
            let recordingRecordMinX = barWidth - recordingTrailingWidth
            let recordingRecordMaxX = recordingRecordMinX + recordingCapsuleWidth
            let flipMinX = barWidth - flipWidth

            XCTAssertLessThan(recording.midX, idle.midX, "Recording HUD must shift left at \(screenWidth)pt")
            XCTAssertLessThanOrEqual(leadingWidth + CameraSessionLayout.topBarMinimumGap, recording.minX,
                                     "Recording left gap failed at \(screenWidth)pt")
            XCTAssertLessThanOrEqual(recording.maxX + CameraSessionLayout.topBarMinimumGap, recordingRecordMinX,
                                     "Recording right gap failed at \(screenWidth)pt")
            XCTAssertLessThanOrEqual(leadingWidth + 8, recording.minX)
            XCTAssertLessThanOrEqual(recording.maxX + 8, recordingRecordMinX)
            XCTAssertLessThanOrEqual(recordingRecordMaxX, flipMinX)
            XCTAssertEqual(recording.width, hudWidth, accuracy: 0.5, "HUD should not truncate at \(screenWidth)pt")
        }

        // Extreme Dynamic Type stress case on compact 375pt screen still guarantees zero overlap and >= 10pt clearance.
        let compactBar: CGFloat = 343
        let clamped = CameraSessionLayout.topBarHUDPlacement(
            containerWidth: compactBar,
            leadingWidth: leadingWidth,
            hudIdealWidth: 180,
            trailingWidth: recordingTrailingWidth,
            isRecording: true
        )
        let compactRecordMinX = compactBar - recordingTrailingWidth
        XCTAssertLessThanOrEqual(leadingWidth + CameraSessionLayout.topBarMinimumGap, clamped.minX)
        XCTAssertLessThanOrEqual(clamped.maxX + CameraSessionLayout.topBarMinimumGap, compactRecordMinX)
        XCTAssertGreaterThan(clamped.width, 100)
    }

    func testSwipeDownCollapsesOnlyTheExpandedCameraCard() {
        XCTAssertTrue(CameraSessionLayout.swipeCollapsesExpandedCard(
            cameraStageOn: true, minimized: false, playlistExpanded: false, downwardTravel: 64, horizontalTravel: 8))
        XCTAssertFalse(CameraSessionLayout.swipeCollapsesExpandedCard(
            cameraStageOn: true, minimized: false, playlistExpanded: false, downwardTravel: 20, horizontalTravel: 0))
        XCTAssertFalse(CameraSessionLayout.swipeCollapsesExpandedCard(
            cameraStageOn: true, minimized: false, playlistExpanded: false, downwardTravel: 40, horizontalTravel: 80))
        XCTAssertFalse(CameraSessionLayout.swipeCollapsesExpandedCard(
            cameraStageOn: true, minimized: false, playlistExpanded: true, downwardTravel: 120))
        XCTAssertFalse(CameraSessionLayout.swipeCollapsesExpandedCard(
            cameraStageOn: true, minimized: true, playlistExpanded: false, downwardTravel: 80))
        XCTAssertFalse(CameraSessionLayout.swipeCollapsesExpandedCard(
            cameraStageOn: false, minimized: false, playlistExpanded: false, downwardTravel: 80))
        XCTAssertTrue(CameraSessionLayout.cameraOffPullEntersCamera(cameraStageOn: false, downwardTravel: 120))
        XCTAssertFalse(CameraSessionLayout.cameraOffPullEntersCamera(cameraStageOn: false, downwardTravel: 40))
        XCTAssertFalse(CameraSessionLayout.cameraOffPullEntersCamera(cameraStageOn: true, downwardTravel: 120))
        XCTAssertTrue(CameraSessionLayout.keepsCameraOffLayout(cameraStageOn: false))
        XCTAssertEqual(CameraSessionLayout.collapseSwipeDistance, 48)
    }

    func testCameraCardUpwardSwipeNeverExitsOrMovesSheet() {
        XCTAssertFalse(CameraSessionLayout.cameraCardAllowsSwipeUp)
        for upward in [CGFloat(-1), -20, -32, -64, -180, -400] {
            XCTAssertEqual(CameraSessionLayout.cardDragOffset(for: upward), 0,
                           "Upward translation \(upward) must not move the camera sheet")
            XCTAssertEqual(
                CameraSessionLayout.handleDragResult(downwardTravel: upward, horizontalTravel: 0, playlistExpanded: false),
                .springBack,
                "Upward swipe \(upward) must never dismiss AI Assist")
            XCTAssertEqual(
                CameraSessionLayout.handleDragResult(downwardTravel: upward, horizontalTravel: 6, playlistExpanded: true),
                .springBack)
            XCTAssertEqual(
                CameraSessionLayout.handleDragResult(downwardTravel: upward, horizontalTravel: 0, playlistExpanded: false, youTubeActive: true),
                .springBack)
        }
        // Downward drags still track offset and collapse to the minimized bar.
        XCTAssertEqual(CameraSessionLayout.cardDragOffset(for: 64), 64)
        XCTAssertEqual(
            CameraSessionLayout.handleDragResult(downwardTravel: 64, horizontalTravel: 0, playlistExpanded: false),
            .collapse)
    }

    func testCameraDemoUsesTheSameSourceOrderAsThePlayer() {
        XCTAssertEqual(WorkoutDemoSource.select(
            hasCustomImage: false, presentation: .approvedMotion, stillReady: false,
            motionFileReady: true, posterReady: true, legacyOwned: true, youTubeReady: true, photoReady: true),
            .approvedMotion)
        XCTAssertEqual(WorkoutDemoSource.select(
            hasCustomImage: false, presentation: .approvedMotion, stillReady: false,
            motionFileReady: false, posterReady: true, legacyOwned: true, youTubeReady: true, photoReady: true),
            .approvedPoster)
        XCTAssertEqual(WorkoutDemoSource.select(
            hasCustomImage: false, presentation: .placeholder, stillReady: false,
            motionFileReady: false, posterReady: false, legacyOwned: true, youTubeReady: true, photoReady: true),
            .legacyFrames)
        XCTAssertEqual(WorkoutDemoSource.select(
            hasCustomImage: true, presentation: .approvedMotion, stillReady: true,
            motionFileReady: true, posterReady: true, legacyOwned: true, youTubeReady: true, photoReady: true),
            .customImage)
    }

    func testSessionCameraSwitchDoesNotChangeTheSettingsDefault() throws {
        let fresh = UserSettings()
        XCTAssertFalse(fresh.isCameraCoachingEnabled)
        XCTAssertFalse(CameraStageSwitch.sessionEnabled(settingsEnabled: fresh.isCameraCoachingEnabled, override: nil))
        XCTAssertTrue(CameraStageSwitch.sessionEnabled(settingsEnabled: false, override: true))
        XCTAssertFalse(CameraStageSwitch.sessionEnabled(settingsEnabled: true, override: false))
        XCTAssertFalse(CameraStageSwitch.sessionEnabled(settingsEnabled: true, override: nil))
        XCTAssertFalse(fresh.isCameraCoachingEnabled)
        XCTAssertEqual(CameraSessionLayout.cameraCardOpacity, 1)
        XCTAssertTrue(CameraSessionLayout.cameraCardUsesSystemGlass)
        XCTAssertEqual(CameraSessionLayout.cameraCardGlassStyle, "clear")
        XCTAssertEqual(CameraSessionLayout.cameraCardGlassFallback, "ultraThinMaterial")
        XCTAssertEqual(CameraSessionLayout.cameraOnTopReadoutColorName, "MasoColor.text")
        XCTAssertNotEqual(CameraSessionLayout.cameraOnTopReadoutColorName, "MasoColor.textDim")
        XCTAssertEqual(CameraSessionLayout.cameraDemoOpacity, 0.70)
        XCTAssertFalse(CameraSessionLayout.cameraDemoUsesLumaKey)
        XCTAssertEqual(CameraSessionLayout.cameraDemoBackgroundAlpha, 0.20)
        XCTAssertEqual(CameraSessionLayout.cameraDemoKeyedPersonAlpha, 1)
        XCTAssertEqual(CameraSessionLayout.cameraDemoAlpha(chroma: 0), 0.20, accuracy: 0.0001)
        XCTAssertEqual(CameraSessionLayout.cameraDemoAlpha(chroma: 1), 1, accuracy: 0.0001)
        let ramp = CameraSessionLayout.cameraDemoGrayChroma
            + 0.25 * (CameraSessionLayout.cameraDemoPersonChroma - CameraSessionLayout.cameraDemoGrayChroma)
        let quarter = CameraSessionLayout.cameraDemoAlpha(chroma: ramp)
        let linearQuarter = 0.20 + (1 - 0.20) * 0.25
        XCTAssertLessThan(quarter, linearQuarter)
        XCTAssertFalse(CameraSessionLayout.cameraDemoShowsColorBackdrop)
        XCTAssertEqual(CameraSessionLayout.cameraDemoPersonOpacity, CameraSessionLayout.cameraDemoOpacity)
        XCTAssertEqual(CameraSessionLayout.cameraDemoBackgroundOpacity, CameraSessionLayout.cameraDemoOpacity)
        XCTAssertNotEqual(CameraSessionLayout.cameraDemoPersonOpacity, 0.9)
        XCTAssertFalse(CameraSessionLayout.cameraDemoFollowsCardOpacity)
        XCTAssertEqual(CameraSessionLayout.cameraCardContentBottomInset, 16)
        XCTAssertEqual(CameraSessionLayout.bottomInset, 8)
        XCTAssertTrue(CameraDemoPersonSplit.maskIsUsable(personFraction: 0.2))
        XCTAssertFalse(CameraDemoPersonSplit.maskIsUsable(personFraction: 0.01))
        XCTAssertEqual(CameraSessionLayout.sheetHandleWidth, 36)
        XCTAssertEqual(CameraSessionLayout.sheetHandleHeight, 5)
        XCTAssertFalse(CameraSessionLayout.cameraCardAllowsSwipeUp)
        XCTAssertEqual(CameraSessionLayout.cardDragOffset(for: -120), 0)
        XCTAssertEqual(CameraSessionLayout.cardDragOffset(for: -32), 0)
        XCTAssertEqual(CameraSessionLayout.cardDragOffset(for: 0), 0)
        XCTAssertEqual(CameraSessionLayout.cardDragOffset(for: 40), 40)
        XCTAssertEqual(CameraSessionLayout.collapseSwipeDistance, 48)
        XCTAssertEqual(CameraSessionLayout.handleDragResult(downwardTravel: 64, horizontalTravel: 8, playlistExpanded: false), .collapse)
        XCTAssertEqual(CameraSessionLayout.handleDragResult(downwardTravel: -32, horizontalTravel: 0, playlistExpanded: false), .springBack)
        XCTAssertEqual(CameraSessionLayout.handleDragResult(downwardTravel: -64, horizontalTravel: 8, playlistExpanded: false), .springBack)
        XCTAssertEqual(CameraSessionLayout.handleDragResult(downwardTravel: -240, horizontalTravel: 0, playlistExpanded: false), .springBack)
        XCTAssertEqual(CameraSessionLayout.handleDragResult(downwardTravel: -20, horizontalTravel: 0, playlistExpanded: false), .springBack)
        XCTAssertEqual(CameraSessionLayout.handleDragResult(downwardTravel: 20, horizontalTravel: 0, playlistExpanded: false), .springBack)
        XCTAssertEqual(CameraSessionLayout.handleDragResult(downwardTravel: 80, horizontalTravel: 0, playlistExpanded: true), .trainingCard)
        XCTAssertEqual(CameraStageSwitch.shrinkSymbol, "camcorder.fill")
        XCTAssertEqual(CameraStageSwitch.enterCameraSymbol, "person.fill.viewfinder")
        XCTAssertEqual(CameraStageSwitch.enterCameraChevron, "chevron.down")
        XCTAssertTrue(CameraStageSwitch.showsEnterCameraButton(cameraStageOn: false))
        XCTAssertFalse(CameraStageSwitch.showsEnterCameraButton(cameraStageOn: true))
        XCTAssertTrue(CameraStageSwitch.showsOpenCameraButton(cameraStageOn: false))
        XCTAssertEqual(CameraStageSwitch.heartRatePlacement(cameraStageOn: false), "sheet.topTrailing")
        XCTAssertEqual(CameraStageSwitch.heartRatePlacement(cameraStageOn: true), "card.topTrailing")
        XCTAssertEqual(CameraSessionLayout.heartRateCornerInset, 20)
        XCTAssertEqual(CameraStageSwitch.cameraOnElapsedTextStyle, "headline")
        XCTAssertEqual(CameraStageSwitch.cameraOnElapsedTextColorName, "MasoColor.text")
        XCTAssertNotEqual(CameraStageSwitch.cameraOnElapsedTextColorName, "MasoColor.textDim")
        XCTAssertTrue(CameraSessionLayout.cardBodyAcceptsDrag(playlistExpanded: false))
        XCTAssertFalse(CameraSessionLayout.cardBodyAcceptsDrag(playlistExpanded: true))
        XCTAssertFalse(CameraSessionLayout.cardDragIsHandleOnly)
        XCTAssertEqual(ExerciseTutorialControl.symbol, "YouTubeIcon")
        XCTAssertNotEqual(ExerciseTutorialControl.symbol, "play.rectangle.fill")
        XCTAssertEqual(ExerciseTutorialControl.placement, "hero.bottomTrailing")
        XCTAssertEqual(ExerciseTutorialControl.iconSize, 22)
        XCTAssertTrue(ExerciseTutorialControl.playsInHero)
        XCTAssertEqual(ExerciseTutorialControl.letterboxFill, "MasoColor.background")
        let svg = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Maso/Assets.xcassets/YouTubeIcon.imageset/youtube-icon.svg"), encoding: .utf8)
        XCTAssertTrue(svg.contains("fill=\"#f00\""))
        XCTAssertTrue(svg.contains("fill=\"#fff\""))
        XCTAssertFalse(svg.contains("play.rectangle"))
        let full = CameraSessionParameterSummary.text(setNumber: 2, totalSets: 4, reps: 10, weight: "40 kg", duration: "0:45", languageCode: "en")
        XCTAssertEqual(full, "40 kg, 10 reps, 4 sets")
        XCTAssertEqual(CameraTopClockParts.components("12:05"), ["12", "05"])
        XCTAssertEqual(CameraTopClockParts.components("1:02:05"), ["1", "02", "05"])
        XCTAssertFalse(full.contains("…"))
        XCTAssertTrue(CameraSessionLayout.cameraParameterEntryShowsFullText)
        XCTAssertTrue(CameraSessionLayout.cameraParameterEntryPresentsExistingSheet)
        XCTAssertEqual(CameraStageSwitch.shrinkPlacement, "player.topTrailing")
        XCTAssertFalse(CameraStageSwitch.showsExpandButton(cameraStageOn: true, cardMinimized: false))
        XCTAssertFalse(CameraStageSwitch.showsExpandButton(cameraStageOn: true, cardMinimized: true))
        XCTAssertFalse(CameraStageSwitch.showsExpandButton(cameraStageOn: false, cardMinimized: false))
        XCTAssertFalse(CameraStageSwitch.showsShrinkButton(cameraStageOn: false))
        XCTAssertFalse(CameraStageSwitch.showsShrinkButton(cameraStageOn: true))
        XCTAssertFalse(CameraSessionLayout.showsTransportRow(cameraStageOn: true))
        XCTAssertTrue(CameraSessionLayout.showsTransportRow(cameraStageOn: false))
        XCTAssertEqual(CameraSessionLayout.elapsedPlacement(cameraStageOn: true), "topBar.center")
        XCTAssertEqual(CameraSessionLayout.elapsedPlacement(cameraStageOn: false), "transport.center")
        XCTAssertEqual(CameraSessionLayout.liveRepPlacement(cameraStageOn: true), "topBar.center")
        XCTAssertEqual(CameraSessionLayout.liveRepPlacement(cameraStageOn: false), "none")
        XCTAssertEqual(CameraSessionLayout.topBarReadoutSpacing, 16)
        XCTAssertEqual(CameraStageSwitch.transitionResponse, 0.5)
        XCTAssertEqual(CameraStageSwitch.transitionDamping, 0.86)
        XCTAssertTrue(CameraStageSwitch.morphsMinimizedBar)
        XCTAssertTrue(CameraStageSwitch.usesSharedStageSheet)
        XCTAssertTrue(CameraStageSwitch.keepsChromeWhileMinimizing)
        let cameraOnMinimized = CameraStageSwitch.restoredPresentation(
            settingsEnabled: false, override: true, cardMinimized: true)
        XCTAssertTrue(cameraOnMinimized.cameraEnabled)
        XCTAssertTrue(cameraOnMinimized.cardMinimized)
        let cameraOnExpanded = CameraStageSwitch.restoredPresentation(
            settingsEnabled: false, override: true, cardMinimized: false)
        XCTAssertTrue(cameraOnExpanded.cameraEnabled)
        XCTAssertFalse(cameraOnExpanded.cardMinimized)
        let cameraOff = CameraStageSwitch.restoredPresentation(
            settingsEnabled: true, override: false, cardMinimized: true)
        XCTAssertFalse(cameraOff.cameraEnabled)
        XCTAssertFalse(cameraOff.cardMinimized)
        let settingsDefault = CameraStageSwitch.restoredPresentation(
            settingsEnabled: fresh.isCameraCoachingEnabled, override: nil, cardMinimized: false)
        XCTAssertFalse(settingsDefault.cameraEnabled)
        XCTAssertFalse(settingsDefault.cardMinimized)
        XCTAssertFalse(fresh.isCameraCoachingEnabled)
        XCTAssertTrue(CameraSessionLayout.showsCameraChrome(
            policyAllowsStage: true, sessionRunning: false, unavailable: false, alreadyShowing: true))
        XCTAssertTrue(CameraSessionLayout.swipeCollapsesExpandedCard(
            cameraStageOn: true, minimized: false, playlistExpanded: false, downwardTravel: 64))
        XCTAssertFalse(CameraSessionLayout.swipeCollapsesExpandedCard(
            cameraStageOn: false, minimized: false, playlistExpanded: false, downwardTravel: 80))
    }

    @MainActor
    func testCameraParameterSummaryAcrossAllTwelveLanguagesAndSafeRecordingStop() throws {
        let codes = ["ar", "de", "en", "es", "fr", "it", "ja", "ko", "pt-BR", "ru", "zh-Hans", "zh-Hant"]
        for code in codes {
            let line = CameraSessionParameterSummary.text(
                setNumber: 1, totalSets: 3, reps: 8, weight: "60 kg", duration: nil, languageCode: code)
            XCTAssertTrue(line.contains("60 kg"), "Missing weight for \(code): \(line)")
            XCTAssertTrue(line.contains("8"), "Missing reps for \(code): \(line)")
            XCTAssertTrue(line.contains("3"), "Missing sets for \(code): \(line)")
            XCTAssertFalse(line.contains("…"), "Unexpected truncation for \(code): \(line)")
        }

        // Safe stop while recording preserves the finished movie fragment and notifies attachment callback.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("maso-safe-close-\(UUID().uuidString).mov")
        try Data([0x00, 0x01, 0x02]).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let footage = CoachingWorkoutFootage()
        var closedCallbackFired = false
        footage.onFragmentClosed = { closedCallbackFired = true }
        footage.openFragment(url: tempURL)
        footage.didStartFragment()
        // Simulate ~0.2s elapsed before user taps Close Camera (✕) while recording.
        Thread.sleep(forTimeInterval: 0.12)
        footage.stopCapture(userInitiated: true)
        footage.absorb(url: tempURL, succeeded: true)

        XCTAssertTrue(closedCallbackFired)
        XCTAssertTrue(footage.didRecord)
        XCTAssertEqual(footage.fragments.count, 1)
        XCTAssertEqual(footage.fragments.first?.url, tempURL)
    }

    func testForgottenCompleteDropsTheStillTailEvenIfTheTimelineSaysExercise() {
        var samples: [CoachingCaptureSample] = []
        for second in 0..<9 {
            samples.append(captureSample(time: Double(second), signal: .working, reps: second / 2, movement: .squat))
        }
        for second in 9..<30 {
            samples.append(captureSample(time: Double(second), signal: .lockout, reps: 4, movement: .squat, motion: 0))
        }
        let timeline = [CoachingTimelineMark(time: 0, kind: .exercise, title: "Back squat", setNumber: 1)]
        let plan = CoachingCutPlanner().plan(samples: samples, timeline: timeline, duration: 30)
        let training = plan.clips.filter(\.included)
        XCTAssertEqual(training.count, 1)
        XCTAssertEqual(training[0].start, 0, accuracy: 0.01)
        XCTAssertEqual(training[0].end, 9.75, accuracy: 0.01)
        XCTAssertEqual(training[0].title, "Back squat")
        let idle = plan.clips.filter { $0.kind == .idle }
        XCTAssertEqual(idle.count, 1)
        XCTAssertFalse(idle[0].included)
        XCTAssertGreaterThanOrEqual(idle[0].start, 9)
        XCTAssertEqual(idle[0].end, 30, accuracy: 0.01)
        XCTAssertFalse(plan.offerFullRecording)
    }

    func testRestTimelineDoesNotDeleteMovementAndSeatedRestIsRemoved() {
        let working = (0..<5).map { captureSample(time: Double($0), signal: .working, reps: 1, movement: .squat) }
        let restingTimeline = [CoachingTimelineMark(time: 0, kind: .rest, title: "Rest", setNumber: nil)]
        let kept = CoachingCutPlanner().plan(samples: working, timeline: restingTimeline, duration: 5)
        XCTAssertFalse(CoachingCutTimeline.marks(kept.clips).contains { $0.training })
        XCTAssertTrue(kept.clips.contains { $0.kind == .idle && !$0.included })

        var mixed: [CoachingCaptureSample] = []
        mixed += (0..<3).map { captureSample(time: Double($0), signal: .working, reps: 1, movement: .squat) }
        mixed += (3..<8).map { captureSample(time: Double($0), signal: .seated, reps: 1, movement: .squat, motion: 0) }
        mixed += (8..<12).map { captureSample(time: Double($0), signal: .working, reps: 2, movement: .squat) }
        let split = CoachingCutPlanner().plan(
            samples: mixed,
            timeline: [CoachingTimelineMark(time: 0, kind: .exercise, title: "Squat", setNumber: 2)],
            duration: 12)
        let training = split.clips.filter(\.included)
        XCTAssertEqual(training.count, 2)
        XCTAssertLessThan(training[0].end, 5)
        XCTAssertGreaterThan(training[1].start, 6)
        XCTAssertTrue(split.clips.contains { $0.kind == .idle && !$0.included })
    }

    func testPaddingMergesClipsThatSitLessThanTwoSecondsApart() {
        let samples = [
            captureSample(time: 0, signal: .working, reps: 1, movement: .squat),
            captureSample(time: 2, signal: .seated, reps: 1, movement: .squat, motion: 0),
            captureSample(time: 4.2, signal: .working, reps: 2, movement: .squat),
            captureSample(time: 6, signal: .working, reps: 2, movement: .squat)
        ]
        let plan = CoachingCutPlanner().plan(samples: samples, timeline: [], duration: 6)
        XCTAssertEqual(plan.clips.count, 1)
        XCTAssertEqual(plan.clips[0].start, 0, accuracy: 0.01)
        XCTAssertEqual(plan.clips[0].end, 6, accuracy: 0.01)
    }

    func testUncertainFramesAreKeptAndAShortLockoutStaysIn() {
        let crowded = [captureSample(time: 0, personCount: 2, signal: .lost, reps: 0, movement: .other)]
        let uncertain = CoachingCutPlanner().plan(samples: crowded, timeline: [], duration: 4)
        XCTAssertEqual(uncertain.clips.count, 1)
        XCTAssertEqual(uncertain.clips[0].kind, .uncertain)
        XCTAssertTrue(uncertain.clips[0].included)

        let lockout = [
            captureSample(time: 0, signal: .working, reps: 1, movement: .press),
            captureSample(time: 2, signal: .lockout, reps: 1, movement: .press, motion: 0),
            captureSample(time: 5, signal: .working, reps: 2, movement: .press)
        ]
        let kept = CoachingCutPlanner().plan(samples: lockout, timeline: [], duration: 7)
        XCTAssertEqual(kept.clips.count, 1)
        XCTAssertEqual(kept.clips[0].end, 7, accuracy: 0.01)
        XCTAssertFalse(kept.offerFullRecording)
    }

    func testPartialBodyLocksCountsAndARealExitStillReleases() {
        func leg(standing: Bool) -> [CoachingJoint: CoachingJointPoint] {
            let hipY = standing ? 0.62 : 0.40
            let hipX = standing ? 0.46 : 0.30
            return [
                .leftHip: CoachingJointPoint(x: hipX, y: hipY, confidence: 0.5),
                .leftKnee: CoachingJointPoint(x: 0.46, y: 0.38, confidence: 0.5)
            ]
        }
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: leg(standing: true)), .recognized)
        let oneArm: [CoachingJoint: CoachingJointPoint] = [
            .leftShoulder: CoachingJointPoint(x: 0.42, y: 0.7, confidence: 0.5),
            .leftElbow: CoachingJointPoint(x: 0.42, y: 0.5, confidence: 0.5),
            .leftWrist: CoachingJointPoint(x: 0.42, y: 0.3, confidence: 0.5)
        ]
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: oneArm), .recognized)
        var lock = CoachingPersonLock()
        let start = Date(timeIntervalSince1970: 8_200)
        let seen = lock.update(bodies: [leg(standing: true)], now: start)
        XCTAssertEqual(seen.personCount, 1)
        XCTAssertEqual(lock.update(bodies: [], now: start.addingTimeInterval(0.12)).personCount, 1)
        var counter = CoachingRepCounter()
        let stood = CoachingPoseFrame(personCount: 1, joints: leg(standing: true))
        let deep = CoachingPoseFrame(personCount: 1, joints: leg(standing: false))
        XCTAssertNotEqual(counter.observe(movement: .squat, frame: stood, now: start).signal, .lost)
        let working = counter.observe(movement: .squat, frame: deep, now: start.addingTimeInterval(0.5))
        XCTAssertEqual(working.signal, .working)
        XCTAssertEqual(counter.observe(movement: .squat, frame: stood, now: start.addingTimeInterval(1.1)).count, 1)
        var coach = CoachingVoiceCoach()
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 0, phase: working.phase, movement: .squat, signal: working.signal,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: start.addingTimeInterval(0.5)), "sit down slowly")
        let released = lock.update(bodies: [], now: start.addingTimeInterval(0.12 + CoachingPersonLock.releaseAfter))
        XCTAssertEqual(released.personCount, 0)
        XCTAssertTrue(released.joints.isEmpty)
    }

    func testStaticHalfBodyLockKeepsOriginalAndRequiresMovementEvidence() {
        let start = Date(timeIntervalSince1970: 500)
        let seated: [CoachingJoint: CoachingJointPoint] = [
            .nose: point(0.3, 0.85), .leftShoulder: point(0.25, 0.7),
            .leftElbow: point(0.25, 0.5), .leftWrist: point(0.25, 0.3)]
        let passer: [CoachingJoint: CoachingJointPoint] = [
            .leftShoulder: point(0.72, 0.75), .rightShoulder: point(0.92, 0.75),
            .leftHip: point(0.72, 0.45), .rightHip: point(0.92, 0.45)]
        var lock = CoachingPersonLock()
        for i in 0...300 {
            let pose = lock.update(bodies: i == 0 ? [seated] : [passer, seated], now: start.addingTimeInterval(Double(i) / 10))
            XCTAssertEqual(pose.joints, seated)
            XCTAssertFalse(pose.held)
        }
        XCTAssertTrue(lock.update(bodies: [passer], now: start.addingTimeInterval(30.1)).held)
        XCTAssertEqual(lock.update(bodies: [passer], now: start.addingTimeInterval(31)).personCount, 0)
        XCTAssertEqual(lock.update(bodies: [seated], now: start.addingTimeInterval(32)).joints, seated)
        let frame = CoachingPoseFrame(personCount: 1, joints: seated)
        XCTAssertTrue(CoachingPoseFraming.canCount(.curl, frame, minimumConfidence: 0.5))
        XCTAssertFalse(CoachingPoseFraming.canCount(.squat, frame, minimumConfidence: 0.5))
        for movement in [CoachingMovement.squat, .hinge, .lunge] {
            var counter = CoachingRepCounter()
            for (index, y) in [0.65, 0.35, 0.65].enumerated() {
                var partial = frame
                partial.joints[.leftHip] = point(0.25, y)
                let observation = counter.observe(movement: movement, frame: partial, now: start.addingTimeInterval(Double(index)))
                XCTAssertEqual(observation.signal, .lost)
                XCTAssertEqual(observation.count, 0)
            }
        }
    }

    func testPaceRequiresThreeFastIntervalsAndResetsAcrossGaps() {
        XCTAssertEqual(CoachingPace.target(tempo: .strength, movement: .press), 2.5)
        XCTAssertEqual(CoachingPace.target(tempo: .strength, movement: .press, prescribed: 4), 4)
        XCTAssertEqual(CoachingPace.target(tempo: .strength, movement: .press, prescribed: .infinity), 2.5)
        XCTAssertNil(CoachingPace.target(tempo: .explosive, movement: .press, prescribed: 4))
        XCTAssertEqual(CoachingPace.target(tempo: .hypertrophy, movement: .squat), 2.5)
        XCTAssertNil(CoachingPace.target(tempo: .explosive, movement: .squat))
        XCTAssertNil(CoachingPace.target(tempo: .isometric, movement: .press))
        XCTAssertNil(CoachingPace.target(tempo: .strength, movement: .other))
        XCTAssertNil(CoachingPace.target(tempo: nil, movement: .curl))
        var pace = CoachingPace()
        for i in 0..<3 { pace.observe(previousCount: i, count: i+1, at: Double(i), target: 2.5) }
        XCTAssertNil(pace.cueAt)
        pace.breakSequence()
        for i in 3...5 { pace.observe(previousCount: i, count: i+1, at: Double(i), target: 2.5) }
        XCTAssertNil(pace.cueAt)
        pace.observe(previousCount: 6, count: 7, at: 6, target: 2.5)
        XCTAssertEqual(pace.cueAt, 6)
        XCTAssertFalse(pace.takeSpeech(at: 6))
        XCTAssertTrue(pace.takeSpeech(at: 7.25))
        XCTAssertFalse(pace.takeSpeech(at: 7.5))
        for i in 7...12 { pace.observe(previousCount: i, count: i+1, at: Double(i), target: 2.5) }
        XCTAssertEqual(pace.cueAt, 6)
        pace.observe(previousCount: 13, count: 14, at: 12.1, target: 2.5)
        XCTAssertNil(pace.cueAt)
        pace.observe(previousCount: 14, count: 16, at: 13, target: 2.5)
        XCTAssertNil(pace.cueAt)
    }

    func testPoseTurnsGreenOnlyWhenTheTorsoIsLocked() {
        var unsure: [CoachingJoint: CoachingJointPoint] = [
            .leftWrist: CoachingJointPoint(x: 0.2, y: 0.4, confidence: 0.5)
        ]
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: unsure), .uncertain)
        XCTAssertEqual(CoachingPoseFraming.overlayColorName(.uncertain), "white")
        unsure[.leftShoulder] = CoachingJointPoint(x: 0.42, y: 0.72, confidence: 0.5)
        unsure[.rightShoulder] = CoachingJointPoint(x: 0.58, y: 0.72, confidence: 0.5)
        unsure[.leftHip] = CoachingJointPoint(x: 0.46, y: 0.5, confidence: 0.45)
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: unsure), .recognized)
        XCTAssertEqual(CoachingPoseFraming.overlayColorName(.recognized), "green")
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: [:]), .none)
        XCTAssertEqual(CoachingPoseFraming.overlayColorName(.none), "none")
    }

    func testLockHoldsThroughAFlickerAndACroppedLimbStillCounts() {
        func body(confidence: Double = 0.8) -> [CoachingJoint: CoachingJointPoint] {
            [
                .leftShoulder: CoachingJointPoint(x: 0.42, y: 0.74, confidence: confidence),
                .rightShoulder: CoachingJointPoint(x: 0.58, y: 0.74, confidence: confidence),
                .leftHip: CoachingJointPoint(x: 0.46, y: 0.52, confidence: confidence),
                .rightHip: CoachingJointPoint(x: 0.54, y: 0.52, confidence: confidence)
            ]
        }
        var fresh = CoachingPersonLock()
        let start = Date(timeIntervalSince1970: 7_000)
        let stray = fresh.update(bodies: [[.leftWrist: CoachingJointPoint(x: 0.2, y: 0.4, confidence: 0.5)]], now: start)
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: stray.joints), .uncertain)
        XCTAssertTrue(fresh.update(bodies: [], now: start.addingTimeInterval(0.12)).joints.isEmpty)

        var lock = CoachingPersonLock()
        let seen = lock.update(bodies: [body()], now: start)
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: seen.joints), .recognized)
        let flicker = lock.update(bodies: [], now: start.addingTimeInterval(0.12))
        XCTAssertEqual(flicker.personCount, 1)
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: flicker.joints), .recognized)
        let dipped = lock.update(bodies: [body(confidence: 0.36)], now: start.addingTimeInterval(0.24))
        XCTAssertEqual(dipped.joints[.leftHip]?.confidence ?? 0, 0.36, accuracy: 0.001)
        XCTAssertEqual(CoachingPoseFraming.certainty(joints: dipped.joints), .uncertain)
        let gap = lock.update(bodies: [], now: start.addingTimeInterval(0.36))
        XCTAssertEqual(gap.personCount, 1)
        let released = lock.update(bodies: [], now: start.addingTimeInterval(0.36 + CoachingPersonLock.releaseAfter))
        XCTAssertEqual(released.personCount, 0)
        XCTAssertTrue(released.joints.isEmpty)

        func arms(flexed: Bool, cropLeftWrist: Bool) -> CoachingPoseFrame {
            var joints: [CoachingJoint: CoachingJointPoint] = [
                .leftShoulder: point(0.40, 0.70), .rightShoulder: point(0.60, 0.70),
                .leftHip: point(0.44, 0.48), .rightHip: point(0.56, 0.48),
                .leftElbow: point(0.40, 0.50), .rightElbow: point(0.60, 0.50),
                .rightWrist: point(flexed ? 0.40 : 0.60, flexed ? 0.48 : 0.30)
            ]
            if cropLeftWrist {
                joints[.leftWrist] = point(-0.2, 0.3, 0.9)
            } else {
                joints[.leftWrist] = point(flexed ? 0.60 : 0.40, flexed ? 0.48 : 0.30)
            }
            return CoachingPoseFrame(personCount: 1, joints: joints)
        }
        var curl = CoachingRepCounter()
        curl.observe(movement: .curl, frame: arms(flexed: false, cropLeftWrist: true), now: start)
        curl.observe(movement: .curl, frame: arms(flexed: true, cropLeftWrist: true), now: start.addingTimeInterval(0.5))
        let counted = curl.observe(movement: .curl, frame: arms(flexed: false, cropLeftWrist: true), now: start.addingTimeInterval(1.1))
        XCTAssertEqual(counted.count, 1)
        XCTAssertNotEqual(counted.signal, .lost)
    }

    func testAConfidenceDipKeepsTheMovingPoseAndAMovingSetIsCut() {
        func pose(standing: Bool, confidence: Double) -> [CoachingJoint: CoachingJointPoint] {
            let hipY = standing ? 0.62 : 0.40
            let hipX = standing ? 0.46 : 0.30
            return [
                .leftShoulder: CoachingJointPoint(x: 0.42, y: 0.78, confidence: confidence),
                .rightShoulder: CoachingJointPoint(x: 0.58, y: 0.78, confidence: confidence),
                .leftHip: CoachingJointPoint(x: hipX, y: hipY, confidence: confidence),
                .rightHip: CoachingJointPoint(x: 1 - hipX, y: hipY, confidence: confidence),
                .leftKnee: CoachingJointPoint(x: 0.46, y: 0.38, confidence: confidence),
                .rightKnee: CoachingJointPoint(x: 0.54, y: 0.38, confidence: confidence)
            ]
        }
        var lock = CoachingPersonLock()
        let start = Date(timeIntervalSince1970: 8_000)
        _ = lock.update(bodies: [pose(standing: true, confidence: 0.8)], now: start)
        let dipped = lock.update(bodies: [pose(standing: false, confidence: 0.36)], now: start.addingTimeInterval(0.2))
        XCTAssertEqual(dipped.joints[.leftHip]?.y ?? 0, 0.40, accuracy: 0.001)
        XCTAssertEqual(dipped.personCount, 1)

        var counter = CoachingRepCounter()
        let stood = CoachingPoseFrame(personCount: 1, joints: pose(standing: true, confidence: 0.8))
        let deep = CoachingPoseFrame(personCount: dipped.personCount, joints: dipped.joints)
        XCTAssertEqual(counter.observe(movement: .squat, frame: stood, now: start).signal, .lockout)
        let working = counter.observe(movement: .squat, frame: deep, now: start.addingTimeInterval(0.5))
        XCTAssertEqual(working.signal, .working)
        XCTAssertEqual(counter.observe(movement: .squat, frame: stood, now: start.addingTimeInterval(1.1)).count, 1)
        var coach = CoachingVoiceCoach()
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 0, phase: working.phase, movement: .squat, signal: working.signal,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "en", now: start.addingTimeInterval(0.5)), "sit down slowly")

        var samples = (0..<10).map { captureSample(time: Double($0), signal: .lockout, reps: 0, movement: .squat, motion: 0.05) }
        samples += (10..<20).map { captureSample(time: Double($0), signal: .lockout, reps: 0, movement: .squat, motion: 0) }
        let plan = CoachingCutPlanner().plan(samples: samples, timeline: [], duration: 20)
        XCTAssertFalse(plan.offerFullRecording)
        let training = plan.clips.filter(\.included)
        XCTAssertEqual(training.count, 1)
        XCTAssertLessThan(training[0].end, 12)
        XCTAssertGreaterThan(training[0].end, 9)
        XCTAssertTrue(plan.clips.contains { $0.kind == .idle && !$0.included })
    }

    func testSquatCountsWithoutAnklesAndIgnoresAWeakerSecondBody() {
        func leg(standing: Bool) -> [CoachingJoint: CoachingJointPoint] {
            let hipY = standing ? 0.62 : 0.40
            let hipX = standing ? 0.46 : 0.30
            return [
                .leftShoulder: CoachingJointPoint(x: 0.42, y: 0.78, confidence: 0.5),
                .rightShoulder: CoachingJointPoint(x: 0.58, y: 0.78, confidence: 0.5),
                .leftHip: CoachingJointPoint(x: hipX, y: hipY, confidence: 0.5),
                .rightHip: CoachingJointPoint(x: 1 - hipX, y: hipY, confidence: 0.5),
                .leftKnee: CoachingJointPoint(x: 0.46, y: 0.38, confidence: 0.5),
                .rightKnee: CoachingJointPoint(x: 0.54, y: 0.38, confidence: 0.5),
                .leftAnkle: CoachingJointPoint(x: 0.46, y: 0.1, confidence: 0.15)
            ]
        }
        var counter = CoachingRepCounter()
        let start = Date(timeIntervalSince1970: 5_000)
        let standing = CoachingPoseFrame(personCount: CoachingPoseFraming.lockedPersonCount(keptPrimary: true), joints: leg(standing: true))
        let deep = CoachingPoseFrame(personCount: 1, joints: leg(standing: false))
        XCTAssertEqual(counter.observe(movement: .squat, frame: standing, now: start).count, 0)
        XCTAssertEqual(counter.observe(movement: .squat, frame: deep, now: start.addingTimeInterval(0.5)).signal, .working)
        XCTAssertEqual(counter.observe(movement: .squat, frame: standing, now: start.addingTimeInterval(1.1)).count, 1)

        let weak: [CoachingJoint: CoachingJointPoint] = [
            .leftShoulder: CoachingJointPoint(x: 0.1, y: 0.9, confidence: 0.41),
            .rightShoulder: CoachingJointPoint(x: 0.16, y: 0.9, confidence: 0.41),
            .leftHip: CoachingJointPoint(x: 0.12, y: 0.86, confidence: 0.41)
        ]
        let chosen = CoachingPoseFraming.primaryJoints([weak, leg(standing: true)])
        XCTAssertEqual(chosen?[.leftShoulder]?.x ?? 0, 0.42, accuracy: 0.001)
        XCTAssertEqual(CoachingPoseFraming.lockedPersonCount(keptPrimary: chosen != nil), 1)
        XCTAssertNotEqual(CoachingPoseFraming.lockedPersonCount(keptPrimary: false), 2)
    }

    func testVisiblePartsFinishARepWithoutFeetAndRestDoesNot() {
        func hips(y: Double) -> CoachingPoseFrame {
            CoachingPoseFrame(personCount: 1, joints: [
                .leftHip: point(0.42, y), .leftKnee: point(0.44, 0.32),
                .rightHip: point(0.58, y)
            ])
        }
        var counter = CoachingRepCounter()
        let start = Date(timeIntervalSince1970: 8_800)
        XCTAssertEqual(counter.observe(movement: .squat, frame: hips(y: 0.62), now: start).count, 0)
        counter.observe(movement: .squat, frame: hips(y: 0.40), now: start.addingTimeInterval(0.5))
        XCTAssertEqual(counter.observe(movement: .squat, frame: hips(y: 0.62), now: start.addingTimeInterval(1.1)).count, 1)
        var twitch = CoachingRepCounter()
        twitch.observe(movement: .squat, frame: hips(y: 0.62), now: start)
        twitch.observe(movement: .squat, frame: hips(y: 0.40), now: start.addingTimeInterval(0.05))
        XCTAssertEqual(twitch.observe(movement: .squat, frame: hips(y: 0.62), now: start.addingTimeInterval(0.2)).count, 0)
        var resting = CoachingRepCounter()
        resting.observe(movement: .squat, frame: hips(y: 0.62), now: start, resting: true)
        resting.observe(movement: .squat, frame: hips(y: 0.40), now: start.addingTimeInterval(0.5), resting: true)
        XCTAssertEqual(resting.observe(movement: .squat, frame: hips(y: 0.62), now: start.addingTimeInterval(1.1), resting: true).count, 0)
        let burst = CoachingRepFeedback.make(previous: 0, count: 1, muted: true)
        XCTAssertEqual(burst?.showsVisual, true)
        XCTAssertEqual(burst?.speaks, false)

        let cue = CoachingCueCatalog.startCue(exerciseId: "squat", name: "Squat", languageCode: "en")
        let first = CoachingExerciseGuidance.firstSet(exerciseID: "squat", cue: cue, alreadyShown: [])
        XCTAssertTrue(first?.contains("shoulder-width") == true)
        XCTAssertNil(CoachingExerciseGuidance.firstSet(exerciseID: "squat", cue: cue, alreadyShown: ["squat"]))
    }

    func testAShallowRepCountsAndTheBurstShowsEvenWhenMuted() {
        func pose(hip: (Double, Double), knee: (Double, Double), ankle: (Double, Double)) -> CoachingPoseFrame {
            CoachingPoseFrame(personCount: 1, joints: [
                .leftShoulder: point(0.40, 0.82), .rightShoulder: point(0.60, 0.82),
                .leftHip: point(hip.0, hip.1), .rightHip: point(1 - hip.0, hip.1),
                .leftKnee: point(knee.0, knee.1), .rightKnee: point(1 - knee.0, knee.1),
                .leftAnkle: point(ankle.0, ankle.1), .rightAnkle: point(1 - ankle.0, ankle.1)
            ])
        }
        // About 135° at the knee: clearly a rep on camera, above the old 130° depth.
        let stand = pose(hip: (0.48, 0.70), knee: (0.48, 0.40), ankle: (0.48, 0.16))
        let shallow = pose(hip: (0.34, 0.54), knee: (0.48, 0.40), ankle: (0.48, 0.16))
        var counter = CoachingRepCounter()
        let start = Date(timeIntervalSince1970: 8_400)
        XCTAssertEqual(counter.observe(movement: .squat, frame: stand, now: start).count, 0)
        counter.observe(movement: .squat, frame: shallow, now: start.addingTimeInterval(0.5))
        let counted = counter.observe(movement: .squat, frame: stand, now: start.addingTimeInterval(1.1))
        XCTAssertEqual(counted.count, 1)
        let heard = CoachingRepFeedback.make(previous: 0, count: counted.count, muted: false)
        XCTAssertEqual(heard, CoachingRepFeedback(count: 1, showsVisual: true, speaks: true))
        let quiet = CoachingRepFeedback.make(previous: 0, count: counted.count, muted: true)
        XCTAssertEqual(quiet, CoachingRepFeedback(count: 1, showsVisual: true, speaks: false))
        var twitch = CoachingRepCounter()
        twitch.observe(movement: .squat, frame: stand, now: start)
        twitch.observe(movement: .squat, frame: shallow, now: start.addingTimeInterval(0.05))
        XCTAssertEqual(twitch.observe(movement: .squat, frame: stand, now: start.addingTimeInterval(0.2)).count, 0)
        XCTAssertNil(CoachingRepFeedback.make(previous: 0, count: 0, muted: false))
    }

    func testMidRangeRepsCountAndATwitchDoesNot() {
        func torso(hipX: Double, hipY: Double, knee: (Double, Double), ankle: (Double, Double)) -> CoachingPoseFrame {
            CoachingPoseFrame(personCount: 1, joints: [
                .leftShoulder: point(0.40, 0.80), .rightShoulder: point(0.60, 0.80),
                .leftHip: point(hipX, hipY), .rightHip: point(1 - hipX, hipY),
                .leftKnee: point(knee.0, knee.1), .rightKnee: point(1 - knee.0, knee.1),
                .leftAnkle: point(ankle.0, ankle.1), .rightAnkle: point(1 - ankle.0, ankle.1)
            ])
        }
        let stand = torso(hipX: 0.42, hipY: 0.62, knee: (0.42, 0.40), ankle: (0.42, 0.18))
        // Knee angle sits between the old 115° depth and the looser 130° depth.
        let midSquat = torso(hipX: 0.32, hipY: 0.52, knee: (0.50, 0.40), ankle: (0.50, 0.15))
        var squat = CoachingRepCounter()
        let start = Date(timeIntervalSince1970: 6_000)
        squat.observe(movement: .squat, frame: stand, now: start)
        squat.observe(movement: .squat, frame: midSquat, now: start.addingTimeInterval(0.5))
        XCTAssertEqual(squat.observe(movement: .squat, frame: stand, now: start.addingTimeInterval(1.1)).count, 1)
        var twitch = CoachingRepCounter()
        twitch.observe(movement: .squat, frame: stand, now: start)
        twitch.observe(movement: .squat, frame: midSquat, now: start.addingTimeInterval(0.05))
        XCTAssertEqual(twitch.observe(movement: .squat, frame: stand, now: start.addingTimeInterval(0.2)).count, 0)

        func arms(flexed: Bool) -> CoachingPoseFrame {
            CoachingPoseFrame(personCount: 1, joints: [
                .leftShoulder: point(0.40, 0.70), .rightShoulder: point(0.60, 0.70),
                .leftElbow: point(0.40, 0.50), .rightElbow: point(0.60, 0.50),
                .leftWrist: point(flexed ? 0.60 : 0.40, flexed ? 0.48 : 0.30),
                .rightWrist: point(flexed ? 0.40 : 0.60, flexed ? 0.48 : 0.30)
            ])
        }
        var curl = CoachingRepCounter()
        curl.observe(movement: .curl, frame: arms(flexed: false), now: start)
        curl.observe(movement: .curl, frame: arms(flexed: true), now: start.addingTimeInterval(0.5))
        XCTAssertEqual(curl.observe(movement: .curl, frame: arms(flexed: false), now: start.addingTimeInterval(1.1)).count, 1)
        var row = CoachingRepCounter()
        row.observe(movement: .row, frame: arms(flexed: false), now: start)
        row.observe(movement: .row, frame: arms(flexed: true), now: start.addingTimeInterval(0.5))
        XCTAssertEqual(row.observe(movement: .row, frame: arms(flexed: false), now: start.addingTimeInterval(1.1)).count, 1)

        var press = CoachingRepCounter()
        press.observe(movement: .press, frame: arms(flexed: false), now: start)
        press.observe(movement: .press, frame: arms(flexed: true), now: start.addingTimeInterval(0.5))
        XCTAssertEqual(press.observe(movement: .press, frame: arms(flexed: false), now: start.addingTimeInterval(1.1)).count, 1)
    }

    func testEdgeJointDoesNotStopAReadableRepAndARowCounts() {
        var joints: [CoachingJoint: CoachingJointPoint] = [:]
        for joint in CoachingMovement.squat.repJoints {
            joints[joint] = CoachingJointPoint(x: 0.5, y: 0.5, confidence: 0.9)
        }
        joints[.leftAnkle] = CoachingJointPoint(x: 0.5, y: 0.01, confidence: 0.9)
        XCTAssertTrue(CoachingPoseFraming.isUsable(
            CoachingPoseFrame(personCount: 1, joints: joints), required: CoachingMovement.squat.repJoints))
        joints[.leftAnkle] = CoachingJointPoint(x: 0.5, y: 0.01, confidence: 0.2)
        XCTAssertTrue(CoachingPoseFraming.isUsable(
            CoachingPoseFrame(personCount: 1, joints: joints),
            required: CoachingPoseFraming.countingJoints(for: .squat)))

        func arms(straight: Bool) -> CoachingPoseFrame {
            let wristY: Double = straight ? 0.25 : 0.62
            let wristX: Double = straight ? 0.45 : 0.55
            return CoachingPoseFrame(personCount: 1, joints: [
                .leftShoulder: CoachingJointPoint(x: 0.40, y: 0.75, confidence: 0.95),
                .rightShoulder: CoachingJointPoint(x: 0.60, y: 0.75, confidence: 0.95),
                .leftElbow: CoachingJointPoint(x: 0.40, y: 0.55, confidence: 0.95),
                .rightElbow: CoachingJointPoint(x: 0.60, y: 0.55, confidence: 0.95),
                .leftWrist: CoachingJointPoint(x: straight ? 0.40 : 0.48, y: wristY, confidence: 0.95),
                .rightWrist: CoachingJointPoint(x: straight ? 0.60 : wristX, y: wristY, confidence: 0.95)
            ])
        }
        var counter = CoachingRepCounter()
        let start = Date(timeIntervalSince1970: 4_000)
        XCTAssertEqual(counter.observe(movement: .row, frame: arms(straight: true), now: start).count, 0)
        XCTAssertEqual(counter.observe(movement: .row, frame: arms(straight: false), now: start.addingTimeInterval(0.5)).signal, .working)
        XCTAssertEqual(counter.observe(movement: .row, frame: arms(straight: true), now: start.addingTimeInterval(1.1)).count, 1)
        var coach = CoachingVoiceCoach()
        XCTAssertEqual(coach.utterance(
            previousCount: 0, count: 0, phase: .descending, movement: .hinge, signal: .working,
            cameraOn: true, repRecognized: true, hasExternalAudioRoute: false, resting: false,
            languageCode: "zh-Hans", now: start), "髋后坐")
        XCTAssertFalse(CoachingSpeechPolicy.decision(hasExternalAudioRoute: false).speak)
    }

    func testHistoryPlaybackUsesTheStoredCut() {
        var samples: [CoachingCaptureSample] = []
        for second in 0..<9 {
            samples.append(captureSample(time: Double(second), signal: .working, reps: second / 2, movement: .squat))
        }
        for second in 9..<30 {
            samples.append(captureSample(time: Double(second), signal: .lockout, reps: 4, movement: .squat, motion: 0))
        }
        let cut = CoachingSessionCut.clips(
            samples: samples,
            timeline: [CoachingTimelineMark(time: 0, kind: .exercise, title: "Back squat", setNumber: 1)],
            duration: 30)
        let training = cut.filter(\.included)
        XCTAssertEqual(training.count, 1)
        XCTAssertLessThan(training[0].end, 12)
        XCTAssertTrue(cut.contains { $0.kind == .idle && !$0.included })
        let file = URL(fileURLWithPath: "/tmp/maso-history.mov")
        let pieces = CoachingWorkoutVideoAssembler.historyPieces(cut: cut, fileURLs: [file], durations: [30])
        XCTAssertEqual(pieces.count, 1)
        XCTAssertEqual(pieces[0].duration, training[0].end - training[0].start, accuracy: 0.05)
        XCTAssertLessThan(pieces[0].duration, 12)
        let short = CoachingSessionCut.clips(
            samples: [captureSample(time: 0, signal: .working, reps: 1, movement: .curl)],
            timeline: [], duration: 1)
        XCTAssertEqual(short.filter(\.included).count, 1)
        XCTAssertNotEqual(short[0].title, "Full recording")
        XCTAssertEqual(short[0].kind, .exercise)
        XCTAssertTrue(CoachingWorkoutFootage.retainsFilesAfterExport)
    }

    func testPortraitExportUprightsFootageOnlyOnce() {
        let render = CGSize(width: 720, height: 1280)
        let portrait = CGSize(width: 720, height: 1280)
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let transpose = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        let identity = CoachingExportOrientation.portraitMatrix(
            naturalSize: portrait, preferredTransform: .identity, render: render, crop: full)
        let doubled = CoachingExportOrientation.portraitMatrix(
            naturalSize: portrait, preferredTransform: transpose, render: render, crop: full)
        let top = CGPoint(x: 360, y: 1200)
        XCTAssertEqual(top.applying(identity).x, 360, accuracy: 1)
        XCTAssertEqual(top.applying(doubled).x, top.applying(identity).x, accuracy: 1)
        XCTAssertEqual(top.applying(doubled).y, top.applying(identity).y, accuracy: 1)
        XCTAssertGreaterThan(top.applying(doubled).y, 1000)
        XCTAssertTrue(CoachingExportOrientation.pixelsAlreadyUpright(naturalSize: portrait, preferredTransform: transpose))
        XCTAssertFalse(CoachingExportOrientation.pixelsAlreadyUpright(naturalSize: portrait, preferredTransform: .identity))
        let landscape = CGSize(width: 1280, height: 720)
        XCTAssertFalse(CoachingExportOrientation.pixelsAlreadyUpright(naturalSize: landscape, preferredTransform: transpose))
        let once = CoachingExportOrientation.upright(naturalSize: landscape, preferredTransform: transpose)
        XCTAssertGreaterThan(once.display.height, once.display.width)
    }

    func testEndCardInstructionDoesNotCoverTheCameraFootage() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("maso-layer-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        if let buffer {
            adaptor.append(buffer, withPresentationTime: .zero)
            adaptor.append(buffer, withPresentationTime: CMTime(value: 1, timescale: 5))
        }
        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        let piece = CoachingWorkoutVideoAssembler.Piece(url: url, sourceStart: 0, duration: 0.2)
        let (item, composition) = try await CoachingWorkoutVideoAssembler.makeItem(
            pieces: [piece], speed: 1, pixelHeight: 540, musicURL: nil, includeEndCard: true)
        let tracks = composition.tracks(withMediaType: .video)
        let instructions = item.videoComposition?.instructions ?? []
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(instructions.count, 2)
        let workout = tracks[0]
        let card = tracks[1]
        for raw in instructions {
            guard let instruction = raw as? AVVideoCompositionInstruction else {
                XCTFail("expected AVVideoCompositionInstruction")
                continue
            }
            let ids = Set(instruction.layerInstructions.map(\.trackID))
            let hitsWorkout = CMTimeCompare(CMTimeRangeGetIntersection(instruction.timeRange, otherRange: workout.timeRange).duration, .zero) > 0
            let hitsCard = CMTimeCompare(CMTimeRangeGetIntersection(instruction.timeRange, otherRange: card.timeRange).duration, .zero) > 0
            if hitsWorkout {
                XCTAssertTrue(ids.contains(workout.trackID))
                XCTAssertFalse(ids.contains(card.trackID))
            }
            if hitsCard {
                XCTAssertTrue(ids.contains(card.trackID))
                XCTAssertFalse(ids.contains(workout.trackID))
            }
        }
    }

    func testHistoryShowsTheVideoEntryOnlyWhenARecordingExists() {
        let saved = "CameraCoaching/session-1.mov"
        XCTAssertEqual(
            WorkoutHistoryVideo.entry(paths: [saved], fileExists: { $0 == saved }),
            .exportSheet)
        XCTAssertEqual(
            WorkoutHistoryVideo.clipURLs(paths: [saved, "CameraCoaching/session-2.mov"], fileExists: { $0 == saved }).count,
            1)
        XCTAssertNil(WorkoutHistoryVideo.entry(paths: [nil, nil], fileExists: { _ in true }))
        XCTAssertNil(WorkoutHistoryVideo.entry(paths: ["../secret.mov", "/tmp/a.mov"], fileExists: { _ in true }))
        XCTAssertNil(WorkoutHistoryVideo.entry(paths: [saved], fileExists: { _ in false }))
        let sessionFile = "CameraCoaching/session-today.mov"
        XCTAssertEqual(
            WorkoutHistoryVideo.entry(paths: [nil], sessionPaths: [[sessionFile]], fileExists: { $0 == sessionFile }),
            .exportSheet)
        XCTAssertFalse(WorkoutHistoryVideo.showsOnHistoryReport(
            isHistory: false, paths: [nil], sessionPaths: [[sessionFile]], fileExists: { _ in true }))
        XCTAssertTrue(WorkoutHistoryVideo.showsOnHistoryReport(
            isHistory: true, paths: [nil], sessionPaths: [[sessionFile]], fileExists: { $0 == sessionFile }))
        XCTAssertTrue(CoachingWorkoutFootage.retainsFilesAfterExport)
        var recorded = SetRecord(id: "set-1", exerciseId: "squat", exerciseName: "Squat", category: .strength, reps: 5, performedAt: Date())
        recorded.workoutSessionID = "today"
        var other = SetRecord(id: "set-2", exerciseId: "curl", exerciseName: "Curl", category: .strength, reps: 8, performedAt: Date())
        other.workoutSessionID = "other"
        let attached = CoachingSessionVideoAttachment.applying(paths: [sessionFile], sessionID: "today", to: [recorded, other])
        XCTAssertEqual(attached[0].coachingSessionVideoPaths, [sessionFile])
        XCTAssertNil(attached[1].coachingSessionVideoPaths)
        XCTAssertEqual(
            CoachingRecordingStore.relativePath(forFile: URL(fileURLWithPath: "/tmp/CameraCoaching/session-today.mov")),
            sessionFile)
        let first = URL(fileURLWithPath: "/tmp/a.mov")
        let second = URL(fileURLWithPath: "/tmp/b.mov")
        let stitched = CoachingWorkoutVideoAssembler.pieces(fileURLs: [first, second], durations: [4, 6])
        XCTAssertEqual(stitched.map(\.url), [first, second])
        XCTAssertEqual(stitched.map(\.duration), [4, 6])
        XCTAssertTrue(stitched.allSatisfy { $0.sourceStart == 0 })
    }

    func testCompletionPrimaryIsVideoOnlyAfterARecording() {
        XCTAssertEqual(WorkoutCompletionAction.primary(didRecord: true), .video)
        XCTAssertNotEqual(WorkoutCompletionAction.primary(didRecord: true), .summary)
        XCTAssertTrue(WorkoutCompletionAction.showsVideo(didRecord: true))
        XCTAssertEqual(WorkoutCompletionAction.primary(didRecord: false), .summary)
        XCTAssertFalse(WorkoutCompletionAction.showsVideo(didRecord: false))
    }

    func testExportPlaysTheAutomaticCutWithoutClipSwitches() {
        var samples: [CoachingCaptureSample] = []
        for second in 0..<9 {
            samples.append(captureSample(time: Double(second), signal: .working, reps: second / 2, movement: .squat))
        }
        for second in 9..<30 {
            samples.append(captureSample(time: Double(second), signal: .lockout, reps: 4, movement: .squat, motion: 0))
        }
        var plan = CoachingCutPlanner().plan(
            samples: samples,
            timeline: [CoachingTimelineMark(time: 0, kind: .exercise, title: "Back squat", setNumber: 1)],
            duration: 30)
        if let index = plan.clips.firstIndex(where: \.included) { plan.clips[index].included = false }
        let selected = plan.exportClips(recordingDuration: 30)
        let played = selected.filter(\.included)
        XCTAssertEqual(played.count, 1)
        XCTAssertEqual(played[0].end, 9.75, accuracy: 0.01)
        XCTAssertTrue(selected.contains { $0.kind == .idle && !$0.included })
        let file = URL(fileURLWithPath: "/tmp/maso-cut.mov")
        let pieces = CoachingWorkoutVideoAssembler.pieces(
            clips: selected,
            fragments: [CoachingFootageFragment(url: file, mediaStart: 0, duration: 30)])
        XCTAssertEqual(pieces.count, 1)
        XCTAssertEqual(pieces[0].duration, 9.75, accuracy: 0.05)

        let short = CoachingCutPlanner().plan(
            samples: [captureSample(time: 0, signal: .working, reps: 1, movement: .curl)],
            timeline: [], duration: 1)
        let kept = short.exportClips(recordingDuration: 20)
        XCTAssertFalse(short.offerFullRecording)
        XCTAssertEqual(kept.filter(\.included).count, 1)
        XCTAssertNotEqual(kept[0].title, "Full recording")
        let empty = CoachingCutPlanner().plan(samples: [], timeline: [], duration: 20)
        let full = empty.exportClips(recordingDuration: 20)
        XCTAssertTrue(empty.offerFullRecording)
        XCTAssertEqual(full.count, 1)
        XCTAssertEqual(full[0].title, "Full recording")
        XCTAssertEqual(full[0].end, 20, accuracy: 0.01)
        let fullPieces = CoachingWorkoutVideoAssembler.pieces(
            clips: full,
            fragments: [CoachingFootageFragment(url: file, mediaStart: 0, duration: 20)])
        XCTAssertEqual(fullPieces.count, 1)
        XCTAssertEqual(fullPieces[0].duration, 20, accuracy: 0.05)
    }

    func testMovingSetWithoutCountsStaysTrainingAndRestStaysIdle() {
        let timeline = [
            CoachingTimelineMark(time: 0, kind: .exercise, title: "Squat", setNumber: 1),
            CoachingTimelineMark(time: 10, kind: .setCompleted, title: "Squat", setNumber: 1),
            CoachingTimelineMark(time: 10, kind: .rest, title: "Rest", setNumber: nil)
        ]
        var samples: [CoachingCaptureSample] = []
        for second in 0..<10 {
            samples.append(captureSample(
                time: Double(second), personCount: 0, signal: .lost, reps: 0, movement: .squat, motion: 0.05))
        }
        for second in 10..<16 {
            samples.append(captureSample(
                time: Double(second), signal: .working, reps: 0, movement: .other, motion: 0.08))
        }
        for second in 16..<28 {
            samples.append(captureSample(
                time: Double(second), signal: .lockout, reps: 0, movement: .squat, motion: 0))
        }
        let plan = CoachingCutPlanner().plan(samples: samples, timeline: timeline, duration: 28)
        let marks = CoachingCutTimeline.marks(plan.clips)
        XCTAssertTrue(marks.contains { $0.training && $0.start < 1 && $0.end > 8 })
        XCTAssertTrue(marks.contains { !$0.training && $0.start >= 9 })
        XCTAssertFalse(marks.contains { $0.training && $0.start >= 12 })
        let splice = CoachingCutTimeline.splice(plan.exportClips(recordingDuration: 28))
        XCTAssertFalse(splice.isEmpty)
        XCTAssertFalse(splice.contains { $0.kind == .idle || !$0.included })
        XCTAssertLessThan(splice.map(\.end).max() ?? 0, 12)
        XCTAssertEqual(CoachingCutTimeline.marks(plan.exportClips(recordingDuration: 28)).filter(\.training).count, marks.filter(\.training).count)
    }

    func testCutTimelineShowsTrainingAndIdleWhileTheSpliceDropsIdle() {
        var samples: [CoachingCaptureSample] = []
        for second in 0..<9 {
            samples.append(captureSample(time: Double(second), signal: .working, reps: second / 2, movement: .squat))
        }
        for second in 9..<30 {
            samples.append(captureSample(time: Double(second), signal: .lockout, reps: 4, movement: .squat, motion: 0))
        }
        let cut = CoachingSessionCut.clips(
            samples: samples,
            timeline: [CoachingTimelineMark(time: 0, kind: .exercise, title: "Back squat", setNumber: 1)],
            duration: 30)
        let marks = CoachingCutTimeline.marks(cut)
        XCTAssertTrue(marks.contains { $0.training && $0.start < 1 })
        XCTAssertTrue(marks.contains { !$0.training && $0.end > 20 })
        XCTAssertEqual(CoachingCutTimeline.clock(marks.first { $0.training }?.end ?? 0), "0:10")
        let splice = CoachingCutTimeline.splice(cut)
        XCTAssertFalse(splice.contains { $0.kind == .idle })
        XCTAssertTrue(splice.allSatisfy(\.included))
        let file = URL(fileURLWithPath: "/tmp/maso-timeline.mov")
        let pieces = CoachingWorkoutVideoAssembler.pieces(
            clips: splice,
            fragments: [CoachingFootageFragment(url: file, mediaStart: 0, duration: 30)])
        XCTAssertEqual(pieces.count, 1)
        XCTAssertLessThan(pieces[0].duration, 12)
    }

    func testVeryLittleKeptFootageStaysMarkedInsteadOfAFullRecording() {
        let sample = [captureSample(time: 0, signal: .working, reps: 1, movement: .curl)]
        let plan = CoachingCutPlanner().plan(samples: sample, timeline: [], duration: 1)
        XCTAssertFalse(plan.offerFullRecording)
        XCTAssertLessThan(plan.keptSeconds, 3)
        XCTAssertEqual(plan.clips.filter(\.included).count, 1)
        XCTAssertEqual(plan.clips.filter(\.included)[0].kind, .exercise)
    }

    func testCutThresholdsMatchAutoCompleteAndMusicDefaultsToHappyHappy() {
        let policy = CoachingAutoCompletePolicy()
        let planner = CoachingCutPlanner()
        XCTAssertEqual(planner.lockoutWaste, policy.lockoutIdle)
        XCTAssertEqual(planner.lostWaste, policy.lostDuration)
        XCTAssertEqual(planner.seatedWaste, policy.seatedDuration)
        XCTAssertEqual(CoachingMusicTrack.catalog.map(\.id), ["happy-happy", "synth-pop"])
        XCTAssertEqual(CoachingMusicTrack.defaultID, "happy-happy")
        XCTAssertTrue(CoachingMusicTrack.catalog.allSatisfy { $0.credit == nil })
    }

    func testMultiRepSetCountsWithBodySwayAndImperfectReturn() {
        let start = Date(timeIntervalSince1970: 9_100)
        // Realistic 8 fps 5-rep curl set with body sway (+0.045 x drift), ±0.012 jitter,
        // and returning 0.04 short of the exact frame-1 wrist position.
        var curl = CoachingRepCounter()
        var t = 0.0
        for rep in 0..<5 {
            let driftX = 0.012 * Double(rep)
            let steps: [(Double, Double)] = [
                (0.30 + 0.04 * (rep > 0 ? 1 : 0), 0.00),
                (0.42, -0.01),
                (0.58, 0.01),
                (0.64, -0.01),
                (0.52, 0.01),
                (0.38, -0.01),
                (0.34, 0.005)
            ]
            for (wristY, jitter) in steps {
                let frame = CoachingPoseFrame(personCount: 1, joints: [
                    .leftShoulder: point(0.40 + driftX + jitter, 0.72),
                    .rightShoulder: point(0.60 + driftX - jitter, 0.72),
                    .leftElbow: point(0.40 + driftX, 0.50 + jitter),
                    .rightElbow: point(0.60 + driftX, 0.50 - jitter),
                    .leftWrist: point(0.42 + driftX + jitter, wristY),
                    .rightWrist: point(0.58 + driftX - jitter, wristY)
                ])
                _ = curl.observe(movement: .curl, frame: frame, now: start.addingTimeInterval(t))
                t += 0.14
            }
        }
        XCTAssertEqual(curl.count, 5)

        // Realistic 8 fps 5-rep squat set with horizontal sway and imperfect standing return.
        var squat = CoachingRepCounter()
        t = 0.0
        for rep in 0..<5 {
            let driftX = 0.015 * Double(rep)
            let hipYs = [rep == 0 ? 0.72 : 0.67, 0.60, 0.46, 0.42, 0.52, 0.66, 0.68]
            for (i, hipY) in hipYs.enumerated() {
                let jitter = i.isMultiple(of: 2) ? 0.008 : -0.008
                let kneeXOffset = (0.72 - hipY) * 0.35
                let frame = CoachingPoseFrame(personCount: 1, joints: [
                    .leftShoulder: point(0.40 + driftX + jitter, hipY + 0.18),
                    .rightShoulder: point(0.60 + driftX - jitter, hipY + 0.18),
                    .leftHip: point(0.42 + driftX, hipY + jitter),
                    .rightHip: point(0.58 + driftX, hipY - jitter),
                    .leftKnee: point(0.42 + driftX - kneeXOffset, 0.40),
                    .rightKnee: point(0.58 + driftX + kneeXOffset, 0.40),
                    .leftAnkle: point(0.41 + driftX, 0.10),
                    .rightAnkle: point(0.59 + driftX, 0.10)
                ])
                _ = squat.observe(movement: .squat, frame: frame, now: start.addingTimeInterval(t))
                t += 0.14
            }
        }
        XCTAssertEqual(squat.count, 5)
    }

    func testWalkIntoFrameThenCompleteSetCountsEveryRep() {
        let start = Date(timeIntervalSince1970: 9_200)
        // Ankle-cropped squat where frame 0 is close to the phone (x=0.25, y=0.80),
        // then user steps back to (x=0.50, y=0.64) and performs 3 squats.
        var squat = CoachingRepCounter()
        var t = 0.0
        let setup: [(Double, Double)] = [(0.25, 0.80), (0.35, 0.72), (0.46, 0.65), (0.50, 0.64), (0.50, 0.64)]
        for (x, y) in setup {
            let frame = CoachingPoseFrame(personCount: 1, joints: [
                .leftHip: point(x - 0.06, y), .leftKnee: point(0.44, 0.32),
                .rightHip: point(x + 0.06, y)
            ])
            _ = squat.observe(movement: .squat, frame: frame, now: start.addingTimeInterval(t))
            t += 0.15
        }
        for _ in 0..<3 {
            for y in [0.64, 0.54, 0.44, 0.42, 0.52, 0.63, 0.64] {
                let frame = CoachingPoseFrame(personCount: 1, joints: [
                    .leftHip: point(0.44, y), .leftKnee: point(0.44, 0.32),
                    .rightHip: point(0.56, y)
                ])
                _ = squat.observe(movement: .squat, frame: frame, now: start.addingTimeInterval(t))
                t += 0.14
            }
        }
        XCTAssertEqual(squat.count, 3)
    }

    func testSwappingVisibleSideAfterFirstFrameDoesNotDeadlock() {
        let start = Date(timeIntervalSince1970: 9_300)
        var counter = CoachingRepCounter()
        // Frame 0 sees only the left arm while stepping in; lifting frames see only the right arm.
        let entry = CoachingPoseFrame(personCount: 1, joints: [
            .leftShoulder: point(0.30, 0.72),
            .leftElbow: point(0.30, 0.52),
            .leftWrist: point(0.30, 0.32)
        ])
        _ = counter.observe(movement: .curl, frame: entry, now: start)

        var t = 0.2
        for _ in 0..<2 {
            for wrist in [(0.60, 0.30), (0.52, 0.42), (0.44, 0.54), (0.52, 0.42), (0.60, 0.30)] {
                let frame = CoachingPoseFrame(personCount: 1, joints: [
                    .rightShoulder: point(0.60, 0.70),
                    .rightElbow: point(0.60, 0.50),
                    .rightWrist: point(wrist.0, wrist.1)
                ])
                _ = counter.observe(movement: .curl, frame: frame, now: start.addingTimeInterval(t))
                t += 0.18
            }
        }
        XCTAssertEqual(counter.count, 2)
    }

    func testOtherStrengthMovementsCountCameraReps() {
        XCTAssertTrue(CoachingMovement.other.countsCameraReps)
        let start = Date(timeIntervalSince1970: 9_400)

        // Lateral raise (mapped to .other): wrists rise to shoulder height and lower.
        var raise = CoachingRepCounter()
        var t = 0.0
        for _ in 0..<3 {
            for wristY in [0.38, 0.52, 0.70, 0.72, 0.55, 0.40] {
                let frame = CoachingPoseFrame(personCount: 1, joints: [
                    .leftShoulder: point(0.42, 0.72), .rightShoulder: point(0.58, 0.72),
                    .leftElbow: point(0.34, (0.72 + wristY) / 2), .rightElbow: point(0.66, (0.72 + wristY) / 2),
                    .leftWrist: point(0.26, wristY), .rightWrist: point(0.74, wristY),
                    .leftHip: point(0.44, 0.46), .rightHip: point(0.56, 0.46)
                ])
                _ = raise.observe(movement: .other, frame: frame, now: start.addingTimeInterval(t))
                t += 0.16
            }
        }
        XCTAssertEqual(raise.count, 3)

        // Chest fly (mapped to .other): wrists open wide horizontally and close together.
        var fly = CoachingRepCounter()
        t = 0.0
        for _ in 0..<3 {
            for spread in [0.06, 0.22, 0.44, 0.46, 0.24, 0.08] {
                let frame = CoachingPoseFrame(personCount: 1, joints: [
                    .leftShoulder: point(0.42, 0.70), .rightShoulder: point(0.58, 0.70),
                    .leftWrist: point(0.50 - spread, 0.68), .rightWrist: point(0.50 + spread, 0.68),
                    .leftHip: point(0.44, 0.45), .rightHip: point(0.56, 0.45)
                ])
                _ = fly.observe(movement: .other, frame: frame, now: start.addingTimeInterval(t))
                t += 0.16
            }
        }
        XCTAssertEqual(fly.count, 3)
    }

    func testStandingStillWithVisionJitterCountsZero() {
        let start = Date(timeIntervalSince1970: 9_500)
        for movement in [CoachingMovement.squat, .curl, .other] {
            var counter = CoachingRepCounter()
            for i in 0..<60 {
                let jx = (i % 3 == 0 ? 0.015 : (i % 3 == 1 ? -0.015 : 0.005))
                let jy = (i % 2 == 0 ? 0.012 : -0.012)
                let frame = CoachingPoseFrame(personCount: 1, joints: [
                    .leftShoulder: point(0.42 + jx, 0.74 + jy),
                    .rightShoulder: point(0.58 - jx, 0.74 - jy),
                    .leftElbow: point(0.40 + jx, 0.54 + jy),
                    .rightElbow: point(0.60 - jx, 0.54 - jy),
                    .leftWrist: point(0.40 + jx, 0.34 + jy),
                    .rightWrist: point(0.60 - jx, 0.34 - jy),
                    .leftHip: point(0.44 + jx, 0.52 + jy),
                    .rightHip: point(0.56 - jx, 0.52 - jy),
                    .leftKnee: point(0.44 + jx, 0.30 + jy),
                    .rightKnee: point(0.56 - jx, 0.30 - jy),
                    .leftAnkle: point(0.44 + jx, 0.10 + jy),
                    .rightAnkle: point(0.56 - jx, 0.10 - jy)
                ])
                _ = counter.observe(movement: movement, frame: frame, now: start.addingTimeInterval(Double(i) * 0.15))
            }
            XCTAssertEqual(counter.count, 0, "Jitter must not trigger false reps for \(movement)")
        }
    }


    // MARK: - Pull-up V2

    private func runPullUpV2(
        _ frames: [CoachingPoseFrame],
        dt: TimeInterval = 1.0 / 15.0,
        config: PullUpCountingConfig = PullUpCountingConfig(),
        cameraStable: ((TimeInterval) -> Bool?)? = nil
    ) -> (counter: PullUpRepCounterV2, events: [PullUpRepEvent], reasons: [PullUpRejectReason], states: [PullUpState], traces: [CoachingTraceRecord]) {
        var counter = PullUpRepCounterV2()
        counter.config = config
        var events: [PullUpRepEvent] = []
        var reasons: [PullUpRejectReason] = []
        var states: [PullUpState] = []
        var traces: [CoachingTraceRecord] = []
        for (index, frame) in frames.enumerated() {
            let time = Double(index) * dt
            let step = counter.observe(
                frame, at: time, frameSeq: index, framePTS: time,
                exerciseID: "pull_up", sessionID: "test-session", setID: "test-set",
                facing: .front, cameraStable: cameraStable?(time), up: nil)
            if let reason = step.rejectReason { reasons.append(reason) }
            if step.stateAfter != states.last { states.append(step.stateAfter) }
            if let event = step.repEvent { events.append(event) }
            if let trace = step.trace { traces.append(trace) }
        }
        return (counter, events, reasons, states, traces)
    }

    private func pullUpProfile(_ t: TimeInterval) -> Double {
        let ready = 0.6, up = 0.7, top = 0.2, down = 0.8
        if t < ready { return 0 }
        let u = t - ready
        if u < up { return pullUpSmooth(u / up) }
        if u < up + top { return 1 }
        if u < up + top + down { return 1 - pullUpSmooth((u - up - top) / down) }
        return 0
    }

    private func pullUpSmooth(_ x: Double) -> Double {
        let c = max(0, min(1, x))
        return c * c * (3 - 2 * c)
    }

    private func pullUpContinuousProfile(_ t: TimeInterval, count: Int) -> Double {
        let ready = 0.7
        if t < ready { return 0 }
        let up = 0.65, top = 0.15, down = 0.75, bottom = 0.4
        let cycle = up + top + down + bottom
        let u = t - ready
        if u >= Double(count) * cycle { return 0 }
        let c = u.truncatingRemainder(dividingBy: cycle)
        if c < up { return pullUpSmooth(c / up) }
        if c < up + top { return 1 }
        if c < up + top + down { return 1 - pullUpSmooth((c - up - top) / down) }
        return 0
    }

    func testPullUpV2CountsOneCompleteCycleOnlyAfterBottomReturn() {
        let rig = PullUpTestRig()
        let frames = rig.frames(duration: 3.0) { pullUpProfile($0) }
        let result = runPullUpV2(frames)
        XCTAssertEqual(result.counter.count, 1)
        XCTAssertEqual(result.events.count, 1)
        XCTAssertEqual(result.states, [.seek, .ready, .up, .top, .down, .ready])
        XCTAssertFalse(result.events[0].repID.isEmpty)
        XCTAssertFalse(result.events[0].attemptID.isEmpty)
        XCTAssertGreaterThanOrEqual(result.events[0].commitTime, 1.9)
        XCTAssertLessThanOrEqual(result.events[0].commitTime, 2.5)
        XCTAssertEqual(result.events[0].sessionID, "test-session")
        XCTAssertEqual(result.events[0].setID, "test-set")
        XCTAssertEqual(result.events[0].count, 1)
        let repTrace = result.traces.first { $0.repID != nil }
        XCTAssertNotNil(repTrace)
        XCTAssertEqual(repTrace?.profile, PullUpCountingConfig.version)
        XCTAssertEqual(repTrace?.exerciseID, "pull_up")
        XCTAssertEqual(repTrace?.setID, "test-set")
        XCTAssertNotNil(repTrace?.features?["a"])
        XCTAssertNotNil(repTrace?.countCommitTime)
        XCTAssertEqual(repTrace?.joints?.count, CoachingJoint.allCases.count)
    }

    func testPullUpV2RejectsStationaryNoiseWristJumpsShrugsAndNonReps() {
        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        // Stationary pose with small Vision jitter.
        let noiseFrames = (0..<Int(4.0 / dt)).map { i -> CoachingPoseFrame in
            let p = Double(i)
            return rig.frame(
                p: 0,
                jitterL: CGPoint(x: 1.5 * sin(p * 1.7), y: 1.2 * cos(p * 2.3)),
                jitterR: CGPoint(x: -1.2 * sin(p * 1.3), y: 1.0 * cos(p * 2.1)))
        }
        XCTAssertEqual(runPullUpV2(noiseFrames).counter.count, 0)

        // Sudden wrist spike with no body movement.
        let wristJumpFrames = (0..<Int(3.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            let jump = (t > 1.0 && t < 1.13) ? CGPoint(x: CGFloat(0.5 * rig.torso), y: 0) : CGPoint(x: 0, y: 0)
            return rig.frame(p: 0, wristOffsetL: jump, wristOffsetR: jump)
        }
        XCTAssertEqual(runPullUpV2(wristJumpFrames).counter.count, 0)

        // Standing arm raise / arranging clothes: wrist moves, body stays.
        let armRaiseFrames = (0..<Int(4.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            let up = pullUpSmooth(t / 0.8) - pullUpSmooth((t - 1.6) / 0.8)
            let off = CGPoint(x: 0, y: CGFloat((up - 1.0) * 300.0))
            return rig.frame(p: 0, wristOffsetL: off, wristOffsetR: off)
        }
        XCTAssertEqual(runPullUpV2(armRaiseFrames).counter.count, 0)

        // Scapular shrug: shoulders rise 0.06 L, hips and hands stay.
        let shrugFrames = (0..<Int(3.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            let rise = (pullUpSmooth((t - 0.7) / 0.6) - pullUpSmooth((t - 1.6) / 0.6)) * 0.06 * rig.torso
            return rig.frame(p: 0, shoulderExtraL: CGPoint(x: 0, y: CGFloat(rise)), shoulderExtraR: CGPoint(x: 0, y: CGFloat(rise)))
        }
        XCTAssertEqual(runPullUpV2(shrugFrames).counter.count, 0)

        // Hanging knee raise / leg swing: hips rise, shoulder and hand stay.
        let legRaiseFrames = (0..<Int(4.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            let h = pullUpSmooth((t - 0.7) / 0.8) * (t < 2.0 ? 1 : 0)
            return rig.frame(p: 0, hipExtraL: CGPoint(x: 0, y: CGFloat(h * 0.30 * rig.torso)),
                             hipExtraR: CGPoint(x: 0, y: CGFloat(h * 0.30 * rig.torso)))
        }
        XCTAssertEqual(runPullUpV2(legRaiseFrames).counter.count, 0)

        // Pull-down on the floor: hands move toward the body while the torso does not rise.
        let pullDownFrames = (0..<Int(4.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            let down = pullUpSmooth((t - 0.6) / 0.7) - pullUpSmooth((t - 1.8) / 0.7)
            let off = CGPoint(x: 0, y: CGFloat(-down * 0.5 * rig.torso))
            return rig.frame(p: 0, wristOffsetL: off, wristOffsetR: off)
        }
        XCTAssertEqual(runPullUpV2(pullDownFrames).counter.count, 0)

        // Half rep: only 65% of the range.
        let halfFrames = (0..<Int(4.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var p = 0.0
            if t >= 0.6 { p = 0.65 * pullUpSmooth((t - 0.6) / 0.7) }
            if t >= 1.5 { p = 0.65 * (1 - pullUpSmooth((t - 1.5) / 0.8)) }
            return rig.frame(p: p)
        }
        let half = runPullUpV2(halfFrames)
        XCTAssertEqual(half.counter.count, 0)
        XCTAssertTrue(half.reasons.contains(.topNotReached))

        // Jumping to grab the bar is not a rep; the later full rep counts once.
        let jumpGrabFrames = (0..<Int(4.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var p = 0.65 * (1 - pullUpSmooth(t / 0.35))
            if t > 1.0 { p = pullUpProfile(t - 1.0) }
            return rig.frame(p: p)
        }
        XCTAssertEqual(runPullUpV2(jumpGrabFrames).counter.count, 1)
    }

    func testPullUpV2TopHoldBounceFastSlowAndMultipleSwingsCountOnceEach() {
        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        // Hold at the top for 3 s.
        let holdFrames = (0..<Int(6.5 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var p = 0.0
            if t >= 0.6 { p = pullUpSmooth((t - 0.6) / 0.7) }
            if t >= 1.3 { p = 1.0 }
            if t >= 4.3 { p = 1 - pullUpSmooth((t - 4.3) / 0.8) }
            return rig.frame(p: p)
        }
        XCTAssertEqual(runPullUpV2(holdFrames).counter.count, 1)

        // Bottom bounce after a rep must not reuse the same top.
        let bounceFrames = (0..<Int(5.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var p = pullUpProfile(t)
            if t > 2.5 { p = max(p, max(0, sin((t - 2.5) * 6.0)) * 0.25) }
            return rig.frame(p: p)
        }
        XCTAssertEqual(runPullUpV2(bounceFrames).counter.count, 1)

        // Fast then slow rep under one set.
        let mixedFrames = (0..<Int(9.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var p = 0.0
            if t >= 0.6 && t < 2.5 {
                let u = t - 0.6
                if u < 0.7 { p = pullUpSmooth(u / 0.7) }
                else if u < 0.9 { p = 1 }
                else if u < 1.7 { p = 1 - pullUpSmooth((u - 0.9) / 0.8) }
            } else if t >= 3.5 && t < 8.0 {
                let u = t - 3.5
                if u < 1.0 { p = pullUpSmooth(u / 1.0) }
                else if u < 1.3 { p = 1 }
                else if u < 3.7 { p = 1 - pullUpSmooth((u - 1.3) / 2.4) }
            }
            return rig.frame(p: p)
        }
        let mixed = runPullUpV2(mixedFrames)
        XCTAssertEqual(mixed.counter.count, 2)
        XCTAssertEqual(mixed.events.count, 2)

        // Five continuous reps with unique keys.
        let fiveFrames = (0..<Int(12.0 / dt)).map { i in rig.frame(p: pullUpContinuousProfile(Double(i) * dt, count: 5)) }
        let five = runPullUpV2(fiveFrames)
        XCTAssertEqual(five.counter.count, 5)
        XCTAssertEqual(Set(five.events.map(\.repID)).count, 5)
        XCTAssertEqual(Set(five.events.map(\.attemptID)).count, 5)
        XCTAssertEqual(five.events.map(\.count), [1, 2, 3, 4, 5])
        XCTAssertEqual(five.events.map(\.commitTime), five.events.map(\.commitTime).sorted())

        // A mid-descent re-pull to the top reuses the attempt and still commits once.
        let reTopFrames = (0..<Int(5.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var p = 0.0
            if t < 0.6 { p = 0 }
            else if t < 1.3 { p = pullUpSmooth((t - 0.6) / 0.7) }
            else if t < 1.5 { p = 1 }
            else if t < 2.0 { p = 1 - 0.5 * pullUpSmooth((t - 1.5) / 0.5) }
            else if t < 2.4 { p = 0.5 + 0.5 * pullUpSmooth((t - 2.0) / 0.4) }
            else if t < 2.6 { p = 1 }
            else if t < 3.5 { p = 1 - pullUpSmooth((t - 2.6) / 0.9) }
            else if t < 4.1 { p = 0.5 * pullUpSmooth((t - 3.5) / 0.6) }
            else if t < 4.7 { p = 0.5 * (1 - pullUpSmooth((t - 4.1) / 0.6)) }
            return rig.frame(p: p)
        }
        let reTop = runPullUpV2(reTopFrames)
        XCTAssertEqual(reTop.counter.count, 1)
        XCTAssertEqual(reTop.events.count, 1)
    }

    func testPullUpV2OcclusionGapDuplicatesCameraLowRateAndTimeout() {
        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        func occluded(_ start: Double, _ length: Double) -> [CoachingPoseFrame] {
            (0..<Int(3.2 / dt)).map { i -> CoachingPoseFrame in
                let t = Double(i) * dt
                let hidden = t >= start && t < start + length
                return rig.frame(
                    p: pullUpProfile(t),
                    missing: hidden ? Set([.leftWrist, .rightWrist, .leftElbow, .rightElbow]) : [])
            }
        }
        XCTAssertEqual(runPullUpV2(occluded(1.65, 0.10)).counter.count, 1)
        let long = runPullUpV2(occluded(1.65, 0.25))
        XCTAssertEqual(long.counter.count, 0)
        XCTAssertTrue(long.reasons.contains(.requiredJointMissing))

        // Dropped frames: a gap over 250 ms discards the half rep.
        var gapCounter = PullUpRepCounterV2()
        let frames = rig.frames(duration: 3.0) { pullUpProfile($0) }
        var gapEvents: [PullUpRepEvent] = []
        for (i, frame) in frames.enumerated() {
            let t = Double(i) * dt
            if t > 1.15 && t < 1.55 { continue }
            let step = gapCounter.observe(frame, at: t, frameSeq: i, exerciseID: "pull_up", sessionID: "s", setID: "set")
            if let event = step.repEvent { gapEvents.append(event) }
        }
        XCTAssertEqual(gapCounter.count, 0)
        XCTAssertTrue(gapEvents.isEmpty)

        // Duplicate timestamps are ignored; repeated identical poses at advancing times do not add reps.
        var duplicateCounter = PullUpRepCounterV2()
        for (i, frame) in frames.enumerated() {
            let t = Double(i) * dt
            let step = duplicateCounter.observe(frame, at: t, frameSeq: i, exerciseID: "pull_up", sessionID: "s", setID: "set")
            let duplicate = duplicateCounter.observe(frame, at: t, frameSeq: i, exerciseID: "pull_up", sessionID: "s", setID: "set")
            XCTAssertEqual(duplicate.rejectReason, .duplicateFrame)
        }
        XCTAssertEqual(duplicateCounter.count, 1)

        // Camera move and two people immediately discard the candidate.
        let moved = runPullUpV2(frames) { time in time > 1.2 && time < 1.5 ? false : nil }
        XCTAssertEqual(moved.counter.count, 0)
        XCTAssertTrue(moved.reasons.contains(.cameraMoved))
        let twoPeople = rig.frames(duration: 2.0) { pullUpProfile($0) }.map {
            CoachingPoseFrame(personCount: 2, joints: $0.joints, imageSize: $0.imageSize)
        }
        let two = runPullUpV2(twoPeople)
        XCTAssertEqual(two.counter.count, 0)
        XCTAssertTrue(two.reasons.contains(.multiplePeople))

        // Below 12 Hz effective sampling is rejected and does not count.
        let lowDt = 0.1
        let lowFrames = (0..<Int(3.0 / lowDt)).map { i in rig.frame(p: pullUpProfile(Double(i) * lowDt)) }
        let low = runPullUpV2(lowFrames, dt: lowDt)
        XCTAssertEqual(low.counter.count, 0)
        XCTAssertTrue(low.reasons.contains(.lowSampleRate))

        // Stuck mid-range times out at 12 s with no count.
        let stuckFrames = (0..<Int(14.0 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var p = 0.0
            if t >= 0.6 { p = pullUpSmooth((t - 0.6) / 0.7) }
            if t >= 1.3 { p = 0.55 }
            return rig.frame(p: p)
        }
        let stuck = runPullUpV2(stuckFrames)
        XCTAssertEqual(stuck.counter.count, 0)
        XCTAssertTrue(stuck.reasons.contains(.timeout))
    }

    func testPullUpV2LocksSideRejectsPersonSwitchAndBilateralConflict() {
        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        let sideFrames = (0..<Int(3.2 / dt)).map { i in rig.frame(p: pullUpProfile(Double(i) * dt), leftOnly: true) }
        XCTAssertEqual(runPullUpV2(sideFrames).counter.count, 1)

        // Losing the locked side mid-rep cancels the half rep instead of swapping to the other arm.
        let exchangeFrames = (0..<Int(3.2 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var frame = rig.frame(p: pullUpProfile(t))
            if t > 1.1 && t < 1.8 {
                for joint in [CoachingJoint.leftWrist, .leftElbow, .leftShoulder, .leftHip] {
                    if let p = frame.joints[joint] {
                        frame.joints[joint] = CoachingJointPoint(x: p.x, y: p.y, confidence: 0.1)
                    }
                }
                frame = CoachingPoseFrame(personCount: 1, joints: frame.joints, imageSize: frame.imageSize)
            }
            return frame
        }
        let exchange = runPullUpV2(exchangeFrames)
        XCTAssertEqual(exchange.counter.count, 0)
        XCTAssertTrue(exchange.reasons.contains(.requiredJointMissing))

        // Whole person shifts horizontally mid-rep.
        let personShiftFrames = (0..<Int(3.2 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            let frame = rig.frame(p: pullUpProfile(t))
            guard t > 1.1 && t < 1.8 else { return frame }
            var shifted: [CoachingJoint: CoachingJointPoint] = [:]
            for (joint, point) in frame.joints {
                shifted[joint] = CoachingJointPoint(x: point.x - 0.5, y: point.y, confidence: point.confidence)
            }
            return CoachingPoseFrame(personCount: 1, joints: shifted, imageSize: frame.imageSize)
        }
        XCTAssertEqual(runPullUpV2(personShiftFrames).counter.count, 0)

        // Both sides look high quality but only one side rises.
        let conflictFrames = (0..<Int(3.2 / dt)).map { i -> CoachingPoseFrame in
            let t = Double(i) * dt
            var frame = rig.frame(p: 0)
            let moving = rig.frame(p: pullUpProfile(t))
            for joint in [CoachingJoint.leftWrist, .leftElbow, .leftShoulder, .leftHip, .leftKnee, .leftAnkle] {
                if let point = moving.joints[joint] { frame.joints[joint] = point }
            }
            return CoachingPoseFrame(personCount: 1, joints: frame.joints, imageSize: frame.imageSize)
        }
        let conflict = runPullUpV2(conflictFrames)
        XCTAssertEqual(conflict.counter.count, 0)
        XCTAssertTrue(conflict.reasons.contains(.inconsistentSides))

        // Releasing the bar at the top without returning does not count.
        var lostCounter = PullUpRepCounterV2()
        var lostReasons = Set<PullUpRejectReason>()
        for i in 0..<Int(3.0 / dt) {
            let t = Double(i) * dt
            let frame = t > 1.5
                ? CoachingPoseFrame(personCount: 0, joints: [:], imageSize: rig.imageSize)
                : rig.frame(p: pullUpProfile(t))
            let step = lostCounter.observe(frame, at: t, frameSeq: i, exerciseID: "pull_up", sessionID: "s", setID: "set")
            if let reason = step.rejectReason { lostReasons.insert(reason) }
        }
        XCTAssertEqual(lostCounter.count, 0)
        XCTAssertTrue(lostReasons.contains(.personLost))
    }

    func testPullUpV2TransformsFrameRatesExtremeCropAndRotatedTorso() {
        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        let baseFrames = rig.frames(duration: 3.0) { pullUpProfile($0) }
        let base = runPullUpV2(baseFrames)
        XCTAssertEqual(base.counter.count, 1)
        let baseTime = base.events[0].commitTime

        func transformed(_ frame: CoachingPoseFrame, scale: Double, tx: Double, ty: Double, mirror: Bool) -> CoachingPoseFrame {
            var joints: [CoachingJoint: CoachingJointPoint] = [:]
            let w = frame.imageSize?.width ?? 1280
            let h = frame.imageSize?.height ?? 720
            for (joint, p) in frame.joints {
                var x = p.x * w, y = p.y * h
                if mirror { x = w - x }
                x = x * scale + tx
                y = y * scale + ty
                joints[joint] = CoachingJointPoint(x: x / w, y: y / h, confidence: p.confidence)
            }
            return CoachingPoseFrame(personCount: 1, joints: joints, imageSize: frame.imageSize)
        }
        for (name, scale, tx, ty, mirror) in [
            ("translate", 1.0, 40.0, 20.0, false),
            ("scale", 0.8, 100.0, 50.0, false),
            ("mirror", 1.0, 0.0, 0.0, true)
        ] {
            let frames = baseFrames.map { transformed($0, scale: scale, tx: tx, ty: ty, mirror: mirror) }
            let result = runPullUpV2(frames)
            XCTAssertEqual(result.counter.count, 1, name)
            XCTAssertEqual(result.events.first?.commitTime ?? -1, baseTime, accuracy: 0.08, name)
        }
        for fps in [20.0, 30.0] {
            let step = 1.0 / fps
            let frames = (0..<Int(3.2 / step)).map { i in rig.frame(p: pullUpProfile(Double(i) * step)) }
            let result = runPullUpV2(frames, dt: step)
            XCTAssertEqual(result.counter.count, 1, "fps \(fps)")
            XCTAssertEqual(result.events.first?.commitTime ?? -1, baseTime, accuracy: 0.12, "fps \(fps)")
        }

        // Extreme crop: wrists pushed outside the usable frame margin.
        let cropFrames = baseFrames.map { frame -> CoachingPoseFrame in
            var joints: [CoachingJoint: CoachingJointPoint] = [:]
            for (joint, p) in frame.joints {
                joints[joint] = CoachingJointPoint(x: p.x, y: min(1.02, p.y + 0.5), confidence: p.confidence)
            }
            return CoachingPoseFrame(personCount: 1, joints: joints, imageSize: frame.imageSize)
        }
        XCTAssertEqual(runPullUpV2(cropFrames).counter.count, 0)

        // Torso lies horizontally in the image: vertical projection is too short.
        let rotated = (0..<Int(2.0 / dt)).map { _ in
            CoachingPoseFrame(personCount: 1, joints: [
                .leftWrist: CoachingJointPoint(x: 0.5, y: 0.8, confidence: 0.9),
                .leftElbow: CoachingJointPoint(x: 0.45, y: 0.65, confidence: 0.9),
                .leftShoulder: CoachingJointPoint(x: 0.35, y: 0.5, confidence: 0.9),
                .leftHip: CoachingJointPoint(x: 0.75, y: 0.5, confidence: 0.9),
                .rightWrist: CoachingJointPoint(x: 0.6, y: 0.8, confidence: 0.9),
                .rightElbow: CoachingJointPoint(x: 0.55, y: 0.65, confidence: 0.9),
                .rightShoulder: CoachingJointPoint(x: 0.4, y: 0.5, confidence: 0.9),
                .rightHip: CoachingJointPoint(x: 0.8, y: 0.5, confidence: 0.9)
            ], imageSize: CoachingImageSize(width: 1280, height: 720))
        }
        let rotatedResult = runPullUpV2(rotated)
        XCTAssertEqual(rotatedResult.counter.count, 0)
        XCTAssertTrue(rotatedResult.reasons.contains(.gravityProjectionShort))
    }

    func testPullUpV2ElbowCoverageLossRejectsWithoutRelaxing() {
        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        let frames = (0..<Int(2.5 / dt)).map { i in
            rig.frame(p: pullUpProfile(Double(i) * dt), missing: Set([.leftElbow, .rightElbow]))
        }
        let result = runPullUpV2(frames)
        XCTAssertEqual(result.counter.count, 0)
        XCTAssertTrue(result.reasons.contains(.elbowInvisibleAtStart))
    }

    func testPullUpV2FallbackElbowAngleUsesUpperArmTorsoDelta() {
        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        let L = rig.torso
        let frames = (0..<Int(3.2 / dt)).map { index -> CoachingPoseFrame in
            let p = pullUpProfile(Double(index) * dt)
            let g = 0.56 * p
            let h = 0.47 * p
            let leftS = CGPoint(x: rig.leftS.x, y: rig.leftS.y + CGFloat(g * L))
            let leftH = CGPoint(x: rig.leftH.x, y: rig.leftH.y + CGFloat(h * L))
            let rightS = CGPoint(x: rig.rightS.x, y: rig.rightS.y + CGFloat(g * L))
            let rightH = CGPoint(x: rig.rightH.x, y: rig.rightH.y + CGFloat(h * L))
            // Projected upper arm stays 0.106-0.116 L: too short for an elbow angle, long enough for fallback.
            let angle = (Double.pi / 2) * p
            let leftE = CGPoint(x: leftS.x + CGFloat(17.5 * sin(angle)), y: leftS.y + CGFloat(17.5 * cos(angle)))
            let rightE = CGPoint(x: rightS.x - CGFloat(17.5 * sin(angle)), y: rightS.y + CGFloat(17.5 * cos(angle)))
            func normalized(_ point: CGPoint, _ confidence: Double) -> CoachingJointPoint {
                CoachingJointPoint(
                    x: Double(point.x) / 1280.0, y: Double(point.y) / 720.0, confidence: confidence)
            }
            return CoachingPoseFrame(personCount: 1, joints: [
                .leftWrist: normalized(rig.leftW, 0.9), .leftElbow: normalized(leftE, 0.9),
                .leftShoulder: normalized(leftS, 0.9), .leftHip: normalized(leftH, 0.85),
                .rightWrist: normalized(rig.rightW, 0.9), .rightElbow: normalized(rightE, 0.9),
                .rightShoulder: normalized(rightS, 0.9), .rightHip: normalized(rightH, 0.85)
            ], imageSize: rig.imageSize)
        }
        let result = runPullUpV2(frames)
        XCTAssertEqual(result.counter.count, 1)
        XCTAssertEqual(result.events.count, 1)
    }

    func testPullUpV2RoutingSwitchAndLegacyRegression() {
        XCTAssertEqual(CoachingExerciseRoute.resolve(exerciseID: "pull_up", movement: .other, v2Enabled: false).label, "legacy")
        XCTAssertEqual(CoachingExerciseRoute.resolve(exerciseID: "pull_up", movement: .other, v2Enabled: true).label, "pullup-v2")
        XCTAssertEqual(CoachingExerciseRoute.resolve(exerciseID: "pull_up_kipping", movement: .other, v2Enabled: true).label, "unsupported-pullup-variant")
        XCTAssertEqual(CoachingExerciseRoute.resolve(exerciseID: "plank", movement: .other, v2Enabled: true).label, "legacy-unknown-id")
        XCTAssertEqual(CoachingExerciseDefinitionCatalog.pullUpNormal.allowedViews.contains("side"), true)
        XCTAssertFalse(CoachingExerciseDefinitionCatalog.pullUpNormal.counterexamples.isEmpty)

        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        let frames = rig.frames(duration: 3.0) { pullUpProfile($0) }
        var oldCounter = CoachingRepCounter()
        var routedCounter = CoachingRepCounter()
        for (i, frame) in frames.enumerated() {
            let t = Double(i) * dt
            let now = Date(timeIntervalSinceReferenceDate: t)
            let oldObservation = oldCounter.observe(movement: .other, frame: frame, now: now)
            let routedObservation = routedCounter.observe(
                exerciseID: "pull_up", movement: .other, frame: frame, now: now,
                monotonicTime: t, frameSeq: i, facing: .front, v2Enabled: false,
                sessionID: "s", setID: "set")
            XCTAssertEqual(oldObservation, routedObservation, "Switch off must keep the legacy path")
        }
        XCTAssertEqual(routedCounter.count, oldCounter.count)

        var v2Counter = CoachingRepCounter()
        for (i, frame) in frames.enumerated() {
            let t = Double(i) * dt
            _ = v2Counter.observe(
                exerciseID: "pull_up", movement: .other, frame: frame,
                now: Date(timeIntervalSinceReferenceDate: t), monotonicTime: t,
                frameSeq: i, facing: .front, v2Enabled: true, sessionID: "s", setID: "set")
        }
        XCTAssertEqual(v2Counter.count, 1)

        var unsupported = CoachingRepCounter()
        let unsupportedObservation = unsupported.observe(
            exerciseID: "pull_up_kipping", movement: .other, frame: frames[0],
            now: Date(timeIntervalSinceReferenceDate: 0), monotonicTime: 0,
            frameSeq: 0, facing: .front, v2Enabled: true, sessionID: "s", setID: "set")
        XCTAssertEqual(unsupportedObservation.count, 0)
        XCTAssertEqual(unsupported.lastPullUpStep?.rejectReason, .unsupportedVariant)
    }

    func testPullUpV2PausePreservesConfirmedCountAndClearsHalfRep() {
        let rig = PullUpTestRig()
        let dt = 1.0 / 15.0
        let one = rig.frames(duration: 3.0) { pullUpProfile($0) }
        var counter = CoachingRepCounter()
        for (i, frame) in one.enumerated() {
            let t = Double(i) * dt
            _ = counter.observe(
                exerciseID: "pull_up", movement: .other, frame: frame,
                now: Date(timeIntervalSinceReferenceDate: t), monotonicTime: t,
                frameSeq: i, facing: .front, v2Enabled: true, sessionID: "s", setID: "set")
        }
        XCTAssertEqual(counter.count, 1)
        // Start a second rep, then pause before it returns.
        let half = rig.frames(duration: 1.4) { t in
            t < 0.6 ? 0 : pullUpSmooth((t - 0.6) / 0.7)
        }
        for (i, frame) in half.enumerated() {
            let t = 3.0 + Double(i) * dt
            _ = counter.observe(
                exerciseID: "pull_up", movement: .other, frame: frame,
                now: Date(timeIntervalSinceReferenceDate: t), monotonicTime: t,
                frameSeq: 100 + i, facing: .front, v2Enabled: true, sessionID: "s", setID: "set")
        }
        counter.cancelPendingRepPreservingCount()
        XCTAssertEqual(counter.count, 1)
        XCTAssertNil(counter.lastPullUpStep)
        // After resuming from a fresh hang, the next full rep still commits.
        let fresh = rig.frames(duration: 3.0) { pullUpProfile($0) }
        for (i, frame) in fresh.enumerated() {
            let t = 5.0 + Double(i) * dt
            _ = counter.observe(
                exerciseID: "pull_up", movement: .other, frame: frame,
                now: Date(timeIntervalSinceReferenceDate: t), monotonicTime: t,
                frameSeq: 200 + i, facing: .front, v2Enabled: true, sessionID: "s", setID: "set")
        }
        XCTAssertEqual(counter.count, 2)
    }

    func testPullUpV2SpeechGateLedgerAndStaleNumberFiltering() {
        var gate = CoachingNumberSpeechGate()
        _ = gate.offer(sessionID: "s", setID: "set-1", attemptID: "a1", repID: "r1", count: 1, phrase: "one", now: 0)
        let duplicate = gate.offer(sessionID: "s", setID: "set-1", attemptID: "a1", repID: "r1", count: 1, phrase: "one", now: 0.1)
        XCTAssertTrue(duplicate.contains { $0.cancelledReason == .duplicateRep })
        let ready = gate.takeReady(now: 0.2)
        XCTAssertEqual(ready.item?.startedAt, 0.2)
        // New rep supersedes the active one.
        _ = gate.offer(sessionID: "s", setID: "set-1", attemptID: "a2", repID: "r2", count: 2, phrase: "two", now: 0.4)
        let next = gate.takeReady(now: 0.5)
        XCTAssertEqual(next.item?.attemptID, "a2")
        XCTAssertTrue(next.events.contains { $0.attemptID == "a1" && $0.cancelledReason == .superseded })
        // Switching sets drops a queued old number.
        _ = gate.offer(sessionID: "s", setID: "set-1", attemptID: "a3", repID: "r3", count: 3, phrase: "three", now: 0.7)
        let stale = gate.setActiveSet(sessionID: "s", setID: "set-2")
        XCTAssertTrue(stale.contains { $0.cancelledReason == .staleSet })
        // Expired and muted queued numbers are reported, not spoken.
        _ = gate.offer(sessionID: "s", setID: "set-2", attemptID: "a4", repID: "r4", count: 1, phrase: "one", now: 1.0)
        let expired = gate.takeReady(now: 3.0)
        XCTAssertNil(expired.item)
        XCTAssertTrue(expired.events.contains { $0.cancelledReason == .expired })
        _ = gate.offer(sessionID: "s", setID: "set-2", attemptID: "a5", repID: "r5", count: 2, phrase: "two", now: 4.0)
        let muted = gate.consumeWithoutSpeech(reason: .muted)
        XCTAssertTrue(muted.contains { $0.cancelledReason == .muted })
        let reset = gate.reset()
        XCTAssertTrue(reset.isEmpty)

        var ledger = CoachingRepCommitLedger()
        let event = PullUpRepEvent(
            sessionID: "s", setID: "set-1", attemptID: "a1", repID: "r1", count: 1,
            upTime: 1, topTime: 1.5, commitTime: 2, side: "left")
        XCTAssertTrue(ledger.commit(event))
        XCTAssertFalse(ledger.commit(event))
        XCTAssertTrue(ledger.contains(event))
        ledger.reset()
        XCTAssertFalse(ledger.contains(event))
    }

    func testAssistEntryLabelPolicyExpandsBrieflyForNewUsersAndCollapsesAfter3_5Seconds() {
        XCTAssertEqual(CameraAssistEntryLabelPolicy.usedSessionsDefaultsKey, "maso.cameraAssistUsedSessions")
        XCTAssertEqual(CameraAssistEntryLabelPolicy.introSessionLimit, 3)
        XCTAssertEqual(CameraAssistEntryLabelPolicy.introDisplayDuration, 3.5, accuracy: 0.001)
        XCTAssertEqual(CameraSessionLayout.assistEntryButtonSide, 48)

        var policy = CameraAssistEntryLabelPolicy(usedSessionsCount: 0)
        XCTAssertEqual(policy.syncSession(id: "plan-a|1000", cameraStageOn: false), .expandedLabel)
        XCTAssertTrue(policy.isExpanded)
        XCTAssertEqual(policy.autoCollapseDelay ?? -1, 3.5, accuracy: 0.001)

        // Same-session resyncs (e.g., player view reload) do not disturb state while active.
        XCTAssertEqual(policy.syncSession(id: "plan-a|1000", cameraStageOn: false), .expandedLabel)

        // After 3.5s timer fires, collapses to icon-only and stays collapsed for the rest of the session.
        policy.handleAutoCollapseTimerFired()
        XCTAssertEqual(policy.presentation, .iconOnly)
        XCTAssertFalse(policy.isExpanded)
        XCTAssertNil(policy.autoCollapseDelay)
        XCTAssertEqual(policy.syncSession(id: "plan-a|1000", cameraStageOn: false), .iconOnly)
    }

    func testAssistEntryLabelPolicyStaysIconOnlyAfterCameraReturnAndInSessionActions() {
        let suiteName = "CameraAssistEntryLabelPolicyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var policy = CameraAssistEntryLabelPolicy(usedSessionsCount: 0)
        XCTAssertEqual(policy.syncSession(id: "session-1", cameraStageOn: false), .expandedLabel)

        // Entering camera assist records usage once and collapses immediately.
        XCTAssertTrue(policy.recordCameraAssistEntered(defaults: defaults))
        XCTAssertEqual(policy.usedSessionsCount, 1)
        XCTAssertEqual(defaults.integer(forKey: CameraAssistEntryLabelPolicy.usedSessionsDefaultsKey), 1)
        XCTAssertEqual(policy.presentation, .iconOnly)

        // Exiting camera back to camera-off training screen keeps icon-only.
        policy.handleCameraExited()
        XCTAssertEqual(policy.presentation, .iconOnly)
        XCTAssertEqual(policy.syncSession(id: "session-1", cameraStageOn: false), .iconOnly)

        // Re-entering camera assist in the SAME workout must NOT double-count usage.
        XCTAssertFalse(policy.recordCameraAssistEntered(defaults: defaults))
        XCTAssertEqual(policy.usedSessionsCount, 1)
        XCTAssertEqual(defaults.integer(forKey: CameraAssistEntryLabelPolicy.usedSessionsDefaultsKey), 1)

        // Switching exercises, completing sets, or toggling Playlist in a fresh session collapses and never re-expands.
        XCTAssertEqual(policy.syncSession(id: "session-2", cameraStageOn: false), .expandedLabel)
        policy.collapseForUserAction()
        XCTAssertEqual(policy.presentation, .iconOnly)
        XCTAssertEqual(policy.syncSession(id: "session-2", cameraStageOn: false), .iconOnly)
    }

    func testAssistEntryLabelPolicyStartsIconOnlyAfterThreeSessionsAndSupportsDebugOverrides() {
        let suiteName = "CameraAssistEntryLabelPolicyTests.Experienced.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var policy = CameraAssistEntryLabelPolicy(usedSessionsCount: 0)
        for index in 1...3 {
            let id = "workout-\(index)"
            XCTAssertEqual(policy.syncSession(id: id, cameraStageOn: false), .expandedLabel, "Session \(index) (<3 prior uses) should expand")
            XCTAssertTrue(policy.recordCameraAssistEntered(defaults: defaults))
            XCTAssertEqual(policy.usedSessionsCount, index)
        }

        // Reloading from UserDefaults after 3 workouts starts directly in icon-only mode.
        let persisted = CameraAssistEntryLabelPolicy.loadUsedSessionsCount(from: defaults, environment: [:])
        XCTAssertEqual(persisted, 3)
        var experienced = CameraAssistEntryLabelPolicy(usedSessionsCount: persisted)
        XCTAssertEqual(experienced.syncSession(id: "workout-4", cameraStageOn: false), .iconOnly)
        XCTAssertFalse(experienced.isExpanded)
        XCTAssertNil(experienced.autoCollapseDelay)

        // Debug overrides (DEBUG builds) allow deterministic capture of expanded/collapsed/custom durations.
        var forcedExpanded = CameraAssistEntryLabelPolicy(usedSessionsCount: 10, debugOverride: .forceExpanded)
        XCTAssertEqual(forcedExpanded.syncSession(id: "debug-1", cameraStageOn: false), .expandedLabel)
        XCTAssertNil(forcedExpanded.autoCollapseDelay)
        forcedExpanded.handleAutoCollapseTimerFired()
        XCTAssertEqual(forcedExpanded.presentation, .expandedLabel)

        var forcedCollapsed = CameraAssistEntryLabelPolicy(usedSessionsCount: 0, debugOverride: .forceCollapsed)
        XCTAssertEqual(forcedCollapsed.syncSession(id: "debug-2", cameraStageOn: false), .iconOnly)
        XCTAssertNil(forcedCollapsed.autoCollapseDelay)

        var customDuration = CameraAssistEntryLabelPolicy(usedSessionsCount: 0, debugOverride: .customDuration(1.2))
        XCTAssertEqual(customDuration.syncSession(id: "debug-3", cameraStageOn: false), .expandedLabel)
        XCTAssertEqual(customDuration.autoCollapseDelay ?? -1, 1.2, accuracy: 0.001)

        #if DEBUG
        XCTAssertEqual(
            CameraAssistEntryLabelPolicy.currentDebugOverride(environment: ["MASO_ASSIST_ENTRY_LABEL_MODE": "expanded"]),
            .forceExpanded
        )
        XCTAssertEqual(
            CameraAssistEntryLabelPolicy.currentDebugOverride(environment: ["MASO_ASSIST_ENTRY_LABEL_MODE": "collapsed"]),
            .forceCollapsed
        )
        XCTAssertEqual(
            CameraAssistEntryLabelPolicy.currentDebugOverride(environment: ["MASO_ASSIST_ENTRY_LABEL_DURATION": "1.5"]),
            .customDuration(1.5)
        )
        XCTAssertEqual(
            CameraAssistEntryLabelPolicy.loadUsedSessionsCount(from: defaults, environment: ["MASO_ASSIST_ENTRY_USED_SESSIONS": "0"]),
            0
        )
        #endif
    }

    private func captureSample(
        time: Double,
        personCount: Int = 1,
        signal: CoachingRestSignal,
        reps: Int,
        movement: CoachingMovement,
        motion: Double = 0.05
    ) -> CoachingCaptureSample {
        CoachingCaptureSample(
            time: time, personCount: personCount, signal: signal, repCount: reps, motion: motion, movement: movement)
    }
}


private struct PullUpTestRig {
    var imageSize: CoachingImageSize { CoachingImageSize(width: width, height: height) }
    func frames(duration: Double, dt: Double = 1.0 / 15.0, _ p: (Double) -> Double) -> [CoachingPoseFrame] {
        (0..<Int(duration / dt)).map { frame(p: p(Double($0) * dt)) }
    }
    let width: Double = 1280.0
    let height: Double = 720.0
    let leftW: CGPoint = CGPoint(x: 500, y: 620)
    let rightW: CGPoint = CGPoint(x: 760, y: 620)
    let leftS: CGPoint = CGPoint(x: 520, y: 400)
    let rightS: CGPoint = CGPoint(x: 780, y: 400)
    let leftH: CGPoint = CGPoint(x: 500, y: 250)
    let rightH: CGPoint = CGPoint(x: 760, y: 250)
    let arm: Double = 112.0
    var torso: Double {
        let dx = 520.0 - 500.0, dy = 400.0 - 250.0
        return (dx*dx + dy*dy).squareRoot()
    }
    func sub(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x-b.x, y: a.y-b.y) }
    func dist(_ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(a.x-b.x), dy = Double(a.y-b.y); return (dx*dx+dy*dy).squareRoot()
    }
    func elbow(shoulder: CGPoint, wrist: CGPoint, left: Bool) -> CGPoint {
        let d = dist(shoulder, wrist)
        let half = d / 2
        let h = (max(0, arm*arm - half*half)).squareRoot()
        let mid = CGPoint(x: (shoulder.x+wrist.x)/2, y: (shoulder.y+wrist.y)/2)
        let vx = Double(wrist.x - shoulder.x) / max(d, 1)
        let vy = Double(wrist.y - shoulder.y) / max(d, 1)
        // perpendicular chooses outward side
        let px = -vy, py = vx
        let sign = left ? 1.0 : -1.0
        return CGPoint(x: mid.x + CGFloat(sign * px * h), y: mid.y + CGFloat(sign * py * h))
    }
    func frame(p: Double,
               wristOffsetL: CGPoint = CGPoint(x: 0, y: 0), wristOffsetR: CGPoint = CGPoint(x: 0, y: 0),
               shoulderExtraL: CGPoint = CGPoint(x: 0, y: 0), shoulderExtraR: CGPoint = CGPoint(x: 0, y: 0),
               hipExtraL: CGPoint = CGPoint(x: 0, y: 0), hipExtraR: CGPoint = CGPoint(x: 0, y: 0),
               jitterL: CGPoint = CGPoint(x: 0, y: 0), jitterR: CGPoint = CGPoint(x: 0, y: 0),
               leftOnly: Bool = false, personCount: Int = 1, missing: Set<CoachingJoint> = [],
               imageSize: CoachingImageSize? = nil) -> CoachingPoseFrame {
        let L = torso
        let g = 0.56 * p
        let h = 0.47 * p
        let wl = CGPoint(x: leftW.x + wristOffsetL.x, y: leftW.y + wristOffsetL.y)
        let wr = CGPoint(x: rightW.x + wristOffsetR.x, y: rightW.y + wristOffsetR.y)
        let sl = CGPoint(x: leftS.x + shoulderExtraL.x + jitterL.x, y: leftS.y + CGFloat(g * L) + shoulderExtraL.y + jitterL.y)
        let sr = CGPoint(x: rightS.x + shoulderExtraR.x + jitterR.x, y: rightS.y + CGFloat(g * L) + shoulderExtraR.y + jitterR.y)
        let hl = CGPoint(x: leftH.x + hipExtraL.x + jitterL.x, y: leftH.y + CGFloat(h * L) + hipExtraL.y + jitterL.y)
        let hr = CGPoint(x: rightH.x + hipExtraR.x + jitterR.x, y: rightH.y + CGFloat(h * L) + hipExtraR.y + jitterR.y)
        let el = elbow(shoulder: sl, wrist: wl, left: true)
        let er = elbow(shoulder: sr, wrist: wr, left: false)
        let w = imageSize?.width ?? width
        let hh = imageSize?.height ?? height
        func norm(_ p: CGPoint, _ conf: Double) -> CoachingJointPoint {
            CoachingJointPoint(x: Double(p.x) / w, y: Double(p.y) / hh, confidence: conf)
        }
        var joints: [CoachingJoint: CoachingJointPoint] = [
            .leftWrist: norm(wl, 0.9), .leftElbow: norm(el, 0.9),
            .leftShoulder: norm(sl, 0.9), .leftHip: norm(hl, 0.85),
            .leftKnee: norm(CGPoint(x: hl.x, y: hl.y - 120), 0.8),
            .leftAnkle: norm(CGPoint(x: hl.x, y: hl.y - 230), 0.7),
        ]
        if !leftOnly {
            joints[.rightWrist] = norm(wr, 0.9)
            joints[.rightElbow] = norm(er, 0.9)
            joints[.rightShoulder] = norm(sr, 0.9)
            joints[.rightHip] = norm(hr, 0.85)
            joints[.rightKnee] = norm(CGPoint(x: hr.x, y: hr.y - 120), 0.8)
            joints[.rightAnkle] = norm(CGPoint(x: hr.x, y: hr.y - 230), 0.7)
        }
        for j in missing { joints.removeValue(forKey: j) }
        return CoachingPoseFrame(personCount: personCount, joints: joints, imageSize: CoachingImageSize(width: w, height: hh))
    }
}
