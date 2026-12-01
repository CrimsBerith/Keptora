import XCTest

@MainActor
final class KeptoraUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testAccessibilityAuditLibraryAndRemovalReview() throws {
        guard ProcessInfo.processInfo.environment["KEPTORA_ACCESSIBILITY_AUDIT"] == "1" else {
            throw XCTSkip("Full accessibility diagnostics: run with TEST_RUNNER_KEPTORA_ACCESSIBILITY_AUDIT=1")
        }
        guard #available(macOS 14.0, *) else { throw XCTSkip("Accessibility audits require macOS 14 or later") }
        continueAfterFailure = true
        let app = launchUnifiedMacFixture()
        try audit(app)
        let asset = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mac.archive.asset.")).firstMatch
        XCTAssertTrue(asset.waitForExistence(timeout: 10))
        asset.click()
        app.buttons["mac.archive.reviewSelection"].click()
        XCTAssertTrue(app.staticTexts["Review Selection"].waitForExistence(timeout: 5))
        try audit(app)
    }

    @available(macOS 14.0, *)
    private func audit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit { issue in
            print("AXISSUE: \(issue.compactDescription) | \(issue.element?.debugDescription ?? "No element")")
            return false
        }
    }

    private func launchSelectionFixture(language: String = "en", locale: String = "en_US") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["KEPTORA_UI_TESTING"] = "1"
        app.launchArguments += [
            "-portfolioUITesting",
            "-keptoraSelectionUITesting",
            "-ApplePersistenceIgnoreState", "YES",
            "-AppleLanguages", "(\(language))",
            "-AppleLocale", locale
        ]
        app.launchEnvironment["AppleLanguages"] = "(\(language))"
        app.launchEnvironment["AppleLocale"] = locale
        app.terminate()
        app.launch()
        app.activate()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 12))
        return app
    }

    func testStartupSetupCanContinueWithDeniedPhotos() {
        let app = XCUIApplication()
        app.launchEnvironment["KEPTORA_UI_TESTING"] = "1"
        app.launchArguments = ["-keptoraPhotosDeniedUITesting", "-keptoraResetSourceSetupUITesting", "-Keptora.Onboarding.Completed.v1", "YES",
            "-AppleLanguages", "(en)", "-Keptora.AppLanguage", "system"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connect your library"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["mac.sourceSetup.openSettings"].exists)
        XCTAssertTrue(app.buttons["mac.sourceSetup.folders"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Mac startup source access — denied Photos"
        attachment.lifetime = .keepAlways; add(attachment)
        let continueButton = app.buttons["mac.sourceSetup.continue"]
        XCTAssertTrue(continueButton.isHittable)
        XCTAssertGreaterThanOrEqual(continueButton.frame.height, 32)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(continueButton.frame))
        continueButton.click()
        XCTAssertFalse(app.buttons["mac.sourceSetup.continue"].waitForExistence(timeout: 1))
        XCTAssertTrue(app.windows.firstMatch.exists)
        app.terminate()
        app.launchArguments.removeAll { $0 == "-keptoraResetSourceSetupUITesting" }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["mac.sourceSetup.continue"].waitForExistence(timeout: 2))
    }

    /// App Store screenshots with the fictional review corpus. Copies the photos into the sandboxed
    /// app's fixture folder before launch (the fixture keeps existing files), then captures a 1440 × 900 window.
    /// Not part of CI.
    func testAppStoreScreenshotsWithCorpus() throws {
        // Run with TEST_RUNNER_KEPTORA_STORE_SCREENSHOTS=1.
        guard ProcessInfo.processInfo.environment["KEPTORA_STORE_SCREENSHOTS"] == "1" else { throw XCTSkip("Store screenshots run on request only") }
        let app = XCUIApplication()
        app.launchEnvironment["KEPTORA_UI_TESTING"] = "1"
        app.launchArguments = ["-portfolioUITesting", "-keptoraUnifiedMacUITesting", "-keptoraPhotosDeniedUITesting",
                               "-keptoraStoreScreenshotWindow", "-AppleLanguages", "(en)", "-Keptora.AppLanguage", "en"]
        app.launchEnvironment["KEPTORA_MAC_FIXTURE_ID"] = "StoreCorpus"
        app.launch(); app.activate()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        let scan = app.buttons["mac.archive.scanAll"]
        XCTAssertTrue(scan.waitForExistence(timeout: 15)); waitForEnabled(scan); scan.click()
        let results = app.descendants(matching: .any)["mac.archive.results.copies"].firstMatch
        XCTAssertTrue(results.waitForExistence(timeout: 120))
        Thread.sleep(forTimeInterval: 1.5)
        saveWindowShot(window, name: "01_Keptora_Home_Overview")

        let extra = openUnifiedCopies(app)
        extra.click()
        Thread.sleep(forTimeInterval: 1.0)
        saveWindowShot(window, name: "02_Keptora_Exact_Duplicates")

        let similar = app.descendants(matching: .any)["mac.archive.results.similar"].firstMatch
        if similar.waitForExistence(timeout: 5) {
            similar.click()
            let simCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mac.archive.asset.")).firstMatch
            if simCard.waitForExistence(timeout: 8) {
                simCard.rightClick()
                let compareItem = app.menuItems["Compare Group"].firstMatch
                if compareItem.waitForExistence(timeout: 5) {
                    compareItem.click()
                    _ = app.buttons["Done"].waitForExistence(timeout: 5)
                    Thread.sleep(forTimeInterval: 1.0)
                    saveWindowShot(window, name: "03_Keptora_Similar_Comparison")
                    if app.buttons["Done"].exists { app.buttons["Done"].click() }
                    else { app.typeKey(.escape, modifierFlags: []) }
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }

        let copiesLink = app.descendants(matching: .any)["mac.archive.results.copies"].firstMatch
        if copiesLink.waitForExistence(timeout: 3) { copiesLink.click() }
        let review = app.buttons["mac.archive.reviewSelection"]
        if !review.isEnabled { openUnifiedCopies(app).click() }
        review.click()
        let remove = app.buttons["mac.archive.review.remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        saveWindowShot(window, name: "04_Keptora_Safety_Plan")

        remove.click()
        confirmUnifiedRemoval(app)
        app.buttons["mac.sidebar.history"].click()
        _ = app.buttons["Restore Files"].waitForExistence(timeout: 8)
        Thread.sleep(forTimeInterval: 0.8)
        saveWindowShot(window, name: "05_Keptora_History_Restore")

        let paywallBtn = app.buttons["mac.paywall.open"].firstMatch
        XCTAssertTrue(paywallBtn.waitForExistence(timeout: 5))
        paywallBtn.click()
        _ = app.buttons["mac.paywall.dismiss"].waitForExistence(timeout: 5)
        Thread.sleep(forTimeInterval: 0.8)
        saveWindowShot(window, name: "06_Keptora_Privacy_Pro")
        app.typeKey(.escape, modifierFlags: [])
        app.terminate()
    }
    private func saveWindowShot(_ window: XCUIElement, name: String) {
        let image = window.screenshot()
        let shot = XCTAttachment(screenshot: image); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        // Also write the PNG next to the other store assets so it can be uploaded without exporting the xcresult.
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AppStore/Screenshots/Mac/Raw")
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: output.appendingPathComponent(name + ".png"))
    }

    private func launchUnifiedMacFixture(conflict: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["KEPTORA_UI_TESTING"] = "1"
        app.launchArguments = ["-portfolioUITesting", "-keptoraUnifiedMacUITesting", "-keptoraPhotosDeniedUITesting", "-AppleLanguages", "(en)", "-Keptora.AppLanguage", "system"]
        if conflict { app.launchArguments.append("-keptoraRestoreConflictUITesting") }
        app.launchEnvironment["KEPTORA_MAC_FIXTURE_ID"] = UUID().uuidString
        app.launch(); app.activate()
        XCTAssertTrue(app.windows["Keptora"].waitForExistence(timeout: 15))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Unified Mac fixture startup"; screenshot.lifetime = .keepAlways; add(screenshot)
        XCTAssertTrue(app.buttons["mac.archive.scanAll"].waitForExistence(timeout: 15))
        waitForEnabled(app.buttons["mac.archive.scanAll"])
        return app
    }
    private func waitForEnabled(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
    }
    private func waitForSelectionCount(_ expected: Int, in app: XCUIApplication) {
        let count = app.staticTexts["mac.archive.selectionCount"]
        let title = "Selected items: \(expected)"
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            count.exists && (count.label == title || count.value as? String == title)
        }, object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
    }
    private func openUnifiedCopies(_ app: XCUIApplication) -> XCUIElement {
        // Select Extra Copies only appears while the Library view shows Exact Copies.
        let segment = app.radioButtons["Exact Copies"]
        if segment.waitForExistence(timeout: 10) {
            segment.click()
        } else {
            // Narrow windows show the Library view picker as a pop-up menu.
            let menu = app.popUpButtons["mac.archive.libraryView"]
            XCTAssertTrue(menu.waitForExistence(timeout: 5)); menu.click()
            let exactCopies = app.menuItems["Exact Copies"]
            XCTAssertTrue(exactCopies.waitForExistence(timeout: 10)); exactCopies.click()
        }
        let copies = app.buttons["mac.archive.selectExtraCopies"]
        XCTAssertTrue(copies.waitForExistence(timeout: 10)); waitForEnabled(copies)
        return copies
    }
    private func confirmUnifiedRemoval(_ app: XCUIApplication) {
        let button = app.buttons["mac.archive.review.confirmRemoval"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(button.isHittable); button.click()
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !app.buttons["mac.archive.review.remove"].exists
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 15), .completed)
    }

    func testUnifiedMacScanSelectionReviewUndoAndRestore() {
        let app = launchUnifiedMacFixture()
        // Command-R and the gallery button share the production session and actual JPEG adapters.
        app.typeKey("r", modifierFlags: .command)
        let copies = openUnifiedCopies(app)
        copies.click()
        let review = app.buttons["mac.archive.reviewSelection"]
        XCTAssertTrue(review.waitForExistence(timeout: 5)); review.click()
        let exclude = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mac.archive.review.exclude.")).firstMatch
        XCTAssertTrue(exclude.waitForExistence(timeout: 5)); exclude.click()
        let undo = app.buttons["mac.archive.review.undo"]
        XCTAssertTrue(undo.isEnabled); undo.click()
        app.buttons["mac.archive.review.remove"].click()
        confirmUnifiedRemoval(app)
        app.buttons["mac.sidebar.history"].click()
        let restore = app.buttons["Restore Files"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10)); restore.click()
        XCTAssertTrue(app.staticTexts["Restored"].waitForExistence(timeout: 10))
        app.buttons["mac.sidebar.archive"].click()
        XCTAssertTrue(app.buttons["mac.archive.scanAll"].waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Unified Mac gallery after actual restore"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testUnifiedMacRestoreFailureIsVisibleAndDoesNotOverwriteOriginal() {
        let app = launchUnifiedMacFixture(conflict: true)
        app.buttons["mac.archive.scanAll"].click()
        let copies = openUnifiedCopies(app); copies.click()
        let review = app.buttons["mac.archive.reviewSelection"]
        XCTAssertTrue(review.waitForExistence(timeout: 10)); review.click()
        app.buttons["mac.archive.review.remove"].click()
        confirmUnifiedRemoval(app); app.buttons["mac.sidebar.history"].click()
        let restore = app.buttons["Restore Files"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10)); restore.click()
        XCTAssertTrue(app.staticTexts["Restore stopped because an original path is occupied or quarantine content is missing."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Restored"].exists)
    }

    func testUnifiedMacSearchDoesNotLoseSelectionOrHijackTextUndo() {
        let app = launchUnifiedMacFixture()
        let asset = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mac.archive.asset.")).firstMatch
        XCTAssertTrue(asset.waitForExistence(timeout: 10)); asset.click()
        let search = app.textFields["mac.gallery.search"]
        // Search words avoid "i", which XCUITest types incorrectly on Turkish keyboard layouts.
        search.click(); search.typeText("absent")
        XCTAssertTrue(app.buttons["mac.archive.reviewSelection"].exists)
        app.typeKey("z", modifierFlags: .command)
        XCTAssertNotEqual(search.value as? String, "absent")
        XCTAssertTrue(app.buttons["mac.archive.reviewSelection"].exists)
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(search.value as? String, "absent")
        app.typeKey("a", modifierFlags: .command); search.typeText("beach")
        app.buttons["mac.sidebar.history"].click(); app.buttons["mac.sidebar.archive"].click()
        XCTAssertEqual(search.value as? String, "beach")
        app.buttons["mac.archive.reviewSelection"].click()
        XCTAssertTrue(app.staticTexts["Review Selection"].waitForExistence(timeout: 5))
    }

    func testUnifiedMacGallerySupportsMultiStepKeyboardUndoRedo() {
        let app = launchUnifiedMacFixture()
        let assets = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mac.archive.asset."))
        XCTAssertTrue(assets.firstMatch.waitForExistence(timeout: 10)); XCTAssertGreaterThanOrEqual(assets.count, 2)
        let firstID = assets.element(boundBy: 0).identifier, secondID = assets.element(boundBy: 1).identifier
        XCTAssertNotEqual(firstID, secondID)
        app.buttons[firstID].click(); waitForSelectionCount(1, in: app)
        app.buttons[secondID].click(); waitForSelectionCount(2, in: app)
        app.typeKey("z", modifierFlags: .command); waitForSelectionCount(1, in: app)
        app.typeKey("z", modifierFlags: .command); waitForSelectionCount(0, in: app)
        XCTAssertFalse(app.buttons["mac.archive.reviewSelection"].isEnabled)
        app.typeKey("z", modifierFlags: [.command, .shift]); waitForSelectionCount(1, in: app)
        app.typeKey("z", modifierFlags: [.command, .shift]); waitForSelectionCount(2, in: app)
    }

    func testSettingsWindowOffersLanguagePurchasesAndSupport() {
        let app = launchUnifiedMacFixture()
        app.menuBarItems["Keptora"].click()
        app.menuItems["Settings…"].click()
        XCTAssertTrue(app.buttons["mac.settings.restorePurchases"].waitForExistence(timeout: 10))
        if #available(macOS 15.0, *) {
            XCTAssertTrue(app.buttons["mac.settings.redeemProCode"].exists)
        }
        XCTAssertTrue(element(withIdentifier: "mac.settings.language", in: app).exists)
        XCTAssertTrue(element(withIdentifier: "mac.settings.support", in: app).exists)
        XCTAssertTrue(app.buttons["mac.settings.exportDiagnostics"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Mac Settings"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    private func element(withIdentifier identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    private func firstElement(withIdentifierPrefix prefix: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .firstMatch
    }

}
