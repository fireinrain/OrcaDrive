import XCTest

final class OrcaDriveUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Launches in Simplified Chinese so assertions are deterministic, and
    /// brings the app to the foreground before querying.
    @MainActor
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.activate()
        return app
    }

    @MainActor
    func testSidebarNavigationShowsCoreSections() throws {
        let app = launchApp()

        // Query globally: SwiftUI sidebar rows are exposed as StaticText
        // values, and the Outline container is not always queryable.
        let accountRow = app.staticTexts.matching(NSPredicate(format: "value == %@", "账户")).firstMatch
        XCTAssertTrue(accountRow.waitForExistence(timeout: 60))
        accountRow.click()

        XCTAssertTrue(app.textFields["API ID"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.secureTextFields["API Hash"].exists)

        app.staticTexts.matching(NSPredicate(format: "value == %@", "设置")).firstMatch.click()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "value == %@", "本地索引")).firstMatch
                .waitForExistence(timeout: 30)
        )
    }

    @MainActor
    func testBackupWarningIsVisible() throws {
        let app = launchApp()
        let warning = app.staticTexts.matching(
            NSPredicate(format: "value CONTAINS %@", "Telegram 不是唯一备份")
        ).firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 60))
    }
}
