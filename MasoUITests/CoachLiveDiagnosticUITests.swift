import XCTest

/// Explicit opt-in production diagnostic using only the synthetic preview profile.
/// Never part of the ordinary UI regression suite or a real user's saved profile.
@MainActor
final class CoachLiveDiagnosticUITests: XCTestCase {
    func testAssistantReportBubbleContainsTextFocusAndCompactAction() {
        continueAfterFailure = false
        for language in ["en", "zh-Hans", "de", "ar"] {
            let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
            app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-photo-report", "MASO_SHOWCASE_SEED": "1"]
            app.launchArguments = ["-maso.selectedLanguage", language, "-AppleLanguages", "(\(language))", "-AppleLocale", language]
            app.terminate(); app.launch()
            let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "coach.assistant-bubble.")).firstMatch
            XCTAssertTrue(bubble.waitForExistence(timeout: 20))
            let map = app.descendants(matching: .any)["coach.photo.focusMap"].firstMatch
            let create = app.buttons["coach.photo.confirm"]
            XCTAssertTrue(map.exists); XCTAssertTrue(create.isHittable)
            XCTAssertGreaterThanOrEqual(create.frame.height, 44)
            XCTAssertGreaterThanOrEqual(create.frame.minX, bubble.frame.minX)
            XCTAssertLessThanOrEqual(create.frame.maxX, bubble.frame.maxX + 1)
            XCTAssertGreaterThanOrEqual(map.frame.minY, bubble.frame.minY)
            XCTAssertLessThanOrEqual(map.frame.maxY, bubble.frame.maxY + 1)
            XCTAssertFalse(app.buttons["coach.save-batch"].exists)
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "\(language)-assistant-bubble-focus-action"; shot.lifetime = .keepAlways; add(shot)
            app.terminate()
        }
    }

    func testMarketingMuscleFromHome() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_SHOWCASE_SEED": "1", "MASO_MARKETING_MUSCLE": "1"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.terminate(); app.launch()
        let body = app.descendants(matching: .any).matching(identifier: "today.muscleBody3D").firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 30)); body.tap()
        let button = app.buttons["Train the gaps"]
        XCTAssertTrue(button.waitForExistence(timeout: 15)); XCTAssertTrue(button.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "marketing-muscle-enabled"; shot.lifetime = .keepAlways; add(shot)
        button.tap()
        XCTAssertTrue(app.buttons["workout.end"].waitForExistence(timeout: 15))
    }

    func testMarketingPhotoReportAfterYes() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-photo-report", "MASO_SHOWCASE_SEED": "1", "MASO_MARKETING_BODY_PHOTO": "1", "MASO_COACH_TEST_DAYS": "2", "MASO_COACH_TEST_EXERCISES": "4"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.terminate()
        app.launch()
        let yes = app.buttons["coach.photo.confirm"]
        XCTAssertTrue(yes.waitForExistence(timeout: 20))
        yes.tap()
        if app.alerts["AI data sharing"].waitForExistence(timeout: 5) { app.alerts["AI data sharing"].buttons["Allow"].tap() }
        let saved = app.buttons["coach.save-batch"]
        XCTAssertTrue(saved.waitForExistence(timeout: 150), "The generated plan cards did not appear")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "showing templates instead")).firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "marketing-photo-after-yes"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    func testAdviceDeckCyclesBothSwipeDirectionsWithoutDismissing() {
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-live", "MASO_SHOWCASE_SEED": "1", "MASO_SHOWCASE": "coach_advice"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)"]
        app.launch()
        let deck = app.descendants(matching: .any).matching(identifier: "coach.adviceDeck").firstMatch
        XCTAssertTrue(deck.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Give your legs more attention"].exists)
        deck.swipeLeft()
        XCTAssertTrue(app.staticTexts["Keep sessions manageable"].waitForExistence(timeout: 5))
        deck.swipeRight()
        XCTAssertTrue(app.staticTexts["Make room for recovery"].waitForExistence(timeout: 5))
        deck.swipeLeft()
        XCTAssertTrue(app.staticTexts["Give your legs more attention"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Suggestion removed"].exists)
        XCTAssertTrue(app.buttons["coach.applyAdvice"].exists)
        XCTAssertTrue(app.buttons["coach.skipAdvice"].exists)
        app.buttons["coach.skipAdvice"].tap()
        XCTAssertTrue(app.staticTexts["Keep sessions manageable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Suggestion removed"].exists)
        app.buttons["Undo"].tap()
        XCTAssertTrue(app.staticTexts["Give your legs more attention"].waitForExistence(timeout: 5))
        app.terminate()
    }

    func testAdviceCardsOnlyAppearInEmptyConversation() {
        for (scene, expected) in [("coach-live", true), ("coach-photo-report", false)] {
            let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
            app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": scene, "MASO_SHOWCASE_SEED": "1", "MASO_SHOWCASE": "coach_advice"]
            app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
            app.launch()
            XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15))
            let advice = app.descendants(matching: .any).matching(identifier: "coach.adviceDeck").firstMatch
            if expected { XCTAssertTrue(advice.waitForExistence(timeout: 5)) }
            else { XCTAssertFalse(advice.exists) }
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "advice-\(scene)"; image.lifetime = .keepAlways; add(image)
            app.terminate()
        }
    }

    func testPhotoReportWaitsForConfirmationAcrossLanguages() {
        for language in ["en", "zh-Hans", "ar"] {
            let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
            app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-photo-report", "MASO_SHOWCASE_SEED": "1"]
            app.launchArguments = ["-maso.selectedLanguage", language, "-AppleLanguages", "(\(language))", "-AppleLocale", language]
            app.launch()
            let yes = app.buttons["coach.photo.confirm"], no = app.buttons["coach.photo.decline"]
            XCTAssertTrue(yes.waitForExistence(timeout: 15))
            XCTAssertFalse(no.exists)
            XCTAssertTrue(app.otherElements["coach.photo.focusMap"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["coach.save-batch"].exists, "A report must not generate plan cards automatically")
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "\(language)-photo-report-confirmation"; screenshot.lifetime = .keepAlways; add(screenshot)
            XCTAssertTrue(yes.isHittable)
            XCTAssertFalse(app.buttons["coach.save-batch"].exists)
            app.terminate()
        }
    }

    func testPhotoReportConsentGeneratesRealPlans() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_AI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Real plan generation requires opt-in")
        }
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-photo-report", "MASO_SHOWCASE_SEED": "1", "MASO_COACH_TEST_DAYS": "2", "MASO_COACH_TEST_EXERCISES": "4"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.launch()
        let yes = app.buttons["coach.photo.confirm"]
        XCTAssertTrue(yes.waitForExistence(timeout: 15))
        let count = app.staticTexts["routine.test.saved-count"].label
        yes.tap()
        if app.alerts["AI data sharing"].waitForExistence(timeout: 5) {
            app.alerts["AI data sharing"].buttons["Allow"].tap()
        }
        let status = app.staticTexts["coach.test.status"]
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            status.exists && (status.label.hasPrefix("success:") || status.label.hasPrefix("fallback:"))
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 150), .completed)
        XCTAssertEqual(status.label, "success: 2", "Must use real AI, not template fallback")
        XCTAssertEqual(app.staticTexts["routine.test.saved-count"].label, count, "Generating cards must not replace saved plans")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "photo-report-real-plans"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testLiveIdeasTextFlowsCreatePlans() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_AI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Real AI generation requires opt-in")
        }
        let cases: [(String, String)] = [
            ("I want to focus on…", "shoulders and back"),
            ("I only have 30 minutes", "30"),
            ("I train at home", "dumbbells and bands"),
            ("I’m getting back into training", "a month away")
        ]
        for (title, replacement) in cases {
            let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
            app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-live", "MASO_SHOWCASE_SEED": "1", "MASO_COACH_TEST_DAYS": "2", "MASO_COACH_TEST_EXERCISES": "4"]
            app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
            app.launch()
            let ideas = app.buttons["coach.ideas"]
            XCTAssertTrue(ideas.waitForExistence(timeout: 15), title)
            ideas.tap()
            let option = app.buttons[title]
            XCTAssertTrue(option.waitForExistence(timeout: 5), title)
            option.tap()
            let input = app.textViews.firstMatch
            XCTAssertTrue(input.waitForExistence(timeout: 5), title)
            input.typeText(replacement)
            app.buttons["coach.send"].tap()
            if app.alerts["AI data sharing"].waitForExistence(timeout: 3) { app.alerts["AI data sharing"].buttons["Allow"].tap() }
            let confirm = app.buttons["coach.preferences.confirm"]
            if confirm.waitForExistence(timeout: 12) { confirm.tap() }
            let status = app.staticTexts["coach.test.status"]
            let complete = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                status.exists && (status.label.hasPrefix("success:") || status.label.hasPrefix("fallback:"))
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [complete], timeout: 150), .completed, title)
            XCTAssertEqual(status.label, "success: 2", "\(title): \(status.label)")
            app.terminate()
        }
    }

    func testSingleWorkoutStartsWithoutSavingAndSavingStaysOptional() throws {
        continueAfterFailure = false
        for (language, end) in [("en", "End"), ("zh-Hans", "结束"), ("ar", "النهاية")] {
            let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
            app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-session"]
            app.launchArguments = ["-maso.selectedLanguage", language, "-AppleLanguages", "(\(language))", "-AppleLocale", language]
            app.launch()
            let saved = app.staticTexts["routine.test.saved-count"]
            XCTAssertTrue(saved.waitForExistence(timeout: 15))
            let before = try XCTUnwrap(Int(saved.label))
            let start = app.buttons["workout.card.start"].firstMatch
            for _ in 0..<5 { if start.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(start.isHittable, app.debugDescription)
            let card = XCTAttachment(screenshot: app.screenshot())
            card.name = "\(language)-single-workout-ready"; card.lifetime = .keepAlways; add(card)
            start.tap()
            XCTAssertTrue(app.buttons["workout.end"].waitForExistence(timeout: 10), app.debugDescription)
            let playing = XCTAttachment(screenshot: app.screenshot())
            playing.name = "\(language)-single-workout-playing"; playing.lifetime = .keepAlways; add(playing)
            app.buttons["workout.end"].tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
            app.alerts.firstMatch.buttons[end].tap()
            XCTAssertTrue(saved.waitForExistence(timeout: 10))
            XCTAssertEqual(Int(saved.label), before, "Starting must not save a routine")
            let save = app.buttons["coach.save-batch"]
            for _ in 0..<5 { if save.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(save.isHittable)
            save.tap()
            let add = app.buttons["routine.save.add"]
            if before > 0 { XCTAssertTrue(add.waitForExistence(timeout: 5)); add.tap() }
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in saved.label == String(before + 1) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
            app.terminate()
        }
    }

    func testSyntheticSingleWorkoutGenerationAndDirectStart() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_AI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Live diagnostics require explicit opt-in")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-live", "MASO_COACH_TEST_DAYS": "3"]
        app.launchArguments = ["-maso.selectedLanguage", "zh-Hans", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans"]
        app.launch()
        let input = app.textViews.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap(); input.typeText("给我一个30分钟的腹肌训练")
        app.buttons["发送"].tap()
        if app.alerts["AI 数据共享"].waitForExistence(timeout: 5) {
            let allow = app.alerts["AI 数据共享"].buttons["Allow"]
            if allow.exists { allow.tap() } else { app.alerts["AI 数据共享"].buttons["允许"].tap() }
        }
        let status = app.staticTexts["coach.test.status"]
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            status.exists && (status.label.hasPrefix("success:") || status.label.hasPrefix("fallback:"))
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 150), .completed)
        XCTAssertEqual(status.label, "success: 1", app.debugDescription)
        let start = app.buttons.matching(NSPredicate(format:"label == %@", "\u{5f00}\u{59cb}\u{8bad}\u{7ec3}")).firstMatch
        for _ in 0..<6 { if start.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(start.isHittable, app.debugDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "zh-single-workout-live-generation"; attachment.lifetime = .keepAlways; add(attachment)
        start.tap()
        XCTAssertTrue(app.buttons["workout.end"].waitForExistence(timeout: 10))
        app.terminate()
    }


    func testResumeExistingLiveResultWithoutAnotherModelRequest() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_AI_DIAGNOSTIC"] == "1" else { throw XCTSkip("Explicit opt-in required") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier:"com.yumowu.maso")
        guard app.state == .runningForeground || app.state == .runningBackground else {
            throw XCTSkip("Previous live session not running; do not launch or generate another result")
        }
        app.activate()
        let status = app.staticTexts["coach.test.status"]
        XCTAssertEqual(status.label,"success: 1")
        XCTAssertEqual(app.scrollViews["coach.planCarousel"].value as? String,"1")
        let card = XCTAttachment(screenshot:app.screenshot()); card.name="51-existing-live-generated-result-no-new-request";card.lifetime = .keepAlways;add(card)
        let start = app.buttons.matching(NSPredicate(format:"label == %@","\u{5f00}\u{59cb}\u{8bad}\u{7ec3}")).firstMatch
        for _ in 0..<5 { if start.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(start.isHittable)
        start.tap()
        XCTAssertTrue(app.buttons["workout.end"].waitForExistence(timeout:10))
        let player = XCTAttachment(screenshot:app.screenshot());player.name="51-existing-live-result-native-training-started";player.lifetime = .keepAlways;add(player)
        app.terminate()
    }

    func testSettingsConnectionDiagnostics() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_MEAL_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Live diagnostics require explicit opt-in")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "settings-ai"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.launch()
        let button = app.buttons["settings.ai.test"]
        XCTAssertTrue(app.buttons["Training Preferences"].waitForExistence(timeout: 15))
        for _ in 0..<8 {
            if button.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(button.isHittable)
        button.tap()
        let primary = app.descendants(matching: .any).matching(identifier: "settings.ai.Primary route").firstMatch
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            primary.exists && primary.label.contains("OK")
        }, object: nil)
        let result = XCTWaiter.wait(for: [finished], timeout: 40)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "settings-ai-connection-result"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(result, .completed, "Connection diagnostic: \(app.debugDescription)")
    }

    func testSyntheticMealTextRecognitionAndSave() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_MEAL_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Live meal diagnostic requires explicit opt-in")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "meal-live",
                                 "MASO_TEST_FREE_USER": ProcessInfo.processInfo.environment["MASO_TEST_FREE_USER"] ?? "0"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.launch()
        let addMeal = app.buttons["Add meal"].firstMatch
        XCTAssertTrue(addMeal.waitForExistence(timeout: 15))
        if !addMeal.isHittable { app.swipeUp() }
        addMeal.tap()
        let input = app.textViews.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Two eggs, a bowl of rice and a glass of milk")
        try XCTUnwrap(app.buttons.matching(identifier: "Add meal").allElementsBoundByIndex.last).tap()
        if ProcessInfo.processInfo.environment["MASO_TEST_FREE_USER"] == "1" {
            XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10))
            app.buttons["Close"].tap()
        }
        if app.alerts["AI data sharing"].waitForExistence(timeout: 5) {
            app.alerts["AI data sharing"].buttons["Allow"].tap()
        }
        let saved = app.staticTexts["meal.test.status"]
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            saved.exists && saved.label == "saved: 1"
        }, object: nil)
        let result = XCTWaiter.wait(for: [completed], timeout: 110)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "meal-live-text-result"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(result, .completed, "Meal did not save: \(app.debugDescription)")
    }

    func testSyntheticRoutineGenerationAndCardActions() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_AI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Live production diagnostic requires explicit opt-in")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        let days = ProcessInfo.processInfo.environment["MASO_COACH_TEST_DAYS"] ?? "3"
        let exercises = ProcessInfo.processInfo.environment["MASO_COACH_TEST_EXERCISES"] ?? "4"
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-live",
                                 "MASO_COACH_TEST_DAYS": days, "MASO_COACH_TEST_EXERCISES": exercises,
                                 "MASO_TEST_FREE_USER": ProcessInfo.processInfo.environment["MASO_TEST_FREE_USER"] ?? "0"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.launch()
        let input = app.textViews.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap()
        input.typeText(ProcessInfo.processInfo.environment["MASO_COACH_TEST_PROMPT"] ?? "Create my weekly training routines")
        app.buttons["Send"].tap()
        if ProcessInfo.processInfo.environment["MASO_TEST_FREE_USER"] == "1" {
            XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10))
            app.buttons["Close"].tap()
        }
        if app.alerts["AI data sharing"].waitForExistence(timeout: 5) {
            app.alerts["AI data sharing"].buttons["Allow"].tap()
        }
        let status = app.staticTexts["coach.test.status"]
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            status.exists && (status.label.hasPrefix("success:") || status.label.hasPrefix("fallback:"))
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 180), .completed)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "coach-live-generated-routines"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(status.label, "success: \(days)", "Actual production generation result: \(status.label)")
        XCTAssertFalse(app.buttons["Exercise demos"].exists)
        for _ in 0..<4 { app.swipeUp() }
        XCTAssertFalse(app.buttons["Exercise demos"].exists)
    }
}

@MainActor
final class CoachImageRouterUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private func launch(_ scene: String, fixture: String = "qr", language: String = "en") -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": scene, "MASO_SHOWCASE_SEED": "1", "MASO_IMAGE_FIXTURE": fixture]
        app.launchArguments = ["-maso.selectedLanguage", language, "-AppleLanguages", "(\(language))", "-AppleLocale", language]
        app.launch(); return app
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }
    func testPlanQRCodeNeedsReviewAndExplicitAdd() {
        let app = launch("coach-image-local")
        let review = app.buttons["coach.image.routine.review"]
        XCTAssertTrue(review.waitForExistence(timeout: 20), app.debugDescription)
        let saved = app.staticTexts["routine.test.saved-count"]
        let count = Int(saved.label)!
        XCTAssertEqual(app.staticTexts["coach.image.test.kind"].label, "routine")
        capture(app, "qr-routine-before-add")
        review.tap()
        let add = app.buttons["Add (1)"]
        XCTAssertTrue(add.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(Int(saved.label), count)
        capture(app, "qr-routine-import-review")
        add.tap()
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in Int(saved.label) == count + 1 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 8), .completed)
    }
    func testRealRoutineImageRequestCreatesWorkoutInsteadOfSummary() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_AI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Real image recognition requires explicit opt-in")
        }
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-image-live", "MASO_SHOWCASE_SEED": "1",
                                 "MASO_IMAGE_FIXTURE": "routine-eight",
                                 "MASO_IMAGE_CAPTION": "把图片中的所有动作做成一张训练卡片。"]
        if ProcessInfo.processInfo.environment["MASO_REQUIRE_USER_FIXTURE"] == "1" {
            XCTAssertNotNil(ProcessInfo.processInfo.environment["MASO_TEST_ROUTINE_IMAGE"], "Original image fixture must be supplied")
        }
        if let fixture = ProcessInfo.processInfo.environment["MASO_TEST_ROUTINE_IMAGE"] {
            app.launchEnvironment["MASO_TEST_ROUTINE_IMAGE"] = fixture
        }
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.launch()
        if app.alerts["AI data sharing"].waitForExistence(timeout: 8) {
            app.alerts["AI data sharing"].buttons["Allow"].tap()
        }
        let status = app.staticTexts["coach.test.status"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (status.exists && status.label == "success: 1") || app.buttons["coach.image.routine.review"].exists || app.buttons["coach.image.retry"].exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 150), .completed, app.debugDescription)
        XCTAssertFalse(app.buttons["coach.image.change-use"].exists)
        let diagnostic = app.staticTexts["coach.image.test.steps"].value as? String ?? ""
        XCTAssertEqual(status.label, "success: 1", diagnostic + "\n" + app.debugDescription)
        XCTAssertEqual(app.staticTexts["coach.image.test.steps"].label, "8")
        let ids = (app.staticTexts["coach.image.test.steps"].value as? String ?? "").split(separator: ",").map(String.init)
        XCTAssertEqual(ids.count, 8)
        XCTAssertEqual(ids[0], "pull_up")
        XCTAssertTrue(ids[1].contains("dip") && !ids[1].contains("bench"))
        XCTAssertEqual(ids[2], "push_up")
        XCTAssertEqual(ids[3], "inverted_row")
        XCTAssertEqual(ids[4], "push_up_pike")
        XCTAssertEqual(ids[5], "squat_bodyweight")
        XCTAssertTrue(ids[6].contains("lunge"))
        XCTAssertEqual(ids[7], "rdl_barbell")
        capture(app, "real-image-request-single-workout")
    }

    func testAmbiguousImageOffersOnlySupportedChoicesAcrossLanguages() {
        for language in ["en", "zh-Hans", "ar"] {
            let app = launch("coach-image-choice", language: language)
            XCTAssertTrue(app.buttons["coach.image.use.body"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["coach.image.use.photo"].exists)
            XCTAssertFalse(app.buttons["coach.image.use.meal"].exists)
            XCTAssertFalse(app.buttons["coach.image.change-use"].exists)
            XCTAssertFalse(app.buttons["coach.image.routine.review"].exists)
            capture(app, "\(language)-supported-image-choices")
            app.terminate()
        }
    }
    func testUnavailableImageAnalysisOffersRetryWithoutPurposeMenu() {
        let app = launch("coach-image-choice", fixture: "error")
        XCTAssertTrue(app.buttons["coach.image.retry"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["coach.image.change-use"].exists)
        XCTAssertFalse(app.buttons["coach.image.use.body"].exists)
        XCTAssertFalse(app.buttons["coach.image.routine.review"].exists)
        XCTAssertFalse(app.buttons["coach.image.meal.review"].exists)
        capture(app, "image-service-failure-retry")
    }

    func testOldConsentRequiresNewProviderDisclosureAndDeclineKeepsImageLocal() {
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-image-live", "MASO_SHOWCASE_SEED": "1",
                                 "MASO_IMAGE_FIXTURE": "label", "MASO_TEST_OLD_AI_CONSENT": "1"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.launch()
        let consent = app.alerts["AI data sharing"]
        XCTAssertTrue(consent.waitForExistence(timeout: 15), "A Qwen-only v1 grant cannot authorize v2")
        XCTAssertTrue(consent.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Anthropic")).firstMatch.exists)
        consent.buttons["Not now"].tap()
        XCTAssertTrue(app.staticTexts["AI permission wasn't granted. Your image wasn't sent."].waitForExistence(timeout: 8))
        let retry = app.buttons["coach.image.retry"]
        XCTAssertTrue(retry.exists)
        XCTAssertFalse(app.buttons["coach.image.meal.review"].exists)
        capture(app, "image-consent-declined-no-record")
        retry.tap()
        XCTAssertTrue(consent.waitForExistence(timeout: 8), "Only explicit retry may ask again")
        consent.buttons["Not now"].tap()
        app.terminate()
    }

    func testRealMealCaptionUsesConsumedHalfServing() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_AI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Real image recognition requires explicit opt-in")
        }
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": "coach-image-live", "MASO_SHOWCASE_SEED": "1", "MASO_IMAGE_FIXTURE": "label",
                                 "MASO_IMAGE_CAPTION": "I ate half of this 100 g serving, so I consumed 50 g."]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.launch()
        if app.alerts["AI data sharing"].waitForExistence(timeout: 6) {
            app.alerts["AI data sharing"].buttons["Allow"].tap()
        }
        XCTAssertTrue(app.buttons["coach.image.meal.review"].waitForExistence(timeout: 120), app.debugDescription)
        let values = app.staticTexts["coach.image.test.macros"].label.split(separator: ",").compactMap { Double($0) }
        XCTAssertEqual(values.count, 3)
        guard values.count == 3 else { return }
        XCTAssertEqual(values[0], 10, accuracy: 0.1)
        XCTAssertEqual(values[1], 15, accuracy: 0.1)
        XCTAssertEqual(values[2], 5, accuracy: 0.1)
        capture(app, "real-label-half-serving-caption")
    }

    func testRealNutritionLabelRoutesToExistingMealEditorBeforeSave() throws {
        guard ProcessInfo.processInfo.environment["MASO_LIVE_AI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Real image recognition requires explicit opt-in")
        }
        let app = launch("coach-image-live", fixture: "label")
        if app.alerts["AI data sharing"].waitForExistence(timeout: 5) {
            app.alerts["AI data sharing"].buttons["Allow"].tap()
        }
        let review = app.buttons["coach.image.meal.review"]
        XCTAssertTrue(review.waitForExistence(timeout: 120), app.debugDescription)
        let count = app.staticTexts["coach.image.test.meals"]
        let before = Int(count.label)!
        capture(app, "real-label-macros-before-save")
        review.tap()
        let save = app.buttons["meal.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertEqual(Int(count.label), before, "Recognizing/opening a meal is not eating or logging it")
        capture(app, "real-label-shared-meal-editor")
        save.tap()
        let recorded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in Int(count.label) == before + 1 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [recorded], timeout: 15), .completed)
        XCTAssertTrue(review.waitForExistence(timeout: 6))
        review.tap(); XCTAssertTrue(save.waitForExistence(timeout: 6))
        save.tap()
        XCTAssertEqual(Int(count.label), before + 1, "Reopening the same result edits its meal, not a duplicate")
    }
}

@MainActor
final class CoachSaveAndPlaylistUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.launchEnvironment = ["MASO_EXERCISE_UI_TEST_SCENE": scene, "MASO_SHOWCASE_SEED": "1"]
        app.launchArguments = ["-maso.selectedLanguage", "en", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        app.launch()
        return app
    }

    func testSavePopoverFollowsButtonAndCancelDoesNotSave() throws {
        let app = launch("coach-save")
        let savedCount = app.staticTexts["routine.test.saved-count"]
        XCTAssertTrue(savedCount.waitForExistence(timeout: 15))
        let initialCount = try XCTUnwrap(Int(savedCount.label))
        XCTAssertGreaterThan(initialCount, 0)

        let save = app.buttons.matching(NSPredicate(format: "label == %@", "Save")).firstMatch
        let cancel = app.buttons["routine.save.cancel"]
        let add = app.buttons["routine.save.add"]
        checkPopover(on: save, app: app, add: add, cancel: cancel, name: "card-portrait")
        XCTAssertEqual(Int(savedCount.label), initialCount)

        tapCenter(of: save, in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            savedCount.label == String(initialCount + 1)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
        XCTAssertFalse(add.exists)
    }

    func testBatchSavePopoverAfterScrollingAndOnIPadAfterRotation() {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch("coach-save")
        let savedCount = app.staticTexts["routine.test.saved-count"]
        XCTAssertTrue(savedCount.waitForExistence(timeout: 15))
        let initialCount = savedCount.label
        let batch = app.buttons["coach.save-batch"]
        let add = app.buttons["routine.save.add"]
        let cancel = app.buttons["routine.save.cancel"]
        app.swipeUp()
        checkPopover(on: batch, app: app, add: add, cancel: cancel, name: "batch-scrolled")
        if app.frame.width >= 600 {
            XCUIDevice.shared.orientation = .landscapeLeft
            let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > app.frame.height
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 8), .completed)
            checkPopover(on: batch, app: app, add: add, cancel: cancel, name: "batch-landscape")
        }
        XCTAssertEqual(savedCount.label, initialCount)
    }

    private func checkPopover(on button: XCUIElement, app: XCUIApplication, add: XCUIElement,
                              cancel: XCUIElement, name: String) {
        for _ in 0..<5 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isHittable, app.debugDescription)
        let anchor = button.frame
        tapCenter(of: button, in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "routine.save.add").count, 1)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name; image.lifetime = .keepAlways; self.add(image)
        let choices = app.scrollViews.containing(.button, identifier: "routine.save.add").firstMatch
        XCTAssertTrue(choices.exists, app.debugDescription)
        let bounds = choices.frame
        let distance = hypot(max(anchor.minX - bounds.maxX, bounds.minX - anchor.maxX, 0),
                             max(anchor.minY - bounds.maxY, bounds.minY - anchor.maxY, 0))
        XCTAssertLessThan(distance, 64, "Save anchor \(anchor), popover bounds \(bounds)")
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 5))
    }

    private func tapCenter(of button: XCUIElement, in app: XCUIApplication) {
        let frame = button.frame
        let origin = app.frame.origin
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - origin.x, dy: frame.midY - origin.y)).tap()
    }

    func testPlaylistPreservesCompletedSetsWhenReopened() {
        let app = launch("stable-player")
        let record = app.buttons["workout.primary"]
        let playlist = app.buttons["workout.playlist.toggle"]
        let progress = app.descendants(matching: .any)["workout.queue.progress.queue-step-0"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["workout.camera.assist"].exists)
        playlist.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(progress.value as? String, "0/3")
        playlist.tap()
        XCTAssertTrue(record.isHittable)
        record.tap()
        playlist.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, "1/3")
        playlist.tap()
        playlist.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, "1/3")
    }
}


@MainActor
final class TrainingAssistPreviewUITests: XCTestCase {
    func testCompactPreviewCountsWithoutRecordingAndCanBeClosed() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.terminate()
        app.launchEnvironment = ["MASO_SHOWCASE_SEED": "1"]
        app.launchArguments = ["--maso-training-assist-preview", "-maso.selectedLanguage", "zh-Hans",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans"]
        app.launch()
        let entrance = app.buttons["workout.camera.assist"]
        if !entrance.waitForExistence(timeout: 5) {
            if app.buttons["home.settings"].exists {
                app.terminate()
                app.launch()
            } else {
                let open = app.buttons["exercise.ui-test.open"]
                if open.isHittable { open.tap() }
            }
        }
        XCTAssertTrue(entrance.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(entrance.label, "AI 训练辅助")
        let heartRate = app.descendants(matching: .any)["workout.heart-rate"].firstMatch
        let heartWarning = app.descendants(matching: .any)["workout.heart.warning"].firstMatch
        let heartElement = heartRate.waitForExistence(timeout: 5) ? heartRate : heartWarning
        XCTAssertTrue(heartElement.exists, app.debugDescription)
        XCTAssertLessThan(entrance.frame.midX, heartElement.frame.midX)
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "01-camera-off-glass"; before.lifetime = .keepAlways; add(before)

        entrance.tap()
        let recordButton = app.buttons["workout.camera.record"]
        XCTAssertTrue(recordButton.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(recordButton.label, "开始录像")
        XCTAssertEqual(recordButton.value as? String, "未录像")
        XCTAssertFalse(app.alerts.firstMatch.exists)

        // Legacy blocking black two-row assistant box must remain removed.
        XCTAssertFalse(app.descendants(matching: .any)["workout.camera.assist.capability"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["workout.camera.recordingStatus"].exists)

        // Three-segment top bar alignment: leading Close (✕), center HUD, trailing [Record | Flip], no overlap.
        let hud = app.descendants(matching: .any)["workout.camera.hud"].firstMatch
        let flipButton = app.buttons["workout.camera.flip"]
        let closeAssistButton = app.buttons["workout.camera.closeAssist"]
        XCTAssertTrue(hud.waitForExistence(timeout: 5))
        XCTAssertTrue(flipButton.waitForExistence(timeout: 5))
        XCTAssertTrue(closeAssistButton.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(closeAssistButton.frame.maxX + 8, hud.frame.minX)
        XCTAssertLessThanOrEqual(hud.frame.maxX + 8, recordButton.frame.minX)
        XCTAssertLessThanOrEqual(recordButton.frame.maxX, flipButton.frame.minX)
        XCTAssertLessThan(recordButton.frame.midX, flipButton.frame.midX)
        XCTAssertEqual(recordButton.frame.midY, flipButton.frame.midY, accuracy: 2)
        XCTAssertGreaterThanOrEqual(closeAssistButton.frame.width, 43)
        XCTAssertGreaterThanOrEqual(recordButton.frame.width, 43)
        XCTAssertGreaterThanOrEqual(flipButton.frame.width, 43)

        // Live rep counting continues without recording.
        let reps = app.descendants(matching: .any)["workout.camera.reps"].firstMatch
        let counted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (reps.value as? String)?.hasPrefix("1/") == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [counted], timeout: 8), .completed, app.debugDescription)
        XCTAssertEqual(recordButton.value as? String, "未录像")

        // Bottom clear-glass card restores exercise demo, mute toggle, native twin circular Switch (⇄) + Playlist (≡), and original parameter chip.
        XCTAssertTrue(app.buttons["workout.camera.coach.mute"].exists)
        let variantsButton = app.buttons["workout.variants"]
        let playlistButton = app.buttons["workout.camera.playlist"]
        XCTAssertTrue(variantsButton.waitForExistence(timeout: 5))
        XCTAssertTrue(playlistButton.waitForExistence(timeout: 5))
        XCTAssertLessThan(variantsButton.frame.midX, playlistButton.frame.midX)
        XCTAssertEqual(variantsButton.frame.width, playlistButton.frame.width, accuracy: 2)
        XCTAssertEqual(variantsButton.frame.height, playlistButton.frame.height, accuracy: 2)
        XCTAssertEqual(variantsButton.frame.midY, playlistButton.frame.midY, accuracy: 2)

        // Original parameter entry exists independently of Playlist.
        let paramChip = app.buttons["workout.camera.parameters"]
        XCTAssertTrue(paramChip.exists)
        XCTAssertGreaterThan(paramChip.frame.minY, playlistButton.frame.maxY - 6)

        let redesigned = XCTAttachment(screenshot: app.screenshot())
        redesigned.name = "02-camera-on-redesigned"; redesigned.lifetime = .keepAlways; add(redesigned)

        // Tap Playlist (≡) -> native modal sheet with close button; closing returns to camera-on card without interrupting progress.
        XCTAssertTrue(playlistButton.isHittable)
        tapVisibleCenter(playlistButton, in: app)
        let closeList = app.buttons["workout.camera.playlist.close"]
        XCTAssertTrue(closeList.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["workout.playlist.list"].firstMatch.waitForExistence(timeout: 5))
        let playlistSheetShot = XCTAttachment(screenshot: app.screenshot())
        playlistSheetShot.name = "03-camera-on-playlist-sheet"; playlistSheetShot.lifetime = .keepAlways; add(playlistSheetShot)

        tapVisibleCenter(closeList, in: app)
        XCTAssertTrue(closeList.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))
        XCTAssertEqual(recordButton.value as? String, "未录像")
        XCTAssertTrue((reps.value as? String)?.hasPrefix("1/") == true)

        // Tap top-right Close (✕) -> smoothly returns to camera-off training screen.
        tapVisibleCenter(closeAssistButton, in: app)
        XCTAssertTrue(entrance.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(recordButton.exists)
    }

    func testRecordingTopBarShiftsHUDLeftWithoutOverlap() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.terminate()
        app.launchEnvironment = [
            "MASO_SHOWCASE_SEED": "1",
            "MASO_PREVIEW_RECORDING_SECONDS": "754",
            "MASO_PREVIEW_ELAPSED_SECONDS": "754",
            "MASO_PREVIEW_TARGET_REPS": "15",
        ]
        app.launchArguments = [
            "--maso-training-assist-preview",
            "-maso.selectedLanguage", "zh-Hans",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans",
        ]
        app.launch()

        let entrance = app.buttons["workout.camera.assist"]
        if !entrance.waitForExistence(timeout: 5) {
            if app.buttons["home.settings"].exists {
                app.terminate()
                app.launch()
            } else {
                let open = app.buttons["exercise.ui-test.open"]
                if open.isHittable { open.tap() }
            }
        }
        XCTAssertTrue(entrance.waitForExistence(timeout: 10), app.debugDescription)
        entrance.tap()

        let closeAssist = app.buttons["workout.camera.closeAssist"]
        let hud = app.descendants(matching: .any)["workout.camera.hud"].firstMatch
        let recordButton = app.buttons["workout.camera.record"]
        let flipButton = app.buttons["workout.camera.flip"]
        XCTAssertTrue(closeAssist.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hud.waitForExistence(timeout: 5))
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))
        XCTAssertTrue(flipButton.waitForExistence(timeout: 5))

        // Wait for fixture rep count ("1/15") so HUD shows full two-digit elapsed + rep counter ("12:34 · 1/15").
        let reps = app.descendants(matching: .any)["workout.camera.reps"].firstMatch
        let counted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (reps.value as? String) == "1/15"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [counted], timeout: 8), .completed, app.debugDescription)

        // Idle state: centered HUD, symmetric 3-segment top bar, zero overlap.
        XCTAssertEqual(recordButton.value as? String, "未录像")
        let idleClose = closeAssist.frame
        let idleHUD = hud.frame
        let idleRecord = recordButton.frame
        let idleFlip = flipButton.frame
        XCTAssertLessThanOrEqual(idleClose.maxX + 8, idleHUD.minX, "Idle left gap: close=\(idleClose), hud=\(idleHUD)")
        XCTAssertLessThanOrEqual(idleHUD.maxX + 8, idleRecord.minX, "Idle right gap: hud=\(idleHUD), record=\(idleRecord)")
        XCTAssertLessThanOrEqual(idleRecord.maxX, idleFlip.minX, "Idle trailing gap: record=\(idleRecord), flip=\(idleFlip)")
        XCTAssertEqual(idleHUD.midX, app.frame.midX, accuracy: 4, "Idle HUD should be centered: hud=\(idleHUD), app=\(app.frame)")
        XCTAssertGreaterThanOrEqual(idleClose.width, 43)
        XCTAssertGreaterThanOrEqual(idleRecord.width, 43)
        XCTAssertGreaterThanOrEqual(idleFlip.width, 43)

        let idleShot = XCTAttachment(screenshot: app.screenshot())
        idleShot.name = "01-idle-top-bar"
        idleShot.lifetime = .keepAlways
        add(idleShot)

        // Start simulated recording -> red timer capsule expands ("12:34"+) and HUD shifts smoothly left.
        XCTAssertTrue(recordButton.isEnabled)
        tapVisibleCenter(recordButton, in: app)
        let started = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (recordButton.value as? String) == "正在录像"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [started], timeout: 5), .completed, app.debugDescription)

        // Allow .snappy top-bar transition to settle before capturing frame & screenshot.
        let shifted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            recordButton.frame.width > idleRecord.width + 20
                && hud.frame.midX < idleHUD.midX - 10
                && hud.frame.maxX + 8 <= recordButton.frame.minX
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [shifted], timeout: 5), .completed,
                       "HUD failed to shift cleanly: close=\(closeAssist.frame), hud=\(hud.frame), record=\(recordButton.frame), flip=\(flipButton.frame)")
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))

        let recClose = closeAssist.frame
        let recHUD = hud.frame
        let recRecord = recordButton.frame
        let recFlip = flipButton.frame
        XCTAssertGreaterThan(recRecord.width, idleRecord.width + 20, "Record capsule did not expand: \(recRecord)")
        XCTAssertLessThan(recHUD.midX, idleHUD.midX - 10, "HUD did not shift left: idle=\(idleHUD), rec=\(recHUD)")
        XCTAssertLessThanOrEqual(recClose.maxX + 8, recHUD.minX, "Recording left gap failed: close=\(recClose), hud=\(recHUD)")
        XCTAssertLessThanOrEqual(recHUD.maxX + 8, recRecord.minX, "Recording right gap failed: hud=\(recHUD), record=\(recRecord)")
        XCTAssertLessThanOrEqual(recRecord.maxX, recFlip.minX, "Recording trailing gap failed: record=\(recRecord), flip=\(recFlip)")
        XCTAssertEqual(recRecord.midY, recFlip.midY, accuracy: 2)
        XCTAssertGreaterThanOrEqual(recClose.width, 43)
        XCTAssertGreaterThanOrEqual(recClose.height, 43)
        XCTAssertGreaterThanOrEqual(recRecord.height, 43)
        XCTAssertGreaterThanOrEqual(recFlip.width, 43)
        XCTAssertGreaterThanOrEqual(recFlip.height, 43)
        XCTAssertFalse(flipButton.isEnabled)

        let recordingShot = XCTAttachment(screenshot: app.screenshot())
        recordingShot.name = "02-recording-top-bar-shifted"
        recordingShot.lifetime = .keepAlways
        add(recordingShot)

        // Stop simulated recording -> red capsule collapses and HUD returns to center.
        tapVisibleCenter(recordButton, in: app)
        let stopped = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (recordButton.value as? String) == "未录像"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [stopped], timeout: 5), .completed, app.debugDescription)
        let recentered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(hud.frame.midX - idleHUD.midX) <= 3
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [recentered], timeout: 5), .completed,
                       "HUD did not return to center: idle=\(idleHUD), restored=\(hud.frame)")
    }

    func testAssistEntryExpandsBrieflyThenCollapsesToCircularIconAndStaysCollapsed() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.terminate()
        app.launchEnvironment = [
            "MASO_SHOWCASE_SEED": "1",
            "MASO_ASSIST_ENTRY_USED_SESSIONS": "0",
            "MASO_ASSIST_ENTRY_LABEL_DURATION": "6.0",
        ]
        app.launchArguments = [
            "--maso-training-assist-preview",
            "-maso.selectedLanguage", "zh-Hans",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans",
        ]
        app.launch()

        let entrance = app.buttons["workout.camera.assist"]
        if !entrance.waitForExistence(timeout: 5) {
            if app.buttons["home.settings"].exists {
                app.terminate()
                app.launch()
            } else {
                let open = app.buttons["exercise.ui-test.open"]
                if open.isHittable { open.tap() }
            }
        }
        XCTAssertTrue(entrance.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(entrance.label, "AI 训练辅助")

        let expandedFrame = entrance.frame
        XCTAssertGreaterThan(expandedFrame.width, 90, "Expected expanded labeled capsule on intro, got \(expandedFrame)")
        XCTAssertEqual(expandedFrame.height, 48, accuracy: 3, "Expected 48pt height matching heart rate button, got \(expandedFrame)")

        let expandedShot = XCTAttachment(screenshot: app.screenshot())
        expandedShot.name = "01-assist-expanded-intro"
        expandedShot.lifetime = .keepAlways
        add(expandedShot)
        XCTAssertGreaterThan(entrance.frame.width, 90, "Button collapsed before expanded screenshot finished: \(entrance.frame)")

        let heartRate = app.descendants(matching: .any)["workout.heart-rate"].firstMatch
        let heartWarning = app.descendants(matching: .any)["workout.heart.warning"].firstMatch
        let heartElement = heartRate.waitForExistence(timeout: 2) ? heartRate : heartWarning
        XCTAssertTrue(heartElement.exists, app.debugDescription)
        XCTAssertLessThan(expandedFrame.maxX, heartElement.frame.minX)

        // Wait for the intro timer to auto-collapse the button into a 48x48 circular icon.
        let collapsed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            entrance.exists && entrance.frame.width <= 52
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [collapsed], timeout: 10), .completed,
                       "Assist entry did not auto-collapse from \(expandedFrame); current=\(entrance.frame)")
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))

        let collapsedFrame = entrance.frame
        XCTAssertEqual(collapsedFrame.width, 48, accuracy: 3, "Collapsed width should be ~48pt circle: \(collapsedFrame)")
        XCTAssertEqual(collapsedFrame.height, 48, accuracy: 3, "Collapsed height should stay 48pt: \(collapsedFrame)")
        XCTAssertEqual(collapsedFrame.width, collapsedFrame.height, accuracy: 2.5, "Collapsed button should be circular: \(collapsedFrame)")
        XCTAssertGreaterThan(expandedFrame.width, collapsedFrame.width + 40,
                             "Expanded width (\(expandedFrame.width)) must be clearly wider than collapsed (\(collapsedFrame.width))")
        XCTAssertEqual(entrance.label, "AI 训练辅助", "Accessibility label must stay intact after collapse")
        XCTAssertTrue(entrance.isHittable)

        let collapsedShot = XCTAttachment(screenshot: app.screenshot())
        collapsedShot.name = "02-assist-collapsed-icon-only"
        collapsedShot.lifetime = .keepAlways
        add(collapsedShot)

        // Tapping the collapsed 48x48 icon opens camera assist cleanly; closing returns to icon-only (never re-expands).
        tapVisibleCenter(entrance, in: app)
        let closeAssist = app.buttons["workout.camera.closeAssist"]
        XCTAssertTrue(closeAssist.waitForExistence(timeout: 8), app.debugDescription)
        tapVisibleCenter(closeAssist, in: app)
        XCTAssertTrue(entrance.waitForExistence(timeout: 5), app.debugDescription)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(entrance.frame.width, 48, accuracy: 3,
                       "Returning from camera assist must keep icon-only state: \(entrance.frame)")
    }

    func testSwipeUpOnCameraSheetDoesNotCloseAssistOrStopRecording() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.yumowu.maso")
        app.terminate()
        app.launchEnvironment = [
            "MASO_SHOWCASE_SEED": "1",
            "MASO_PREVIEW_RECORDING_SECONDS": "754",
            "MASO_PREVIEW_ELAPSED_SECONDS": "754",
            "MASO_PREVIEW_TARGET_REPS": "15",
        ]
        app.launchArguments = [
            "--maso-training-assist-preview",
            "-maso.selectedLanguage", "zh-Hans",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans",
        ]
        app.launch()

        let entrance = app.buttons["workout.camera.assist"]
        if !entrance.waitForExistence(timeout: 5) {
            if app.buttons["home.settings"].exists {
                app.terminate()
                app.launch()
            } else {
                let open = app.buttons["exercise.ui-test.open"]
                if open.isHittable { open.tap() }
            }
        }
        XCTAssertTrue(entrance.waitForExistence(timeout: 10), app.debugDescription)
        entrance.tap()

        let closeAssist = app.buttons["workout.camera.closeAssist"]
        let hud = app.descendants(matching: .any)["workout.camera.hud"].firstMatch
        let recordButton = app.buttons["workout.camera.record"]
        let flipButton = app.buttons["workout.camera.flip"]
        let cameraCard = app.descendants(matching: .any)["workout.camera.card"].firstMatch
        let sheetHandle = app.descendants(matching: .any)["workout.camera.card.handle"].firstMatch
        let reps = app.descendants(matching: .any)["workout.camera.reps"].firstMatch
        let playlistButton = app.buttons["workout.camera.playlist"]

        XCTAssertTrue(closeAssist.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hud.waitForExistence(timeout: 5))
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))
        XCTAssertTrue(flipButton.waitForExistence(timeout: 5))
        XCTAssertTrue(cameraCard.waitForExistence(timeout: 5), app.debugDescription)

        let counted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (reps.value as? String) == "1/15"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [counted], timeout: 8), .completed, app.debugDescription)

        // Start simulated recording and confirm active recording state.
        tapVisibleCenter(recordButton, in: app)
        let started = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (recordButton.value as? String) == "正在录像"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [started], timeout: 5), .completed, app.debugDescription)
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))

        let beforeCardFrame = cameraCard.frame

        // Swipe up aggressively on the bottom training card and on its top handle.
        cameraCard.swipeUp()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        if sheetHandle.exists {
            sheetHandle.swipeUp()
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        }

        // Hard assertions: AI Assist stays active, card did not move/dismiss, recording & reps stay intact.
        XCTAssertTrue(closeAssist.exists, "Swipe up must not close AI Assist: \(app.debugDescription)")
        XCTAssertTrue(hud.exists, "Camera top HUD must remain visible after swipe up")
        XCTAssertTrue(cameraCard.exists, "Bottom camera card must remain visible after swipe up")
        XCTAssertFalse(entrance.exists, "Must not fall back to camera-off player after swipe up")
        XCTAssertEqual(recordButton.value as? String, "正在录像", "Swipe up must not stop recording")
        XCTAssertFalse(flipButton.isEnabled, "Flip must remain disabled while recording continues")
        XCTAssertEqual(reps.value as? String, "1/15", "Live rep count must be preserved after swipe up")
        XCTAssertEqual(cameraCard.frame.minY, beforeCardFrame.minY, accuracy: 2,
                       "Camera card frame should not shift upward: before=\(beforeCardFrame), after=\(cameraCard.frame)")

        let afterSwipeShot = XCTAttachment(screenshot: app.screenshot())
        afterSwipeShot.name = "01-after-swipe-up-still-recording"
        afterSwipeShot.lifetime = .keepAlways
        add(afterSwipeShot)

        // Explicit Playlist (≡) button still opens and closes the native sheet without interrupting recording or reps.
        XCTAssertTrue(playlistButton.waitForExistence(timeout: 5))
        tapVisibleCenter(playlistButton, in: app)
        let closeList = app.buttons["workout.camera.playlist.close"]
        XCTAssertTrue(closeList.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["workout.playlist.list"].firstMatch.waitForExistence(timeout: 5))
        tapVisibleCenter(closeList, in: app)
        XCTAssertTrue(closeList.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(closeAssist.exists)
        XCTAssertEqual(recordButton.value as? String, "正在录像")
        XCTAssertEqual(reps.value as? String, "1/15")

        // Explicit top-left Close (✕) still exits AI Assist cleanly back to camera-off player.
        tapVisibleCenter(closeAssist, in: app)
        XCTAssertTrue(entrance.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(recordButton.exists)
    }

    private func tapVisibleCenter(_ element: XCUIElement, in app: XCUIApplication) {
        let frame = element.frame
        XCTAssertTrue(app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
    }
}
