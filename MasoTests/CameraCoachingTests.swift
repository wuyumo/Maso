import AVFoundation
import XCTest
@testable import Maso

final class CameraCoachingTests: XCTestCase {
    func testCameraCoachingIsOffUntilTheUserTurnsItOnAndSurvivesRelaunch() throws {
        let fresh = UserSettings()
        XCTAssertFalse(fresh.isCameraCoachingEnabled)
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
        let legacy = try JSONDecoder().decode(UserSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(legacy.isCameraCoachingEnabled)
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
        XCTAssertNil(FormCueEngine().evaluate(movement: .squat, facing: .front, frame: squatStanding(), now: now, languageCode: "en"))
        XCTAssertNil(FormCueEngine().evaluate(movement: .squat, facing: .rear, frame: squatGood(), now: now, languageCode: "en"))
    }

    func testLungePressAndCurlCuesAndNoLiveCorrectionForHingeOrRow() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(FormCueEngine().evaluate(movement: .lunge, facing: .front, frame: lungeCave(), now: now, languageCode: "en")?.id, "front-knee-track")
        XCTAssertNil(FormCueEngine().evaluate(movement: .lunge, facing: .front, frame: squatCave(), now: now, languageCode: "en"),
                     "Two similarly bent knees are not a lunge")
        XCTAssertEqual(FormCueEngine().evaluate(movement: .press, facing: .front, frame: pressFlare(), now: now, languageCode: "en")?.id, "elbows-in")
        XCTAssertEqual(FormCueEngine().evaluate(movement: .press, facing: .rear, frame: pressUneven(), now: now, languageCode: "en")?.id, "press-level")
        XCTAssertEqual(FormCueEngine().evaluate(movement: .curl, facing: .front, frame: curlFlare(), now: now, languageCode: "en")?.id, "curl-elbows")
        XCTAssertNil(FormCueEngine().evaluate(movement: .hinge, facing: .front, frame: squatCave(), now: now, languageCode: "en"))
        XCTAssertNil(FormCueEngine().evaluate(movement: .hinge, facing: .rear, frame: squatCave(), now: now, languageCode: "en"))
        XCTAssertNil(FormCueEngine().evaluate(movement: .row, facing: .front, frame: pressFlare(), now: now, languageCode: "en"))
        XCTAssertNil(FormCueEngine().evaluate(movement: .row, facing: .rear, frame: pressFlare(), now: now, languageCode: "en"))
        XCTAssertNil(FormCueEngine().evaluate(movement: .other, facing: .front, frame: squatCave(), now: now, languageCode: "en"))
    }

    func testTextAlwaysShowsAndSpeechRequiresARoutedOutput() {
        let speaker = CoachingSpeechPolicy.decision(hasExternalAudioRoute: false)
        XCTAssertTrue(speaker.showText)
        XCTAssertFalse(speaker.speak)
        let headphones = CoachingSpeechPolicy.decision(hasExternalAudioRoute: true)
        XCTAssertTrue(headphones.showText)
        XCTAssertTrue(headphones.speak)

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
}
