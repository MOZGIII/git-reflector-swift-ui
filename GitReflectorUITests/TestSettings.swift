import XCTest

/// The settings of the app under test. They are apart from those the user has for the app, which
/// a test that is stopped half way would otherwise leave changed.
nonisolated enum TestSettings {
    private static let name = "com.github.mozgiii.git-reflector-swift-ui.ui-tests"

    /// Has the app start with none, and keep there what a test changes.
    @MainActor static func use(in app: XCUIApplication) {
        clear()
        app.launchEnvironment["GIT_REFLECTOR_SETTINGS"] = name
    }

    /// Has the app start with these.
    static func set(_ settings: [String: Any]) {
        UserDefaults.standard.setPersistentDomain(settings, forName: name)
    }

    static func clear() {
        UserDefaults.standard.removePersistentDomain(forName: name)
    }
}
