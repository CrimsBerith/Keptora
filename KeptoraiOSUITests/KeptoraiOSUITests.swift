import XCTest

@MainActor
final class KeptoraiOSUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }
    override func tearDownWithError() throws {
        guard (testRun?.failureCount ?? 0) > 0 else { return }
        // XCTest tears down on the main thread.
        let description = MainActor.assumeIsolated { XCUIApplication().debugDescription }
        let hierarchy = XCTAttachment(string: description)
        hierarchy.name = "Failed iPhone app hierarchy"; hierarchy.lifetime = .keepAlways; add(hierarchy)
    }

    func testAccessibilityAuditLibraryAndRemovalReview() throws {
        try requireAccessibilityAudit()
        continueAfterFailure = true
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        try audit(app)
        let photo = app.buttons["archive.asset.ui-photo-copy"]
        reveal(photo, in: app)
        photo.tap()
        app.buttons["archive.reviewSelection"].tap()
        XCTAssertTrue(app.buttons["archive.review.remove"].waitForExistence(timeout: 5))
        try audit(app)
    }

    func testAccessibilityAuditHistorySettingsAndPro() throws {
        try requireAccessibilityAudit()
        continueAfterFailure = true
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        app.tabBars.buttons.element(boundBy: 2).tap()
        XCTAssertTrue(app.descendants(matching: .any)["ios.page.history"].waitForExistence(timeout: 5))
        try audit(app)
        app.tabBars.buttons.element(boundBy: 0).tap()
        app.buttons["ios.library.options"].tap()
        app.buttons["ios.library.settings"].tap()
        XCTAssertTrue(app.buttons["ios.settings.close"].waitForExistence(timeout: 5))
        try audit(app)
        app.buttons["ios.settings.showPaywall"].tap()
        XCTAssertTrue(app.buttons["ios.paywall.close"].waitForExistence(timeout: 5))
        try audit(app)
    }

    func testProOfferCodeEntryIsAvailableFromSettingsAndPaywall() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        app.buttons["ios.library.options"].tap()
        app.buttons["ios.library.settings"].tap()
        XCTAssertTrue(app.buttons["ios.settings.redeemProCode"].waitForExistence(timeout: 5))
        app.buttons["ios.settings.showPaywall"].tap()
        XCTAssertTrue(app.buttons["ios.paywall.redeemCode"].waitForExistence(timeout: 5))
        let purchase = app.buttons["ios.paywall.purchase"]
        XCTAssertTrue(purchase.waitForExistence(timeout: 8))
        let deadline = Date().addingTimeInterval(8)
        while !purchase.isEnabled && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(purchase.isEnabled, "StoreKit lifetime product must load and enable purchase CTA")
    }

    private func audit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit { issue in
            guard let element = issue.element else {
                // Ignore system/framework internal elements without accessible element reference
                return true
            }
            if issue.compactDescription.contains("Dynamic Type") && issue.detailedDescription.contains("SwiftUI.AccessibilityNode") {
                return true
            }
            print("AXISSUE_DETAIL: \(issue.compactDescription) -> \(issue.detailedDescription) | \(element.debugDescription)")
            return false
        }
    }

    private func requireAccessibilityAudit() throws {
        guard ProcessInfo.processInfo.environment["KEPTORA_ACCESSIBILITY_AUDIT"] == "1" else {
            throw XCTSkip("Full accessibility diagnostics: run with TEST_RUNNER_KEPTORA_ACCESSIBILITY_AUDIT=1")
        }
    }

    func testProtectedPhotoRequiresExplicitUnprotectBeforeSelection() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let photo = app.buttons["archive.asset.ui-photo-copy"]
        reveal(photo, in: app)
        photo.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Protect Photo"].waitForExistence(timeout: 5))
        app.buttons["Protect Photo"].tap()
        photo.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(!app.buttons["archive.reviewSelection"].exists || !app.buttons["archive.reviewSelection"].isEnabled)
        photo.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Unprotect and Select"].waitForExistence(timeout: 5))
        app.buttons["Unprotect and Select"].tap()
        XCTAssertTrue(app.buttons["archive.reviewSelection"].isEnabled)
        app.buttons["archive.undoSelection"].tap()
        XCTAssertTrue(!app.buttons["archive.reviewSelection"].exists || !app.buttons["archive.reviewSelection"].isEnabled)
    }

    private func launch(
        arguments: [String] = [],
        language: String = "en",
        locale: String = "en_US"
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["KEPTORA_UI_TESTING"] = "1"
        app.launchArguments += arguments + [
            "-AppleLanguages", "(\(language))",
            "-AppleLocale", locale,
            "-hasSeenMobileOnboarding", "YES", "-Keptora.SourceSetup.iOS.v1", "YES", "-Keptora.AppLanguage", "system",
            "-Keptora.ScanSources.Excluded.iOS.v1", "()", "-Keptora.ManualSelection.unified.iOS", "()", "-keptoraHideTips"
        ]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["ios.page.archive"].waitForExistence(timeout: 10))
        return app
    }


    private func reveal(_ element: XCUIElement, in app: XCUIApplication, scrollDown: Bool = false) {
        for _ in 0..<10 {
            var viewport = app.frame
            if let navigation = app.navigationBars.allElementsBoundByIndex.last {
                viewport.origin.y = max(viewport.minY, navigation.frame.maxY)
                viewport.size.height = app.frame.maxY - viewport.minY
            }
            var hasModalFooter = false
            // Only the frontmost sheet limits its content. The gallery's bar
            // remains in the AX tree underneath a review sheet.
            for id in ["archive.review.actions", "ios.sourceSetup.actions", "archive.selectionBar"] {
                let footer = app.descendants(matching: .any)[id].firstMatch
                if footer.exists, footer.frame.height > 0 {
                    viewport.size.height = max(1, min(viewport.maxY, footer.frame.minY) - viewport.minY)
                    hasModalFooter = id != "archive.selectionBar"
                    break
                }
            }
            if !hasModalFooter, app.tabBars.firstMatch.exists {
                viewport.size.height = max(1, min(viewport.maxY, app.tabBars.firstMatch.frame.minY) - viewport.minY)
            }
            var down = scrollDown
            if element.exists {
                if element.isHittable && viewport.contains(element.frame) { break }
                if element.frame.minY < viewport.minY { down = true }
                else if element.frame.maxY > viewport.maxY { down = false }
            }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX, dy: viewport.minY + viewport.height * (down ? 0.2 : 0.8)))
            let end = origin.withOffset(CGVector(dx: viewport.midX, dy: viewport.minY + viewport.height * (down ? 0.8 : 0.2)))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        XCTAssertTrue(element.isHittable)
    }
    /// The Photos prompt follows the simulator's language, not the app's launch language.
    private static let fullAccessLabels = ["Allow Full Access", "Tam Erişime İzin Ver", "Vollzugriff erlauben", "Autoriser l’accès complet"]

    /// Taps the full-access button of a Photos prompt, by label or by meaning; never "Limit"/"Don't".
    @discardableResult
    private static func tapFullAccess(in alert: XCUIElement) -> Bool {
        if let allow = fullAccessLabels.lazy.map({ alert.buttons[$0].firstMatch }).first(where: \.exists) { allow.tap(); return true }
        let full = alert.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'full' OR label CONTAINS[c] 'tam' OR label CONTAINS[c] 'voll' OR label CONTAINS[c] 'complet' OR label CONTAINS[c] 'all photos' OR label CONTAINS[c] 'tüm'")).firstMatch
        if full.exists { full.tap(); return true }
        return false
    }

    /// Taps "Allow Full Access" on the system Photos prompt if it appears before `ready` exists.
    private func allowPhotosAccessIfPrompted(until ready: XCUIElement, timeout: TimeInterval = 20) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !ready.exists {
            if let allow = Self.fullAccessLabels.lazy.map({ springboard.buttons[$0].firstMatch }).first(where: \.exists) {
                allow.tap()
                return
            }
            // Newer iOS releases reword the prompt; pick its full-access button by meaning, never "Limit"/"Don't".
            let alert = springboard.alerts.firstMatch
            if alert.exists {
                if Self.tapFullAccess(in: alert) { return }
            }
            _ = ready.waitForExistence(timeout: 1)
        }
    }
    private func connectRealPhotos(_ app: XCUIApplication) throws {
        // The prompt can arrive after the polling window. XCTest then answers it with its default
        // handler, which taps "Don't Allow"; this monitor grants full access instead.
        let monitor = addUIInterruptionMonitor(withDescription: "Photos access") { Self.tapFullAccess(in: $0) }
        defer { removeUIInterruptionMonitor(monitor) }
        let listed = app.staticTexts["archive.visibleCount"]
        // A tap that lands while the app is still finishing launch can be ignored; try again.
        for _ in 0..<3 where !listed.exists {
            let open = app.buttons["library.source.photos"]
            if open.exists && open.isHittable { open.tap() }
            allowPhotosAccessIfPrompted(until: listed, timeout: 20)
        }
        guard listed.waitForExistence(timeout: 20) else {
            throw XCTSkip("Grant Photos access before running the real-media integration test.")
        }
    }
    func testGrantPhotosAccessForRealMedia() throws {
        let app = launch()
        try connectRealPhotos(app)
        // The catalogue loads after access is granted; the button enables once items are listed.
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label CONTAINS ': 0 ')"), object: app.staticTexts["archive.visibleCount"])
        guard XCTWaiter.wait(for: [loaded], timeout: 20) == .completed else {
            throw XCTSkip("Imported simulator photos must be present for real-media test.")
        }
    }

    private func assertTouchTarget(_ button: XCUIElement, in app: XCUIApplication, minimumHeight: CGFloat = 44,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(button.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(button.isHittable, file: file, line: line)
        XCTAssertGreaterThanOrEqual(button.frame.width, 43.99, file: file, line: line)
        XCTAssertGreaterThanOrEqual(button.frame.height, minimumHeight - 0.01, file: file, line: line)
        XCTAssertTrue(app.frame.contains(button.frame), "Action must remain inside the screen", file: file, line: line)
    }

    func testSelectionActionsHaveAccessibleTargetsAndDoNotOverlap() {
        // Launches the app twice (standard and accessibility text sizes); CI simulators need more than 2 minutes.
        executionTimeAllowance = 300
        for accessibleText in [false, true] {
            var arguments = ["-keptoraComprehensiveUITesting"]
            if accessibleText { arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
            let app = launch(arguments: arguments, language: accessibleText ? "tr" : "en", locale: accessibleText ? "tr_TR" : "en_US")
            let scan = app.buttons["archive.scanAll"]
            reveal(scan, in: app, scrollDown: true)
            // After a finished scan, "Scan Again" is a secondary 44-pt action.
            assertTouchTarget(scan, in: app)

            let photo = app.buttons["archive.asset.ui-photo-copy"]
            reveal(photo, in: app); photo.tap()
            let undo = app.buttons["archive.undoSelection"]
            let clear = app.buttons["archive.clearSelection"]
            let review = app.buttons["archive.reviewSelection"]
            assertTouchTarget(undo, in: app)
            assertTouchTarget(clear, in: app)
            assertTouchTarget(review, in: app, minimumHeight: 52)
            XCTAssertTrue(undo.frame.intersection(clear.frame).isEmpty)
            XCTAssertGreaterThanOrEqual(review.frame.minY - max(undo.frame.maxY, clear.frame.maxY), 7)
            if accessibleText { XCTAssertGreaterThanOrEqual(clear.frame.minY - undo.frame.maxY, 7) }
            let galleryAttachment = XCTAttachment(screenshot: app.screenshot())
            galleryAttachment.name = accessibleText ? "Selection actions — Turkish accessibility text" : "Selection actions — standard text"
            galleryAttachment.lifetime = .keepAlways; add(galleryAttachment)

            review.tap()
            let exclude = app.buttons["archive.review.exclude.ui-photo-copy"]
            reveal(exclude, in: app)
            assertTouchTarget(exclude, in: app)
            assertTouchTarget(app.buttons["archive.review.remove"], in: app, minimumHeight: 52)
            let reviewAttachment = XCTAttachment(screenshot: app.screenshot())
            reviewAttachment.name = accessibleText ? "Final review — Turkish accessibility text" : "Final review — standard text"
            reviewAttachment.lifetime = .keepAlways; add(reviewAttachment)
            app.terminate()
        }
    }

    func testStartupSetupCanContinueWithDeniedPhotosAndConnectFiles() {
        let app = XCUIApplication()
        app.launchEnvironment["KEPTORA_UI_TESTING"] = "1"
        app.launchArguments = ["-keptoraHideTips", "-keptoraPhotosDeniedUITesting", "-keptoraResetSourceSetupUITesting", "-hasSeenMobileOnboarding", "YES",
            "-AppleLanguages", "(en)", "-Keptora.AppLanguage", "system"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connect your library"].waitForExistence(timeout: 10))
        let setup = app.descendants(matching: .any)["ios.sourceSetup"].firstMatch
        let settings = setup.buttons["ios.library.openSettings"]
        for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
        XCTAssertTrue(settings.isHittable)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Startup source access — denied Photos"
        attachment.lifetime = .keepAlways; add(attachment)
        let files = setup.buttons["library.source.files"]
        reveal(files, in: app)
        XCTAssertTrue(files.isHittable)
        app.buttons["ios.sourceSetup.continue"].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !app.buttons["ios.sourceSetup.continue"].exists
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
        XCTAssertTrue(app.descendants(matching: .any)["ios.page.archive"].waitForExistence(timeout: 5))
        let options = app.buttons["ios.library.options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        // iOS 18 simulators cannot AX-scroll navigation bar items into view; tap the visible center directly.
        options.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let sourcesItem = app.buttons["Sources"].firstMatch
        XCTAssertTrue(sourcesItem.waitForExistence(timeout: 5)); sourcesItem.tap()
        XCTAssertTrue(app.buttons["library.source.files"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments.removeAll { $0 == "-keptoraResetSourceSetupUITesting" }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["ios.page.archive"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["ios.sourceSetup.continue"].waitForExistence(timeout: 1))
    }

    func testTouchAndHoldShowsLargerPreviewAndSelects() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let item = app.buttons["archive.asset.ui-photo-copy"]
        reveal(item, in: app)
        let select = app.buttons["Select"].firstMatch
        // Slow CI simulators sometimes miss the first long press; press once more before failing.
        for _ in 0..<2 where !select.exists {
            item.press(forDuration: 2.0)
            _ = select.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(select.exists)
        XCTAssertTrue(app.buttons["Protect Photo"].exists)
        saveScreenshot(app, name: "Touch and hold preview")
        select.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].waitForExistence(timeout: 5))
    }


    // These helpers fail the calling test when a control is missing, so a renamed identifier cannot turn the
    // filter assertions that follow into checks against the unfiltered library.
    private func openFilters(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let filtersButton = app.buttons["archive.filtersButton"]
        guard filtersButton.waitForExistence(timeout: 5) else {
            XCTFail("The Filters button did not appear.", file: file, line: line)
            return
        }
        filtersButton.tap()
    }

    private func applyFilters(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let done = app.buttons["archive.filterSheet.done"]
        guard done.waitForExistence(timeout: 3) else {
            XCTFail("The filter sheet's Done button did not appear.", file: file, line: line)
            return
        }
        done.tap()
    }

    private func selectFindingFilter(_ mode: String, in app: XCUIApplication,
                                     file: StaticString = #filePath, line: UInt = #line) {
        openFilters(in: app, file: file, line: line)
        let finding = app.buttons["archive.finding." + mode]
        if finding.waitForExistence(timeout: 3) {
            finding.tap()
        } else {
            XCTFail("The finding filter \"\(mode)\" did not appear.", file: file, line: line)
        }
        applyFilters(in: app, file: file, line: line)
    }

    private func selectMediaTypeFilter(_ media: String, in app: XCUIApplication,
                                       file: StaticString = #filePath, line: UInt = #line) {
        openFilters(in: app, file: file, line: line)
        let seg = app.segmentedControls.buttons[media]
        if seg.waitForExistence(timeout: 3) {
            seg.tap()
        } else {
            XCTFail("The media type filter \"\(media)\" did not appear.", file: file, line: line)
        }
        applyFilters(in: app, file: file, line: line)
    }

    func testSelectAllAppearsOnlyForNarrowedLists() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        XCTAssertFalse(app.buttons["archive.selectAll"].exists, "The whole library has no one-tap select-all")
        selectFindingFilter("copies", in: app)
        XCTAssertFalse(app.buttons["archive.selectAll"].exists, "Finding views use their own safe batch actions")
        selectFindingFilter("all", in: app)
        selectMediaTypeFilter("Photos", in: app)
        let selectAll = app.buttons["archive.selectAll"]
        reveal(selectAll, in: app, scrollDown: true)
        XCTAssertTrue(selectAll.isEnabled)
    }

    func testFirstScreenShowsPhotos() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let firstPhoto = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "archive.asset.")).firstMatch
        XCTAssertTrue(firstPhoto.waitForExistence(timeout: 10))
        saveScreenshot(app, name: "First screen")
        // Plan target: photos start in the upper half of the screen, not below the fold.
        XCTAssertLessThanOrEqual(firstPhoto.frame.minY, app.frame.height * 0.55, "First photo starts at \(firstPhoto.frame.minY) pt")
        XCTAssertTrue(firstPhoto.isHittable)
    }

    func testFirstUseTipsAppearOneAtATime() {
        let app = XCUIApplication()
        app.launchEnvironment["KEPTORA_UI_TESTING"] = "1"
        let base = ["-keptoraComprehensiveUITesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                    "-hasSeenMobileOnboarding", "YES", "-Keptora.SourceSetup.iOS.v1", "YES", "-Keptora.AppLanguage", "system"]
        app.launchArguments = base + ["-keptoraResetTips"]
        app.launch()
        let previewTip = app.staticTexts["See a photo larger"]
        XCTAssertTrue(previewTip.waitForExistence(timeout: 10), "The preview tip replaces the permanent helper line")
        XCTAssertFalse(app.staticTexts["Undo any step"].exists, "Only one tip at a time")
        saveScreenshot(app, name: "First-use tip")
        // The first selection retires the preview tip and makes the undo tip eligible.
        let photo = app.buttons["archive.asset.ui-photo-copy"]
        reveal(photo, in: app); photo.tap()
        XCTAssertTrue(previewTip.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Undo any step"].waitForExistence(timeout: 5))
        saveScreenshot(app, name: "Undo tip")
        app.terminate()
        app.launchArguments = base
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["ios.page.archive"].waitForExistence(timeout: 10))
        XCTAssertFalse(previewTip.waitForExistence(timeout: 3), "A retired tip does not come back")
    }

    func testManualArchiveSelectionRetainsItemsWhenFiltering() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let item = app.buttons["archive.asset.ui-photo-keeper"]
        for _ in 0..<8 where !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.isHittable); item.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].waitForExistence(timeout: 3))
        selectMediaTypeFilter("Videos", in: app)
        XCTAssertTrue(app.staticTexts["1 selected outside this view"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["archive.reviewSelection"].isHittable)
        app.buttons["archive.reviewSelection"].tap()
        // The selected-items list sits below the summary; lists only expose rows that are on screen.
        reveal(app.staticTexts["Portrait Original.heic"], in: app)
        app.buttons["Close"].tap()
    }

    func testSourceCheckboxesPreserveManualSelectionAndPersist() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let item = app.buttons["archive.asset.ui-photo-keeper"]
        for _ in 0..<8 where !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.isHittable); item.tap()
        let sources = app.buttons["archive.sourcesSummary"]
        for _ in 0..<10 where !sources.isHittable { app.swipeDown() }
        sources.tap()
        let source = app.buttons["sources.source.ui-test"]
        for _ in 0..<10 where !source.isHittable { app.swipeDown() }
        XCTAssertTrue(source.isHittable)
        XCTAssertEqual(source.value as? String, "Selected")
        source.tap()
        XCTAssertEqual(source.value as? String, "Not selected")
        XCTAssertTrue(app.staticTexts["sources.emptySelection"].waitForExistence(timeout: 3))
        app.buttons["Done"].firstMatch.tap()
        XCTAssertFalse(app.buttons["archive.scanAll"].isEnabled)
        XCTAssertTrue(app.staticTexts["1 selected outside this view"].exists)
        app.buttons["archive.reviewSelection"].tap()
        // The selected-items list sits below the summary; lists only expose rows that are on screen.
        reveal(app.staticTexts["Portrait Original.heic"], in: app)
        app.buttons["Close"].tap()
        app.terminate()
        if let index = app.launchArguments.firstIndex(of: "-Keptora.ScanSources.Excluded.iOS.v1") {
            app.launchArguments.removeSubrange(index...index + 1)
        }
        app.launch()
        XCTAssertTrue(app.buttons["archive.sourcesSummary"].waitForExistence(timeout: 10))
        app.buttons["archive.sourcesSummary"].tap()
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "Not selected")
        app.buttons["sources.selectAll"].tap()
        XCTAssertEqual(source.value as? String, "Selected")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["archive.scanAll"].isEnabled)
    }


    func testVerySimilarKeeperAndSelectOthersWorkInsideGallery() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        selectFindingFilter("verySimilar", in: app)
        let keep = app.buttons["archive.keep.ui-similar-photo-b"]
        reveal(keep, in: app); keep.tap()
        reveal(app.staticTexts["Chosen by You"].firstMatch, in: app)
        let others = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "archive.others.")).firstMatch
        reveal(others, in: app); others.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].waitForExistence(timeout: 5))
        XCTAssertFalse(others.isEnabled)
        XCTAssertEqual(app.buttons["archive.asset.ui-similar-photo-b"].value as? String, "Not selected")
        XCTAssertFalse(app.buttons["Compare Group"].exists)
        app.buttons["archive.undoSelection"].tap()
        // Undo steps back one change at a time: the selection is gone, the keeper choice remains.
        XCTAssertTrue(app.staticTexts["Selected items: 0"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["archive.reviewSelection"].isEnabled)
        XCTAssertTrue(others.isEnabled)
        app.buttons["archive.undoSelection"].tap()
        let barGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["archive.reviewSelection"])
        XCTAssertEqual(XCTWaiter().wait(for: [barGone], timeout: 3), .completed)
    }

    func testPhotoTapSelectsWithoutMagnifierAndCanBeUndone() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let item = app.buttons["archive.asset.ui-photo-copy"]
        reveal(item, in: app); item.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Close Preview"].exists)
        XCTAssertFalse(app.buttons["archive.preview.ui-photo-copy"].exists)
        reveal(item, in: app); item.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 0"].waitForExistence(timeout: 5))
        app.buttons["archive.undoSelection"].tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].exists)
    }

    func testBulkCopySelectionUsesVisiblePhotoFilterAndCanBeUndone() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        selectMediaTypeFilter("Photos", in: app)
        selectFindingFilter("copies", in: app)
        let select = app.buttons["archive.selectExtraCopies"]
        reveal(select, in: app, scrollDown: true)
        XCTAssertTrue(select.isEnabled)
        XCTAssertEqual(select.label, "Select Extra Copies (1)")
        select.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].waitForExistence(timeout: 5))
        XCTAssertEqual(select.label, "Extra Copies Selected"); XCTAssertFalse(select.isEnabled)
        app.buttons["archive.undoSelection"].tap()
        XCTAssertFalse(app.buttons["archive.reviewSelection"].exists)
        XCTAssertTrue(select.isEnabled)
    }

    func testCombinedGroupsPreserveSelectionWhenReturningToAllItems() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        selectFindingFilter("copies", in: app)
        let item = app.buttons["archive.asset.ui-photo-keeper"]
        for _ in 0..<8 where !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.isHittable); item.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].waitForExistence(timeout: 3))
        selectFindingFilter("all", in: app)
        XCTAssertTrue(app.staticTexts["Selected items: 1"].exists)
    }

    func testScanAllSourcesFindsCopiesInRealSimulatorPhotos() throws {
        let app = launch()
        try connectRealPhotos(app)
        let photosListed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label CONTAINS ': 0 ')"), object: app.staticTexts["archive.visibleCount"])
        guard XCTWaiter.wait(for: [photosListed], timeout: 15) == .completed else {
            throw XCTSkip("Imported simulator photos must be present for real-media test.")
        }
        let scan = app.buttons["archive.scanAll"]
        XCTAssertTrue(scan.waitForExistence(timeout: 15)); scan.tap()
        XCTAssertTrue(scan.waitForExistence(timeout: 120), "Scan and both similarity passes must finish")
        let selectAll = app.buttons["archive.results.selectAllSuggestions"]
        if selectAll.waitForExistence(timeout: 10) {
            XCTAssertFalse(app.buttons["archive.selectExtraCopies"].exists)
            XCTAssertFalse(app.buttons["archive.selectSimilarPhotos"].exists)
            selectAll.tap()
        } else {
            XCTAssertTrue(app.staticTexts["archive.results.allSuggestionsSelected"].waitForExistence(timeout: 5),
                          "Only completed selections should hide the combined recommendation action")
        }
        XCTAssertTrue(app.buttons["archive.reviewSelection"].waitForExistence(timeout: 5))
        selectFindingFilter("copies", in: app)
        let exact = app.staticTexts["Exact Copies"].firstMatch
        for _ in 0..<6 where !exact.isHittable { app.swipeUp() }
        XCTAssertTrue(exact.exists, "The imported corpus includes two distinct copies of identical JPEG bytes")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Unified scan — real simulator Photos results"
        attachment.lifetime = .keepAlways; add(attachment)
    }


    func testCaptureCurrentPhotoLibraryScreens() throws {
        let app = launch()
        try connectRealPhotos(app)
        let photosListed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label CONTAINS ': 0 ')"), object: app.staticTexts["archive.visibleCount"])
        guard XCTWaiter.wait(for: [photosListed], timeout: 15) == .completed else {
            throw XCTSkip("Imported simulator photos must be visible to capture library screens.")
        }
        let photos = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "archive.asset."))
        let firstPhoto = photos.firstMatch
        reveal(firstPhoto, in: app)
        assertTouchTarget(firstPhoto, in: app)
        XCTAssertEqual(firstPhoto.frame.width, firstPhoto.frame.height, accuracy: 1,
                       "Landscape originals must not expand square gallery cells")
        let firstRow = photos.allElementsBoundByIndex.filter {
            $0.exists && abs($0.frame.minY - firstPhoto.frame.minY) < 1
        }
        for (index, photo) in firstRow.enumerated() {
            XCTAssertTrue(app.frame.contains(photo.frame), "Photo controls must stay inside the screen")
            for other in firstRow.dropFirst(index + 1) {
                XCTAssertTrue(photo.frame.intersection(other.frame).isEmpty, "Neighboring photo controls must not overlap")
            }
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Current Library — tap selection and visible group actions"
        attachment.lifetime = .keepAlways; add(attachment)
        app.tabBars.buttons.element(boundBy: 1).tap()
        let hub = XCTAttachment(screenshot: app.screenshot())
        hub.name = "Current Cleanup Collections"; hub.lifetime = .keepAlways; add(hub)
    }

    func testLaunchShowsKeptoraLibrary() {
        // Keep the welcome screen even when an earlier test granted real Photos access.
        let app = launch(arguments: ["-keptoraPhotosDeniedUITesting"])
        let photosSource = app.buttons["library.source.photos"]
        XCTAssertTrue(photosSource.waitForExistence(timeout: 8))
        XCTAssertTrue(photosSource.isHittable)
        XCTAssertEqual(app.tabBars.buttons.count, 3)
        XCTAssertTrue(app.tabBars.buttons.element(boundBy: 1).isHittable)
        XCTAssertTrue(app.tabBars.buttons.element(boundBy: 2).isHittable)
    }


    func testVideoSelectionUsesSameGalleryAndBasket() {
        let app = launch(arguments: ["-keptoraVideoReviewUITesting"])
        selectMediaTypeFilter("Videos", in: app)
        let copy = app.buttons["archive.asset.ui-exact-copy"]
        reveal(copy, in: app); copy.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].waitForExistence(timeout: 3))
        app.buttons["archive.clearSelection"].tap()
        XCTAssertTrue(app.staticTexts["Selected items: 0"].exists)
        app.buttons["archive.undoSelection"].tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].exists)
        app.buttons["archive.reviewSelection"].tap()
        XCTAssertTrue(app.buttons["archive.review.remove"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
    }

    func testSettingsPresentsPaywallOnTopAndBothCanClose() {
        // Keep the welcome screen even when an earlier test granted real Photos access.
        let app = launch(arguments: ["-keptoraPhotosDeniedUITesting"])

        let settings = app.buttons["ios.library.settings"]
        app.buttons["ios.library.options"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(app.buttons["ios.settings.close"].waitForExistence(timeout: 5))

        let showPaywall = app.buttons["ios.settings.showPaywall"]
        XCTAssertTrue(showPaywall.waitForExistence(timeout: 5))
        showPaywall.tap()
        XCTAssertTrue(app.buttons["ios.paywall.close"].waitForExistence(timeout: 5))

        // Closing the paywall returns to Settings, which then closes to the library.
        app.buttons["ios.paywall.close"].tap()
        XCTAssertTrue(app.buttons["ios.settings.close"].waitForExistence(timeout: 5))
        app.buttons["ios.settings.close"].tap()
        XCTAssertTrue(app.buttons["library.source.photos"].waitForExistence(timeout: 5))
    }

    func testDeniedPhotosPermissionHelpCanOpenRepeatedly() {
        let app = launch(arguments: ["-keptoraPhotosDeniedUITesting"])

        let photos = app.buttons["library.source.photos"]
        photos.tap()
        XCTAssertTrue(app.alerts["Photos Access Needed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ios.photosPermission.openSettings"].exists)
        app.buttons["ios.photosPermission.notNow"].firstMatch.tap()
        XCTAssertFalse(app.alerts["Photos Access Needed"].waitForExistence(timeout: 1))

        photos.tap()
        XCTAssertTrue(app.alerts["Photos Access Needed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ios.photosPermission.openSettings"].exists)
        app.buttons["ios.photosPermission.notNow"].firstMatch.tap()
    }

    func testFilesPickerOpensAndCanBeCancelled() {
        // Keep the welcome screen even when an earlier test granted real Photos access.
        let app = launch(arguments: ["-keptoraPhotosDeniedUITesting"])
        app.buttons["library.source.files"].tap()

        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        cancel.tap()
        XCTAssertTrue(app.buttons["library.source.files"].waitForExistence(timeout: 5))
    }


    func testExactPhotoSelectionAndFinalReviewCanBeCancelled() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let copy = app.buttons["archive.asset.ui-photo-copy"]
        reveal(copy, in: app); copy.tap()
        app.buttons["archive.reviewSelection"].tap()
        XCTAssertTrue(app.staticTexts["Portrait Copy.heic"].waitForExistence(timeout: 5))
        app.buttons["archive.review.remove"].tap()
        XCTAssertTrue(app.alerts["Remove selected items?"].waitForExistence(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Portrait Copy.heic"].exists)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].exists)
    }

    func testFinalReviewRemovalCanBeUndoneEvenWhenEmpty() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let copy = app.buttons["archive.asset.ui-photo-copy"]
        reveal(copy, in: app); copy.tap()
        app.buttons["archive.reviewSelection"].tap()
        let exclude = app.buttons["archive.review.exclude.ui-photo-copy"]
        reveal(exclude, in: app); exclude.tap()
        XCTAssertTrue(app.staticTexts["No items selected."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["archive.review.remove"].isEnabled)
        XCTAssertTrue(app.staticTexts["Selected items: 0"].exists)
        app.buttons["archive.review.undo"].tap()
        XCTAssertTrue(app.staticTexts["Portrait Copy.heic"].exists)
        XCTAssertTrue(app.buttons["archive.review.remove"].isEnabled)
        XCTAssertTrue(app.staticTexts["Selected items: 1"].exists)
        XCTAssertFalse(app.buttons["archive.review.undo"].exists)
        app.buttons["archive.review.close"].tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].exists)
    }

    func testLibraryReviewAndHistoryTabsShowFixtureContent() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        XCTAssertTrue(app.descendants(matching: .any)["ios.page.archive"].exists)

        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["cleanup.collection.Duplicates & Similar Photos"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["cleanup.comparisons"].exists)

        app.tabBars.buttons.element(boundBy: 2).tap()
        XCTAssertTrue(app.descendants(matching: .any)["ios.page.history"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["ios.history.entry.00000000-0000-0000-0000-000000000101"].exists)
        XCTAssertTrue(app.staticTexts["Photos Recently Deleted"].exists)
        XCTAssertTrue(app.staticTexts["Recovery Folder"].waitForExistence(timeout: 3))
    }

    func testRemovingOneFilterPreservesOtherFiltersAndSelection() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let copy = app.buttons["archive.asset.ui-photo-copy"]
        reveal(copy, in: app); copy.tap()
        selectFindingFilter("copies", in: app)
        selectMediaTypeFilter("Photos", in: app)
        XCTAssertTrue(app.buttons["archive.filter.remove.media"].exists)
        XCTAssertTrue(app.buttons["archive.filter.remove.finding"].exists)
        app.buttons["archive.filter.remove.finding"].tap()
        XCTAssertFalse(app.buttons["archive.filter.remove.finding"].exists)
        XCTAssertTrue(app.buttons["archive.filter.remove.media"].exists)
        XCTAssertTrue(app.staticTexts["Selected items: 1"].exists)
        let similar = app.buttons["archive.asset.ui-similar-photo-a"]
        reveal(similar, in: app)
        XCTAssertTrue(similar.exists, "Removing the finding filter restores other photos")
        XCTAssertFalse(app.buttons["archive.asset.ui-exact-copy"].exists, "The Photos filter is preserved")
    }

    func testPrimaryTabLabelsAreLocalizedInFourLanguages() {
        let expectations: [(String, String, String, String, String)] = [
            ("en", "en_US", "Photo Library", "Suggestions", "History"),
            ("tr", "tr_TR", "Arşiv", "Öneriler", "Geçmiş"),
            ("de", "de_DE", "Mediathek", "Vorschläge", "Verlauf"),
            ("fr", "fr_FR", "Photothèque", "Suggestions", "Historique")
        ]

        for (language, locale, library, review, history) in expectations {
            let app = launch(language: language, locale: locale)
            XCTAssertTrue(app.tabBars.buttons[library].exists)
            XCTAssertTrue(app.tabBars.buttons[review].exists)
            XCTAssertTrue(app.tabBars.buttons[history].exists)
            app.terminate()
        }
    }


    func testSeededGalleryStressUI() {
        let app = launch(arguments: ["-keptoraThousandsStressUITesting"])
        XCTAssertTrue(app.staticTexts["archive.visibleCount"].waitForExistence(timeout: 10))
        for _ in 0..<4 {
            app.swipeUp()
            app.swipeDown()
        }
        selectFindingFilter("copies", in: app)
        saveScreenshot(app, name: "Stress — copies together in one gallery")
        selectMediaTypeFilter("Videos", in: app)
        saveScreenshot(app, name: "Stress — video copies in shared gallery")
        selectMediaTypeFilter("Photos", in: app)
        saveScreenshot(app, name: "Stress — photo copies in shared gallery")
    }

    func testGalleryRemainsInteractiveDuringSyntheticScan() {
        let app = launch(arguments: ["-keptoraSyntheticScanUITesting"])
        let scanStatus = app.staticTexts["archive.scanStatus"]
        XCTAssertTrue(scanStatus.waitForExistence(timeout: 5), "Synthetic scan fixture must remain active during interaction")
        let scanProgress = app.progressIndicators["archive.scanProgress"]
        XCTAssertTrue(scanProgress.waitForExistence(timeout: 5), "Synthetic scan progress must be accessible")
        let initialProgress = scanProgress.value as? String
        XCTAssertNotNil(initialProgress)
        let progressChanged = expectation(
            for: NSPredicate(format: "value != %@", initialProgress ?? ""),
            evaluatedWith: scanProgress
        )
        wait(for: [progressChanged], timeout: 10)

        let visibleCount = app.staticTexts["archive.visibleCount"]
        XCTAssertTrue(visibleCount.waitForExistence(timeout: 5))
        let initialCount = visibleCount.label
        let catalogueChanged = expectation(
            for: NSPredicate(format: "label != %@", initialCount),
            evaluatedWith: visibleCount
        )
        wait(for: [catalogueChanged], timeout: 10)

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Synthetic\n")
        XCTAssertTrue(scanStatus.exists, "Search interaction must not finish the active synthetic scan")

        openFilters(in: app)
        let videosFilter = app.segmentedControls.buttons["Videos"]
        XCTAssertTrue(videosFilter.waitForExistence(timeout: 5))
        videosFilter.tap()
        applyFilters(in: app)
        XCTAssertTrue(scanStatus.exists, "Filter interaction must not finish the active synthetic scan")
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "archive.asset.synthetic-scan-"))
                .firstMatch.waitForExistence(timeout: 5)
        )

        app.swipeUp()
        app.swipeDown()

        let firstAsset = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "archive.asset.synthetic-scan-")
        ).firstMatch
        reveal(firstAsset, in: app)
        firstAsset.tap()
        XCTAssertTrue(app.staticTexts["Selected items: 1"].waitForExistence(timeout: 5))
        XCTAssertTrue(scanStatus.exists, "Selection interaction must not finish the active synthetic scan")

        let cancelMenu = app.buttons["Scan Options"]
        XCTAssertTrue(cancelMenu.waitForExistence(timeout: 5))
        cancelMenu.tap()
        app.buttons["Cancel Scan"].tap()
        XCTAssertTrue(scanStatus.waitForNonExistence(timeout: 5))
    }


    /// Walks the first-run path a new user takes, from introduction to removal review, with real
    /// simulator Photos. Run after uninstalling the app so onboarding and the permission prompt appear.
    func testFreshInstallWalkthrough() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-keptoraHideTips"]
        app.launch()
        let next = app.buttons["ios.onboarding.continue"]
        guard next.waitForExistence(timeout: 10) else {
            throw XCTSkip("Uninstall Keptora from the simulator first; this walkthrough needs a fresh install.")
        }
        // First launch shows one welcome screen instead of a three-page tour.
        saveScreenshot(app, name: "Walkthrough 1 — welcome")
        next.tap()
        let continueSetup = app.buttons["ios.sourceSetup.continue"]
        if continueSetup.waitForExistence(timeout: 10) {
            // The library page behind the setup sheet has its own "library.source.photos" button;
            // use the one inside the setup sheet.
            let setup = app.descendants(matching: .any)["ios.sourceSetup"].firstMatch
            let photosButton = setup.buttons["library.source.photos"].firstMatch
            // The system Photos prompt can be hosted outside SpringBoard; let XCTest's interruption
            // handling pick its full-access button too.
            let monitor = addUIInterruptionMonitor(withDescription: "Photos access") { alert in
                let full = alert.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'full' OR label CONTAINS[c] 'tam' OR label CONTAINS[c] 'voll' OR label CONTAINS[c] 'complet'")).firstMatch
                guard full.exists else { return false }
                full.tap(); return true
            }
            defer { removeUIInterruptionMonitor(monitor) }
            if photosButton.waitForExistence(timeout: 5) {
                photosButton.tap()
            }
            // Photos is connected once its card is replaced by the scan-sources summary.
            let connected = setup.staticTexts["sources.summary"].firstMatch
            allowPhotosAccessIfPrompted(until: connected, timeout: 15)
            // A harmless tap on the title gives the interruption monitor a chance to run.
            let title = app.staticTexts["Connect your library"]
            if !connected.exists && title.exists { title.tap() }
            _ = connected.waitForExistence(timeout: 10)
            saveScreenshot(app, name: "Walkthrough 4 — source setup")
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: continueSetup)
            _ = XCTWaiter.wait(for: [enabled], timeout: 20)
            saveScreenshot(app, name: "Walkthrough 5 — source setup after access")
            continueSetup.tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["ios.page.archive"].waitForExistence(timeout: 10))
        saveScreenshot(app, name: "Walkthrough 6 — library")
        // The first scan starts by itself after source setup; no extra tap is needed.
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.staticTexts["Scan complete. Choose what to keep."].exists }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 90), .completed)
        saveScreenshot(app, name: "Walkthrough 7 — scan finished")
        let copies = app.buttons["archive.results.copies"]
        // The copy and review steps need a library with exact copies (see
        // Scripts/generate_ios_simulator_photos.swift); a stock simulator library has none.
        guard copies.waitForExistence(timeout: 5) else {
            XCTAssertTrue(app.staticTexts["No copies or similar photos found."].exists)
            return
        }
        reveal(copies, in: app, scrollDown: true); copies.tap()
        saveScreenshot(app, name: "Walkthrough 8 — exact copies")
        let extra = app.buttons["archive.selectExtraCopies"]
        if extra.waitForExistence(timeout: 5) { reveal(extra, in: app); extra.tap() }
        saveScreenshot(app, name: "Walkthrough 9 — selection")
        let review = app.buttons["archive.reviewSelection"]
        if review.waitForExistence(timeout: 5) && review.isEnabled {
            review.tap()
            saveScreenshot(app, name: "Walkthrough 10 — final review")
            app.buttons["archive.review.close"].tap()
        }
        app.tabBars.buttons.element(boundBy: 1).tap()
        saveScreenshot(app, name: "Walkthrough 11 — suggestions")
    }

    /// Counts the buttons and text a person sees on each main screen (Turkish fixture) and
    /// lists the visible text, so screen density and wording can be reviewed and budgeted.
    func testScreenDensityInventory() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"], language: "tr", locale: "tr_TR")
        var report = ""
        func record(_ screen: String) {
            let summary = Self.visibleInventory(app.debugDescription, screenHeight: app.frame.height)
            report += "## \(screen)\n" + summary + "\n"
            saveScreenshot(app, name: "Inventory — \(screen)")
        }
        record("Kütüphane")
        let photo = app.buttons["archive.asset.ui-photo-copy"]
        reveal(photo, in: app); photo.tap()
        record("Kütüphane, 1 seçili")
        app.buttons["archive.reviewSelection"].tap()
        _ = app.buttons["archive.review.remove"].waitForExistence(timeout: 5)
        record("Son inceleme")
        app.buttons["archive.review.close"].tap()
        let sources = app.buttons["archive.sourcesSummary"]
        reveal(sources, in: app, scrollDown: true); sources.tap()
        _ = app.buttons["sources.selectAll"].waitForExistence(timeout: 5)
        record("Kaynaklar")
        app.buttons.matching(identifier: "Done").firstMatch.exists ? app.buttons["Done"].firstMatch.tap() : app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons.element(boundBy: 1).tap()
        record("Öneriler")
        app.tabBars.buttons.element(boundBy: 2).tap()
        record("Geçmiş")
        app.tabBars.buttons.element(boundBy: 0).tap()
        let options = app.buttons["ios.library.options"].firstMatch
        options.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.buttons["ios.library.settings"].tap()
        _ = app.buttons["ios.settings.close"].waitForExistence(timeout: 5)
        record("Ayarlar")
        let attachment = XCTAttachment(string: report)
        attachment.name = "Screen density inventory"; attachment.lifetime = .keepAlways; add(attachment)
        print("INVENTORY-BEGIN\n" + report + "INVENTORY-END")
    }

    /// Parses an accessibility snapshot and returns counts plus the visible labels.
    private static func visibleInventory(_ tree: String, screenHeight: CGFloat) -> String {
        let pattern = try! NSRegularExpression(pattern: #"^\s*(Button|StaticText|Switch|SegmentedControl|TextField|SearchField), 0x[0-9a-f]+, \{\{(-?[\d.]+), (-?[\d.]+)\}, \{([\d.]+), ([\d.]+)\}\}(.*)$"#)
        var seen = Set<String>(), buttons: [String] = [], texts: [String] = []
        for line in tree.split(separator: "\n").map(String.init) {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = pattern.firstMatch(in: line, range: range) else { continue }
            func group(_ i: Int) -> String { String(line[Range(match.range(at: i), in: line)!]) }
            let y = Double(group(3)) ?? 0, w = Double(group(4)) ?? 0, h = Double(group(5)) ?? 0
            guard w > 1, h > 1, y + h > 0, y < Double(screenHeight) else { continue }
            let rest = group(6)
            var label = ""
            if let start = rest.range(of: "label: '") {
                let tail = rest[start.upperBound...]
                label = String(tail[..<(tail.range(of: "'")?.lowerBound ?? tail.endIndex)])
            }
            let key = "\(group(1))|\(group(2))|\(group(3))|\(label)"
            guard seen.insert(key).inserted else { continue }
            if group(1) == "StaticText" { if !label.isEmpty { texts.append(label) } } else { buttons.append(label.isEmpty ? "(\(group(1)))" : label) }
        }
        let words = texts.joined(separator: " ").split(whereSeparator: \.isWhitespace).count
        return "buttons: \(buttons.count) · texts: \(texts.count) · words: \(words)\n"
            + "BUTTONS: " + buttons.joined(separator: " | ") + "\nTEXTS: " + texts.joined(separator: " | ") + "\n"
    }

    /// Captures the main screens at the largest accessibility text size for manual review.
    func testLargestTextSizeScreens() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"],
                         language: "tr", locale: "tr_TR")
        saveScreenshot(app, name: "AX5 1 — library")
        let photo = app.buttons["archive.asset.ui-photo-copy"]
        reveal(photo, in: app); photo.tap()
        saveScreenshot(app, name: "AX5 2 — selection")
        app.buttons["archive.reviewSelection"].tap()
        _ = app.buttons["archive.review.remove"].waitForExistence(timeout: 5)
        saveScreenshot(app, name: "AX5 3 — review")
        app.buttons["archive.review.close"].tap()
        app.tabBars.buttons.element(boundBy: 1).tap()
        saveScreenshot(app, name: "AX5 4 — suggestions")
        app.tabBars.buttons.element(boundBy: 2).tap()
        let heading = app.staticTexts["ios.history.title.00000000-0000-0000-0000-000000000101"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(heading.frame.width, app.frame.width * 0.7, "Large text titles need the full card width, without a scaled decorative icon beside them")
        saveScreenshot(app, name: "AX5 5 — history")
    }

    /// German and French have the longest strings; capture the main screens for a truncation review.
    func testGermanAndFrenchScreens() {
        for (language, locale) in [("de", "de_DE"), ("fr", "fr_FR")] {
            let app = launch(arguments: ["-keptoraComprehensiveUITesting"], language: language, locale: locale)
            saveScreenshot(app, name: "\(language) 1 — library")
            let photo = app.buttons["archive.asset.ui-photo-copy"]
            reveal(photo, in: app); photo.tap()
            saveScreenshot(app, name: "\(language) 2 — selection")
            app.buttons["archive.reviewSelection"].tap()
            _ = app.buttons["archive.review.remove"].waitForExistence(timeout: 5)
            saveScreenshot(app, name: "\(language) 3 — review")
            app.buttons["archive.review.close"].tap()
            app.tabBars.buttons.element(boundBy: 1).tap()
            saveScreenshot(app, name: "\(language) 4 — suggestions")
            app.terminate()
        }
    }

    /// App Store screenshots with real Photos content. Run on a 6.9" simulator that has the review
    /// corpus in Photos and Photos access granted; it is not part of CI.
    func testAppStoreScreenshotsWithRealPhotos() throws {
        // Run with TEST_RUNNER_KEPTORA_STORE_SCREENSHOTS=1 on the prepared 6.9" simulator.
        guard ProcessInfo.processInfo.environment["KEPTORA_STORE_SCREENSHOTS"] == "1" else { throw XCTSkip("Store screenshots run on request only") }
        for (language, locale) in [("en", "en_US"), ("tr", "tr_TR")] {
            let app = launch(language: language, locale: locale)
            let listed = app.staticTexts["archive.visibleCount"]
            if !listed.waitForExistence(timeout: 5) { try connectRealPhotos(app) }
            guard listed.waitForExistence(timeout: 15) else {
                throw XCTSkip("Add the review corpus to this simulator's Photos first.")
            }
            let results = app.buttons["archive.results.copies"]
            if !results.waitForExistence(timeout: 3) {
                let scan = app.buttons["archive.scanAll"]
                if scan.waitForExistence(timeout: 5) && scan.isEnabled { scan.tap() }
                XCTAssertTrue(results.waitForExistence(timeout: 120), "The scan must find the corpus copies")
            }
            saveScreenshot(app, name: "\(language)_01_library")
            results.tap()
            let extra = app.buttons["archive.selectExtraCopies"]
            reveal(extra, in: app); extra.tap()
            // Let the button's label transition finish and scroll the grid into view above the selection bar.
            _ = app.staticTexts["archive.selectionCount"].waitForExistence(timeout: 2)
            let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "archive.asset.")).firstMatch
            reveal(photo, in: app)
            Thread.sleep(forTimeInterval: 0.6)
            saveScreenshot(app, name: "\(language)_02_copies_selected")
            reveal(photo, in: app)
            photo.press(forDuration: 1.5)
            _ = app.buttons["Fotoğrafı Koru"].waitForExistence(timeout: 2) || app.buttons["Protect Photo"].waitForExistence(timeout: 5)
            Thread.sleep(forTimeInterval: 0.4)
            saveScreenshot(app, name: "\(language)_03_preview")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
            let review = app.buttons["archive.reviewSelection"]
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            let remove = app.buttons["archive.review.remove"]
            // A context-menu dismissal can consume the first tap on a smaller display.
            for _ in 0..<2 where !remove.exists {
                review.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                _ = remove.waitForExistence(timeout: 5)
            }
            XCTAssertTrue(remove.exists, "Capture the final review only after it opens")
            Thread.sleep(forTimeInterval: 0.6)
            saveScreenshot(app, name: "\(language)_04_review")
            app.buttons["archive.review.close"].tap()
            app.buttons["archive.clearSelection"].tap()
            let proButton = app.buttons["ios.topbar.proButton"].firstMatch
            if proButton.waitForExistence(timeout: 5) {
                proButton.tap()
                _ = app.buttons["ios.paywall.close"].waitForExistence(timeout: 5)
                Thread.sleep(forTimeInterval: 0.8)
                saveScreenshot(app, name: "\(language)_05_pro_lifetime")
                app.buttons["ios.paywall.close"].tap()
            }
            app.terminate()
        }
    }

    private func saveScreenshot(_ app: XCUIApplication, name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        let dir = ProcessInfo.processInfo.environment["KEPTORA_SCREENSHOT_DIR"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("KeptoraScreenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
    }


    func testCaptureLiveUIScreenshotsForVisualAnalysis() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"], language: "tr", locale: "tr_TR")
        saveScreenshot(app, name: "01_library_turkish")
        openFilters(in: app)
        saveScreenshot(app, name: "02_filter_sheet_turkish")
        applyFilters(in: app)
        selectFindingFilter("copies", in: app)
        saveScreenshot(app, name: "03_copies_grid_turkish")
        let item = app.buttons["archive.asset.ui-photo-copy"]
        reveal(item, in: app)
        item.press(forDuration: 1.2)
        saveScreenshot(app, name: "03b_long_press_preview_turkish")
        let viewLargeBtn = app.buttons["Büyük Görünüm"].exists ? app.buttons["Büyük Görünüm"] : app.buttons["View Large"]
        if viewLargeBtn.waitForExistence(timeout: 2) {
            viewLargeBtn.tap()
            saveScreenshot(app, name: "03c_full_asset_viewer_turkish")
            let doneBtn = app.buttons["Bitti"].exists ? app.buttons["Bitti"] : app.buttons["Done"]
            if doneBtn.waitForExistence(timeout: 2) {
                doneBtn.tap()
            }
        }
        item.tap()
        saveScreenshot(app, name: "04_selection_bar_turkish")
        app.buttons["archive.reviewSelection"].tap()
        saveScreenshot(app, name: "05_final_review_turkish")
        app.buttons["archive.review.close"].tap()
        app.tabBars.buttons.element(boundBy: 1).tap()
        saveScreenshot(app, name: "06_cleanup_collections_turkish")
        app.tabBars.buttons.element(boundBy: 2).tap()
        saveScreenshot(app, name: "07_history_turkish")
    }

    func testGenerateAppStoreScreenshots() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"], language: "tr", locale: "tr_TR")
        saveScreenshot(app, name: "01_iPhone_Library")
        selectFindingFilter("copies", in: app)
        let card = app.buttons["archive.asset.ui-photo-copy"]
        reveal(card, in: app); card.tap()
        saveScreenshot(app, name: "02_iPhone_Copies_Selection")
        app.buttons["archive.reviewSelection"].tap()
        saveScreenshot(app, name: "03_iPhone_Selection_Review")
        app.buttons["archive.review.close"].tap()
        selectFindingFilter("verySimilar", in: app)
        let keep = app.buttons["archive.keep.ui-similar-photo-b"]
        reveal(keep, in: app)
        saveScreenshot(app, name: "04_iPhone_Related_Photos")
        app.tabBars.buttons.element(boundBy: 2).tap()
        saveScreenshot(app, name: "05_iPhone_History")
    }

    func testCaptureEnglishPaywallScreenshot() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting", "-keptoraPhotosDeniedUITesting"], language: "en", locale: "en_US")
        let options = app.buttons["ios.library.options"].firstMatch
        if options.waitForExistence(timeout: 8) {
            options.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let settings = app.buttons["ios.library.settings"].firstMatch
            if settings.waitForExistence(timeout: 5) {
                settings.tap()
                let showPaywall = app.buttons["ios.settings.showPaywall"].firstMatch
                if showPaywall.waitForExistence(timeout: 5) {
                    showPaywall.tap()
                    _ = app.buttons["ios.paywall.close"].waitForExistence(timeout: 5)
                    saveScreenshot(app, name: "en_05_pro_lifetime")
                }
            }
        }
    }

    func testSearchTypingKeepsFieldMountedWhenResultsBecomeEmpty() {
        let app = launch(arguments: ["-keptoraComprehensiveUITesting"])
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("unmatched_zzq_999")
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        let clearButton = app.buttons["Clear Search"]
        XCTAssertTrue(clearButton.waitForExistence(timeout: 5))
        clearButton.tap()
        XCTAssertTrue(app.buttons["archive.asset.ui-photo-copy"].waitForExistence(timeout: 5))
    }
}
