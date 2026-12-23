import AppKit
import Foundation
import Testing

@testable import GitReflector

/// The app started by macOS when the user logs in.
@MainActor
@Suite struct StartingAtLogin {
    @Test func isAsMacOSHasIt() {
        let harness = Harness()
        #expect(!harness.model().startsAtLogin)
        harness.loginItem.value = .on
        #expect(harness.model().startsAtLogin)
    }

    @Test func isSwitchedOnAndOff() {
        let harness = Harness()
        let model = harness.model()

        model.setStartsAtLogin(true)
        #expect(harness.loginItem.value == .on)
        #expect(model.loginItem == .on)
        #expect(model.startsAtLogin)
        #expect(model.loginItemFailure == nil)

        model.setStartsAtLogin(false)
        #expect(harness.loginItem.value == .off)
        #expect(!model.startsAtLogin)
    }

    /// macOS can take the asking and still wait for the user's say in System Settings. The
    /// switch is on then, as the user left it, with the way to those settings beside it.
    @Test func saysWhenMacOSWaitsForTheUser() {
        let harness = Harness()
        harness.loginItemNeedsApproval.value = true
        let model = harness.model()

        model.setStartsAtLogin(true)
        #expect(model.loginItem == .needsApproval)
        #expect(model.startsAtLogin)

        model.openLoginItemSettings()
        #expect(harness.opened.value == ["settings: x-apple.systempreferences:com.apple.LoginItems-Settings.extension"])

        // Allowed there, the app sees it when it looks again.
        harness.loginItem.value = .on
        model.checkLoginItem()
        #expect(model.loginItem == .on)
    }

    @Test func keepsWhyItCouldntBeSwitched() {
        let harness = Harness()
        harness.loginItemFailure.value = "Operation not permitted"
        let model = harness.model()

        model.setStartsAtLogin(true)
        #expect(model.loginItemFailure == "Operation not permitted")
        #expect(!model.startsAtLogin)

        harness.loginItemFailure.value = nil
        model.setStartsAtLogin(true)
        #expect(model.loginItemFailure == nil)
        #expect(model.startsAtLogin)
    }

    /// The user can switch it in System Settings too, which the app is not told of.
    @Test func seesAChangeMadeInSystemSettings() {
        let harness = Harness()
        let model = harness.model()
        harness.loginItem.value = .on
        #expect(!model.startsAtLogin)
        model.checkLoginItem()
        #expect(model.startsAtLogin)
    }

    // MARK: - How the app was started

    private func opening(_ how: AEKeyword?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let how { event.setParam(NSAppleEventDescriptor(enumCode: how), forKeyword: keyAEPropData) }
        return event
    }

    @Test func knowsItWasStartedAtLogin() {
        #expect(AppDelegate.wasStartedAtLogin(by: opening(keyAELaunchedAsLogInItem)))
    }

    @Test func knowsItWasStartedByTheUser() {
        #expect(!AppDelegate.wasStartedAtLogin(by: nil))
        #expect(!AppDelegate.wasStartedAtLogin(by: opening(nil)))
        #expect(!AppDelegate.wasStartedAtLogin(by: opening(keyAELaunchedAsServiceItem)))
        // An event that isn't the opening of the app says nothing of how it was opened.
        let other = NSAppleEventDescriptor(
            eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        other.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        #expect(!AppDelegate.wasStartedAtLogin(by: other))
    }
}
