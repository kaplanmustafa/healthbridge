import XCTest

/// Safety: simulator-only navigation tests. No health permission, read, export,
/// transfer, account connection, invitation or token operation is exercised.
final class NavigationSmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        #if !targetEnvironment(simulator)
        throw XCTSkip("Synthetic navigation smoke tests require an isolated simulator.")
        #endif
    }

    @MainActor
    func testEnglishDarkNavigation() throws {
        let app = launch(language: "en", locale: "en_US", appearance: "dark")
        try verifyTabs(app, home: "Home", connections: "Connections", settings: "Settings",
                       homeTitle: "Your health data, under your control.",
                       connectionTitle: "AI connections", settingsTitle: "Privacy first.",
                       prefix: "en-dark")
        try verifyLocalScreens(app, home: "Home", prefix: "en-dark",
                               exportTitle: "Your health data, under your control.",
                               summaryTitle: "Summarize health data")
    }

    @MainActor
    func testArabicLightNavigation() throws {
        let app = launch(language: "ar", locale: "ar_SA", appearance: "light")
        try verifyTabs(app, home: "الرئيسية", connections: "الاتصالات", settings: "الإعدادات",
                       homeTitle: "بياناتك الصحية تحت سيطرتك.",
                       connectionTitle: "اتصالات الذكاء الاصطناعي", settingsTitle: "الخصوصية أولاً.",
                       prefix: "ar-light")
    }

    @MainActor
    func testUnsupportedLanguageFallback() throws {
        let app = launch(language: "pl", locale: "pl_PL", appearance: "system")
        try verifyTabs(app, home: "Home", connections: "Connections", settings: "Settings",
                       homeTitle: "Your health data, under your control.",
                       connectionTitle: "AI connections", settingsTitle: "Privacy first.",
                       prefix: "unsupported-pl")
    }

    @MainActor
    private func launch(language: String, locale: String, appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(\(language))", "-AppleLocale", locale,
            "-healthbridge.appearance", appearance,
            "-healthbridge.auto.enabled", "NO"
        ]
        app.launch()
        return app
    }

    @MainActor
    private func verifyTabs(_ app: XCUIApplication, home: String, connections: String, settings: String,
                            homeTitle: String, connectionTitle: String, settingsTitle: String,
                            prefix: String) throws {
        try assertTitle(app, "hb.home.title", homeTitle)
        let unavailable = app.descendants(matching: .any).matching(identifier: "hb.home.privateUnavailable").firstMatch
        XCTAssertTrue(unavailable.waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "Fresh local-only launch must not show an error dialog.")
        capture("\(prefix)-home")
        try selectTab(app, connections, id: "hb.tab.connections")
        try assertTitle(app, "hb.connections.title", connectionTitle)
        capture("\(prefix)-connections")
        try selectTab(app, settings, id: "hb.tab.settings")
        try assertTitle(app, "hb.settings.title", settingsTitle)
        capture("\(prefix)-settings")
        if prefix == "en-dark" {
            try verifyDarkAppearanceOptions(app)
        }
        try selectTab(app, home, id: "hb.tab.home")
        try assertTitle(app, "hb.home.title", homeTitle)
    }

    @MainActor
    private func verifyDarkAppearanceOptions(_ app: XCUIApplication) throws {
        for value in ["dark", "light", "system"] {
            let option = app.buttons.matching(identifier: "hb.settings.theme.\(value)").firstMatch
            for _ in 0..<4 where !option.isHittable { app.swipeUp() }
            guard option.exists, option.isHittable else {
                XCTFail("Missing accessible appearance option: \(value)")
                return
            }
            XCTAssertEqual(option.isSelected, value == "dark", "Unexpected selection for \(value).")
        }
        capture("en-dark-theme-options")
    }

    @MainActor
    private func verifyLocalScreens(_ app: XCUIApplication, home: String, prefix: String,
                                    exportTitle: String, summaryTitle: String) throws {
        try openHomeLink(app, identifier: "hb.home.manualExport")
        try assertTitle(app, "hb.export.title", exportTitle)
        capture("\(prefix)-manual-export")
        try verifyMetricSearch(app)
        let back = app.navigationBars.buttons.firstMatch
        guard back.waitForExistence(timeout: 5) else { XCTFail("Manual export back button missing"); return }
        back.tap()
        try assertTitle(app, "hb.home.title", exportTitle)
        try openHomeLink(app, identifier: "hb.home.summary")
        try assertTitle(app, "hb.summary.title", summaryTitle)
        capture("\(prefix)-summary")
    }

    /// Filtering must not change the preselected metrics or start a health read.
    @MainActor
    private func verifyMetricSearch(_ app: XCUIApplication) throws {
        let field = app.textFields["hb.export.metricSearch"]
        for _ in 0..<6 where !field.isHittable { app.swipeUp() }
        guard field.exists, field.isHittable else { XCTFail("Metric search field missing"); return }
        field.tap()
        field.typeText("Steps")
        let steps = app.switches["hb.metric.steps"]
        XCTAssertTrue(steps.waitForExistence(timeout: 10))
        XCTAssertEqual(steps.value as? String, "1")
        XCTAssertFalse(app.switches["hb.metric.weight"].exists)
        let count = app.staticTexts["hb.export.filteredSelectionCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        let originalCount = count.label

        let clear = app.buttons["hb.export.clearMetricSearch"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        field.tap()
        field.typeText("Weight")
        let weight = app.switches["hb.metric.weight"]
        XCTAssertTrue(weight.waitForExistence(timeout: 10))
        XCTAssertEqual(weight.value as? String, "1")
        XCTAssertEqual(count.label, originalCount)
        XCTAssertFalse(steps.exists)

        clear.tap()
        field.tap()
        field.typeText("zzzzhbnomatch")
        XCTAssertTrue(app.staticTexts["hb.export.noMatchingMetrics"].waitForExistence(timeout: 5))
        XCTAssertEqual(count.label, originalCount)
        clear.tap()
        field.tap()
        field.typeText("\n")
    }

    @MainActor
    private func selectTab(_ app: XCUIApplication, _ label: String, id: String) throws {
        let button = app.buttons.matching(identifier: id).firstMatch
        guard button.waitForExistence(timeout: 10) else { XCTFail("Missing tab: \(label)"); return }
        XCTAssertEqual(button.label, label)
        button.tap()
        XCTAssertTrue(button.isSelected, "Tab must expose its selected state: \(label)")
    }

    @MainActor
    private func openHomeLink(_ app: XCUIApplication, identifier: String) throws {
        let link = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        for _ in 0..<6 where !link.isHittable { app.swipeUp() }
        guard link.exists, link.isHittable else { XCTFail("Missing home link: \(identifier)"); return }
        link.tap()
    }

    @MainActor
    private func assertTitle(_ app: XCUIApplication, _ identifier: String, _ expected: String) throws {
        let title = app.staticTexts.matching(identifier: identifier).firstMatch
        guard title.waitForExistence(timeout: 10) else { XCTFail("Missing title: \(identifier)"); return }
        XCTAssertEqual(title.label, expected)
    }

    @MainActor
    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
