import Foundation
import ServiceManagement

/// Whether macOS starts the app when the user logs in.
nonisolated enum LoginItemState: Sendable, Equatable {
    case off
    case on
    /// The app asked, and macOS waits for the user to allow it in System Settings.
    case needsApproval
}

/// The app as a login item of macOS, so that a test can put something else there.
struct LoginItem {
    var state: () -> LoginItemState
    var set: (_ on: Bool) throws -> Void

    static let ofThisApp = LoginItem(
        state: {
            switch SMAppService.mainApp.status {
            case .enabled: .on
            case .requiresApproval: .needsApproval
            // "Not found" is what macOS says of an app that never asked, too: asking is how
            // it comes to know the app, and the asking fails if it really can't start it.
            case .notRegistered, .notFound: .off
            @unknown default: .off
            }
        },
        set: { on in
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        })

    /// The page of System Settings where the user allows login items.
    static let settings = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
}
